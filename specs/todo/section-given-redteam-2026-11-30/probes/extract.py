#!/usr/bin/env python3
"""Extract rules, calls and binders from an L4 file via `l4-snapshot ast`.
Usage: extract.py FILE.l4 OUT.json
Imports resolved importer-relative (same directory, <name>.l4) one level deep,
only to learn the imported rules' parameter lists."""
import sys, os, json, subprocess, threading, re, io
sys.setrecursionlimit(1000000)
threading.stack_size(1 << 29)
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import showparse, astfilter

L4 = os.path.join(HERE, '..', 'l4-snapshot')

def ast_of(path):
    env = dict(os.environ)
    env.pop('JL4_LIBRARY_PATH', None)
    p = subprocess.run([L4, 'ast', path], capture_output=True, text=True, env=env, timeout=600)
    if p.returncode != 0 or not p.stdout.startswith('MkModule'):
        raise RuntimeError(f'ast failed rc={p.returncode}: {p.stderr[:500]}')
    out = io.StringIO()
    astfilter.run(io.StringIO(p.stdout), out)
    return showparse.parse(out.getvalue())

# ---------- generic helpers ----------
def isC(x, name=None):
    return isinstance(x, tuple) and x and x[0] == 'C' and (name is None or x[1] == name)

def anno_line(a):
    if isinstance(a, tuple) and a[0] == 'R' and a[1] == 'Anno':
        r = a[2].get('range')
        return r if isinstance(r, int) else None
    return None

def first_line(x):
    """first anno line found in a node"""
    if isinstance(x, tuple):
        if x[0] == 'R' and x[1] == 'Anno':
            return anno_line(x)
        if x[0] == 'C':
            for a in x[2]:
                l = first_line(a)
                if l: return l
        if x[0] == 'R':
            for a in x[2].values():
                l = first_line(a)
                if l: return l
    if isinstance(x, list):
        for a in x:
            l = first_line(a)
            if l: return l
    return None

def maybe(x):
    if isC(x, 'Nothing'): return None
    if isC(x, 'Just'): return x[2][0]
    return x

def name_text(n):
    # MkName anno raw
    if isC(n, 'MkName'):
        raw = n[2][1]
        if isC(raw, 'NormalName') or isC(raw, 'PreDef'):
            return raw[2][0]
        if isC(raw, 'QualifiedName'):
            q = raw[2][0]
            q = q if isinstance(q, list) else [q]
            return '.'.join(str(x) for x in q) + '.' + str(raw[2][1])
    return None

def typekey(t):
    if t is None: return None
    if isC(t, 'Type'): return 'TYPE'
    if isC(t, 'TyApp'):
        nm = name_text(t[2][1])
        args = t[2][2]
        if args:
            return nm + '(' + ','.join(typekey(a) or '?' for a in args) + ')'
        return nm
    if isC(t, 'Fun'):
        ins = [typekey(o[2][2]) or '?' for o in t[2][1]]
        return 'FUN(' + ','.join(ins) + '->' + (typekey(t[2][2]) or '?') + ')'
    if isC(t, 'Forall'):
        return 'FORALL(' + (typekey(t[2][2]) or '?') + ')'
    if isC(t, 'InfVar'):
        return '?inf'
    return '?'

def otn_info(o):
    # MkOptionallyTypedName anno name (Maybe type) (Maybe typically)
    a = o[2]
    nm = name_text(a[1])
    t = maybe(a[2])
    tk = typekey(t) if t is not None else None
    dflt = maybe(a[3]) is not None
    return {'name': nm, 'type': tk, 'default': dflt, 'line': anno_line(a[0])}

def givensig_params(gs):
    if not isC(gs, 'MkGivenSig'): return []
    out = []
    for o in gs[2][1]:
        info = otn_info(o)
        if info['type'] == 'TYPE':
            continue
        out.append(info)
    return out

def render(e, depth=0):
    if depth > 4: return '…'
    if isC(e, 'App'):
        nm = name_text(e[2][1]); args = e[2][2]
        if not args: return nm
        return nm + '(' + ', '.join(render(a, depth+1) for a in args) + ')'
    if isC(e, 'AppNamed'):
        nm = name_text(e[2][1])
        return nm + ' WITH ' + ', '.join(name_text(ne[2][1]) + ' IS ' + render(ne[2][2], depth+1) for ne in e[2][2])
    if isC(e, 'Proj'):
        return render(e[2][1], depth+1) + "'s " + (name_text(e[2][2]) or '?')
    if isC(e, 'Lit'):
        l = e[2][1]
        if isC(l, 'StringLit'): return '"' + l[2][1][:20] + '"'
        if isC(l, 'NumericLit'):
            v = l[2][1]
            if isinstance(v, tuple) and v[0] == 'Rat': return str(v[1]) if v[2] == 1 else f'{v[1]}/{v[2]}'
            return str(v)
    BIN = {'Plus': 'PLUS', 'Minus': 'MINUS', 'Times': 'TIMES', 'DividedBy': 'DIVIDED BY', 'Modulo': 'MODULO',
           'And': 'AND', 'Or': 'OR', 'Equals': 'EQUALS', 'Leq': '<=', 'Geq': '>=', 'Lt': '<', 'Gt': '>', 'Cons': 'FOLLOWED BY'}
    if isinstance(e, tuple) and e[0] == 'C' and e[1] in BIN and len(e[2]) == 3:
        return '(' + render(e[2][1], depth+1) + ' ' + BIN[e[1]] + ' ' + render(e[2][2], depth+1) + ')'
    if isinstance(e, tuple) and e[0] == 'C':
        return e[1] + '(…)'
    return '?'

def mentions(e, nm):
    if isinstance(e, list):
        return any(mentions(x, nm) for x in e)
    if not isinstance(e, tuple): return False
    if e[0] == 'C':
        if e[1] in ('App', 'AppNamed') and name_text(e[2][1]) == nm:
            return True
        return any(mentions(x, nm) for x in e[2])
    if e[0] == 'R':
        if e[1] == 'Anno': return False
        return any(mentions(x, nm) for x in e[2].values())
    if e[0] == 'T':
        return any(mentions(x, nm) for x in e[1])
    return False

# ---------- module walk ----------
class FileFacts:
    def __init__(self, path):
        self.path = path
        self.rules = []       # dicts
        self.records = {}     # type name -> {field: type}
        self.constructors = set()
        self.imports = []
        self.sections = []
        self.directives = []

def collect_decls(sec, path, inherited, ff, depth=0):
    # MkSection anno (Maybe n) (Maybe aka) (Maybe givensig) [topdecl]
    a = sec[2]
    sname = name_text(maybe(a[1])) if maybe(a[1]) is not None else None
    sgiv = maybe(a[3])
    sparams = givensig_params(sgiv) if sgiv is not None else []
    mypath = path + ([sname] if sname is not None else [])
    secid = len(ff.sections)
    ff.sections.append({'id': secid, 'name': sname, 'path': mypath, 'line': anno_line(a[0]),
                        'section_inputs': sparams, 'parent': None})
    inh = inherited + [dict(p, section=secid) for p in sparams]
    for td in a[4]:
        if isC(td, 'Section'):
            child = len(ff.sections)
            collect_decls(td[2][1], mypath, inh, ff, depth+1)
            ff.sections[child]['parent'] = secid
        elif isC(td, 'Decide'):
            d = td[2][1]
            add_rule(d, ff, mypath, secid, inh, anno_line(td[2][0]), 'top')
        elif isC(td, 'Assume'):
            asm = td[2][1]
            af = asm[2][2]
            ff.rules.append({'name': name_text(af[2][1]), 'kind': 'assume', 'line': anno_line(td[2][0]),
                             'params': givensig_params(asm[2][1][2][1]), 'section': secid,
                             'section_inputs': inh, 'body': None})
        elif isC(td, 'Declare'):
            dec = td[2][1]
            af = dec[2][2]
            tname = name_text(af[2][1])
            tdecl = dec[2][3]
            if isC(tdecl, 'RecordDecl'):
                con = maybe(tdecl[2][1])
                ff.constructors.add(name_text(con) if con is not None else tname)
                fields = {}
                for tn in tdecl[2][2]:
                    fields[name_text(tn[2][1])] = typekey(tn[2][2])
                ff.records[tname] = fields
            elif isC(tdecl, 'EnumDecl'):
                for cd in tdecl[2][1]:
                    ff.constructors.add(name_text(cd[2][1]))
        elif isC(td, 'Directive'):
            dv = td[2][1]
            ff.directives.append((anno_line(td[2][0]), dv[1], dv[2][1:]))
        elif isC(td, 'Import'):
            ff.imports.append(name_text(td[2][1][2][1]))

def mixfix_name(head, afargs, params):
    pn = {p['name'] for p in params}
    if head in pn:
        P = [head] + afargs
        k = next((i for i, x in enumerate(P) if x not in pn), None)
        if k is not None:
            return P[k], P[:k] + P[k+1:]
    return head, afargs

def add_rule(d, ff, path, secid, inh, line, kind):
    # MkDecide anno typesig appform expr
    a = d[2]
    ts = a[1]
    gs = ts[2][1]
    params = givensig_params(gs)
    af = a[2]
    nm = name_text(af[2][1])
    afargs = [name_text(x) for x in af[2][2]]
    if not params and afargs:
        params = [{'name': x, 'type': None, 'default': False, 'line': line} for x in afargs]
    nm, afargs = mixfix_name(nm, afargs, params)
    giveth = maybe(ts[2][2])
    gtype = typekey(giveth[2][1]) if giveth is not None else None
    r = {'name': nm, 'kind': kind, 'line': line, 'params': params, 'afargs': afargs, 'section': secid,
         'section_path': path, 'section_inputs': inh, 'body': a[3], 'giveth': gtype}
    ff.rules.append(r)
    return r

# ---------- expression walk with scope ----------
class Walker:
    def __init__(self, ff, ruletab, imported_tab):
        self.ff = ff
        self.ruletab = ruletab        # name -> rule (same file, top-level)
        self.imptab = imported_tab    # name -> params (imported)
        self.calls = []
        self.binders = []
        self.cur = None

    def callee_info(self, nm, scope):
        if nm in scope:
            k = scope[nm]
            if k['kind'] == 'where' and k.get('params') is not None:
                return 'local-fn', k['params'], k.get('afargs') or []
            return 'local-' + k['kind'], None, []
        if nm in self.ruletab:
            r = self.ruletab[nm]
            return ('rule' if r['kind'] == 'top' else r['kind']), r['params'], r.get('afargs') or []
        if nm in self.ff.constructors:
            return 'constructor', None, []
        if nm in self.imptab:
            ps, af = self.imptab[nm]
            return 'imported', ps, af
        return 'external', None, []

    def classify_slot(self, param, arg, scope):
        p = param['name']
        if isC(arg, 'App') and not arg[2][2]:
            v = name_text(arg[2][1])
            ak = 'same' if v == p else 'othervar'
        else:
            v = None
            ak = 'expr'
        s = scope.get(p)
        if s is None and p in self.ruletab and self.ruletab[p]['kind'] == 'top' and not self.ruletab[p]['params']:
            s = {'kind': 'toplevel-const', 'type': self.ruletab[p].get('giveth')}
        stype = s.get('type') if s else None
        if s is None:
            tm = None
        elif stype is None or param['type'] is None:
            tm = 'unknown'
        else:
            tm = 'same' if stype == param['type'] else 'diff'
        return {'arg_mentions': mentions(arg, p), 'param': p, 'ptype': param['type'], 'pdefault': param['default'],
                'arg_kind': ak, 'arg': render(arg), 'arg_var': v,
                'scope_kind': s['kind'] if s else None, 'scope_type': stype, 'typematch': tm,
                'scope_line': s.get('line') if s else None}

    def record_call(self, nm, form, args, line, scope):
        ck, params, afargs = self.callee_info(nm, scope)
        rec = {'caller': self.cur['name'], 'caller_line': self.cur['line'], 'line': line, 'callee': nm,
               'callee_kind': ck, 'form': form, 'nargs': len(args), 'slots': [],
               'in_lambda': any(v['kind'] in ('lambda', 'pattern') for v in scope.values() if v.get('inner')),
               'nparams': len(params) if params is not None else None}
        if params is not None:
            pnames = {p['name']: p for p in params}
            kw = [a for a in afargs if a not in pnames]
            if form == 'pos' and kw:
                rec['mixfix'] = True
                if len(args) == len(afargs):
                    for af, a in zip(afargs, args):
                        if af in pnames:
                            rec['slots'].append(self.classify_slot(pnames[af], a, scope))
                    rec['nargs'] = len(args) - len(kw)
                    rec['omitted'] = []
                else:
                    rec['mixfix_mismatch'] = True
                    rec['omitted'] = []
            elif form == 'pos' and afargs and len(afargs) == len(params):
                order = [pnames[a] for a in afargs]
                for i, a in enumerate(args):
                    if i < len(order):
                        rec['slots'].append(self.classify_slot(order[i], a, scope))
                rec['omitted'] = [p['name'] for p in order[len(args):]] if len(args) < len(order) else []
            elif form == 'pos':
                for i, a in enumerate(args):
                    if i < len(params):
                        rec['slots'].append(self.classify_slot(params[i], a, scope))
                rec['omitted'] = [p['name'] for p in params[len(args):]] if len(args) < len(params) else []
            else:
                pmap = {p['name']: p for p in params}
                for (pn, a) in args:
                    if pn in pmap:
                        rec['slots'].append(self.classify_slot(pmap[pn], a, scope))
                given = {pn for pn, _ in args}
                rec['omitted'] = [p['name'] for p in params if p['name'] not in given]
            # binder-in-scope check: names in scope matching callee params that come from lambda/pattern binders
            rec['binder_matches'] = [p['name'] for p in params if p['name'] in scope and scope[p['name']]['kind'] in ('lambda', 'pattern')]
            # opened-field matches
            rec['field_matches'] = [p['name'] for p in params if p['name'] in scope and scope[p['name']]['kind'] == 'field']
        self.calls.append(rec)

    def pattern_binders(self, pat, out):
        if isC(pat, 'PatApp'):
            nm = name_text(pat[2][1]); sub = pat[2][2]
            if not sub and nm not in self.ff.constructors and nm not in ('TRUE', 'FALSE', 'NOTHING', 'EMPTY', 'NIL'):
                out.append((nm, anno_line(pat[2][0])))
            for s in sub: self.pattern_binders(s, out)
        elif isC(pat, 'PatCons'):
            self.pattern_binders(pat[2][1], out); self.pattern_binders(pat[2][2], out)

    def add_binder(self, scope, nm, kind, typ, line, extra=None):
        prev = scope.get(nm)
        b = {'kind': kind, 'type': typ, 'line': line, 'inner': True}
        if extra: b.update(extra)
        ev = {'rule': self.cur['name'], 'line': line, 'name': nm, 'kind': kind, 'type': typ,
              'shadows': prev['kind'] if prev else None, 'shadow_type': prev.get('type') if prev else None,
              'shadows_rule': (nm in self.ruletab and self.ruletab[nm]['kind'] == 'top')}
        return b, ev

    def walk(self, e, scope):
        if isinstance(e, list):
            for x in e: self.walk(x, scope)
            return
        if not isinstance(e, tuple): return
        tag = e[0]
        if tag == 'R':
            if e[1] == 'Anno': return
            for v in e[2].values(): self.walk(v, scope)
            return
        if tag == 'T':
            for v in e[1]: self.walk(v, scope)
            return
        if tag != 'C': return
        c = e[1]; a = e[2]
        if c == 'App':
            nm = name_text(a[1])
            self.note_read(nm, scope)
            if a[2]:
                self.record_call(nm, 'pos', a[2], anno_line(a[0]), scope)
            else:
                self.record_ref(nm, anno_line(a[0]), scope)
            for x in a[2]: self.walk(x, scope)
            return
        if c == 'AppNamed':
            nm = name_text(a[1])
            self.note_read(nm, scope)
            args = [(name_text(ne[2][1]), ne[2][2]) for ne in a[2]]
            self.record_call(nm, 'named', args, anno_line(a[0]), scope)
            for _, x in args: self.walk(x, scope)
            return
        if c == 'Proj':
            self.walk(a[1], scope)
            return
        if c == 'Lam':
            ps = givensig_params(a[1])
            sc = dict(scope)
            for p in ps:
                b, ev = self.add_binder(sc, p['name'], 'lambda', p['type'], p['line'] or anno_line(a[0]))
                ev['body_calls_start'] = len(self.calls)
                sc[p['name']] = b
                self.binders.append(ev)
                ev['_idx'] = len(self.binders) - 1
            start = len(self.calls)
            self.walk(a[2], sc)
            for ev in self.binders[-len(ps):] if ps else []:
                ev['body_calls'] = (start, len(self.calls))
            return
        if c in ('Where', 'LetIn'):
            if c == 'Where':
                body, locs = a[1], a[2]
            else:
                locs, body = a[1], a[2]
            sc = dict(scope)
            localrules = []
            for ld in locs:
                if isC(ld, 'LocalDecide'):
                    d = ld[2][1]
                    ps = givensig_params(d[2][1][2][1])
                    af = d[2][2]
                    nm = name_text(af[2][1])
                    afargs = [name_text(x) for x in af[2][2]]
                    if not ps and afargs:
                        ps = [{'name': x, 'type': None, 'default': False, 'line': None} for x in afargs]
                    nm, afargs = mixfix_name(nm, afargs, ps)
                    giveth = maybe(d[2][1][2][2])
                    gtype = typekey(giveth[2][1]) if giveth is not None else None
                    sc[nm] = {'kind': 'where', 'type': gtype if not ps else None,
                              'params': ps if ps else None, 'afargs': afargs, 'line': anno_line(ld[2][0]), 'inner': False}
                    localrules.append((nm, ps, d[2][3]))
                elif isC(ld, 'LocalAssume'):
                    asm = ld[2][1]
                    nm = name_text(asm[2][2][2][1])
                    sc[nm] = {'kind': 'where', 'type': None, 'params': None, 'line': anno_line(ld[2][0]), 'inner': False}
            self.walk(body, sc)
            for nm, ps, lb in localrules:
                sc2 = dict(sc)
                for p in ps:
                    sc2[p['name']] = {'kind': 'given-local', 'type': p['type'], 'line': p['line'], 'inner': False}
                self.walk(lb, sc2)
            return
        if c == 'Consider':
            self.walk(a[1], scope)
            for br in a[2]:
                lhs = br[2][1]
                sc = dict(scope)
                if isC(lhs, 'When'):
                    bs = []
                    self.pattern_binders(lhs[2][1], bs)
                    ps = []
                    for nm, ln in bs:
                        b, ev = self.add_binder(sc, nm, 'pattern', None, ln)
                        sc[nm] = b
                        self.binders.append(ev); ps.append(ev)
                    start = len(self.calls)
                    self.walk(br[2][2], sc)
                    for ev in ps: ev['body_calls'] = (start, len(self.calls))
                else:
                    self.walk(br[2][2], sc)
            return
        for x in a: self.walk(x, scope)

    def note_read(self, nm, scope):
        s = scope.get(nm)
        if s is not None:
            if s['kind'] in ('given', 'section'):
                self.cur['reads'].add(nm)
            elif s['kind'] == 'field':
                self.cur['reads'].add(s['of'])
                self.cur['field_reads'].add(nm)
        elif nm in self.ruletab and self.ruletab[nm]['kind'] in ('top', 'assume'):
            self.cur['callees'].add(nm)

    def record_ref(self, nm, line, scope):
        # a bare reference to a rule with params (value use) or a 0-ary constant
        if nm not in scope and nm in self.ruletab and self.ruletab[nm]['params']:
            self.calls.append({'caller': self.cur['name'], 'caller_line': self.cur['line'], 'line': line,
                               'callee': nm, 'callee_kind': 'rule-as-value', 'form': 'bare', 'nargs': 0,
                               'slots': [], 'nparams': len(self.ruletab[nm]['params'])})

def analyse(path):
    tree = ast_of(path)
    ff = FileFacts(path)
    collect_decls(tree[2][2], [], [], ff)
    # imported rule tables (importer-relative only)
    imptab = {}
    for imp in ff.imports:
        cand = os.path.join(os.path.dirname(path), imp + '.l4')
        if os.path.exists(cand) and os.path.abspath(cand) != os.path.abspath(path):
            try:
                import hashlib
                key = hashlib.sha1((os.path.abspath(cand) + str(os.path.getmtime(cand))).encode()).hexdigest()[:16]
                cp = os.path.join(HERE, 'impcache', key + '.json')
                if os.path.exists(cp):
                    info = json.load(open(cp))
                else:
                    t2 = ast_of(cand)
                    f2 = FileFacts(cand)
                    collect_decls(t2[2][2], [], [], f2)
                    info = {'rules': [(r['name'], r['params'], r.get('afargs') or []) for r in f2.rules if r['kind'] in ('top', 'assume')],
                            'records': f2.records, 'constructors': sorted(f2.constructors)}
                    os.makedirs(os.path.join(HERE, 'impcache'), exist_ok=True)
                    json.dump(info, open(cp + '.tmp', 'w')); os.replace(cp + '.tmp', cp)
                for nm, ps, af in info['rules']:
                    if nm not in imptab:
                        imptab[nm] = (ps, af)
                ff.records.update({k: v for k, v in info['records'].items() if k not in ff.records})
                ff.constructors |= set(info['constructors'])
            except Exception as ex:
                pass
    ruletab = {}
    for r in ff.rules:
        if r['name'] not in ruletab:
            ruletab[r['name']] = r
    w = Walker(ff, ruletab, imptab)
    for r in ff.rules:
        r['reads'] = set(); r['callees'] = set(); r['field_reads'] = set()
        if r['body'] is None: continue
        w.cur = r
        scope = {}
        # field opening: record-typed own GIVEN and section inputs
        opened = []
        for p in r['section_inputs']:
            scope[p['name']] = {'kind': 'section', 'type': p['type'], 'line': p['line'], 'inner': False}
            if p['type'] in ff.records: opened.append(p)
        for p in r['params']:
            scope[p['name']] = {'kind': 'given', 'type': p['type'], 'line': p['line'], 'inner': False}
            if p['type'] in ff.records: opened.append(p)
        # opened fields only where unique and not shadowed by a binder
        fieldcount = {}
        for p in opened:
            for f, ft in ff.records[p['type']].items():
                fieldcount.setdefault(f, []).append((p, ft))
        for f, lst in fieldcount.items():
            if f not in scope and len(lst) == 1:
                p, ft = lst[0]
                scope[f] = {'kind': 'field', 'type': ft, 'of': p['name'], 'line': p['line'], 'inner': False}
        w.walk(r['body'], scope)
    dcallees = []
    for (ln, kind, parts) in ff.directives:
        pseudo = {'name': '#' + kind, 'line': ln, 'kind': 'directive', 'params': [], 'reads': set(), 'callees': set(), 'field_reads': set()}
        w.cur = pseudo
        w.walk(parts, {})
        dcallees.append((ln, kind, sorted(pseudo['callees'])))
    # export detection from source
    src = open(path, encoding='utf-8', errors='replace').read().split('\n')
    for r in ff.rules:
        ln = r['line']
        exp = False
        if ln:
            j = ln - 1
            # look at the decide's own first lines and the lines above it
            for k in range(max(0, j - 6), min(len(src), j + 1)):
                if '@export' in src[k] and not src[k].lstrip().startswith('--'):
                    exp = True
        r['export'] = exp
    out = {'file': path, 'nlines': len(src),
           'rules': [{k: (sorted(v) if isinstance(v, set) else v) for k, v in r.items() if k != 'body'} for r in ff.rules],
           'records': ff.records, 'sections': ff.sections, 'imports': ff.imports,
           'imported_rules': len(imptab),
           'calls': w.calls, 'binders': w.binders, 'directive_callees': dcallees}
    return out

def main():
    path, outp = sys.argv[1], sys.argv[2]
    res = {}
    def go():
        try:
            res['v'] = analyse(path)
        except Exception as ex:
            import traceback
            res['v'] = {'file': path, 'error': repr(ex)[:1000], 'tb': traceback.format_exc()[-2000:]}
    t = threading.Thread(target=go)
    t.start(); t.join()
    with open(outp, 'w') as f:
        json.dump(res['v'], f)

if __name__ == '__main__':
    main()
