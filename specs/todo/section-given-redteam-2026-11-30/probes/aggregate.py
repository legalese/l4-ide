#!/usr/bin/env python3
"""Aggregate per-file facts into the six measurements.
Usage: aggregate.py CORPUS_NAME OUTDIR [--witness N]"""
import sys, os, json, glob, collections, re

HERE = os.path.dirname(os.path.abspath(__file__))
W = os.environ.get('L4_IDE_ROOT', '.').rstrip('/') + '/'  # the l4-ide checkout the extraction ran over
C = 'commons/'  # path to a legalese/commons checkout

def short(p):
    return p.replace(W, '').replace(C, 'commons:')

RULEKINDS = ('rule', 'imported', 'local-fn')

def load(corpus):
    out = []
    base = 'out2' if os.path.isdir(os.path.join(HERE, 'out2', corpus)) and glob.glob(os.path.join(HERE, 'out2', corpus, '*.json')) else 'out'
    print(f'(reading {base}/{corpus})')
    for f in sorted(glob.glob(os.path.join(HERE, base, corpus, '*.json'))):
        d = json.load(open(f))
        out.append(d)
    return out

def m1_m3(files):
    """name coincidences (same name same type in >=2 top rules) and same name different type"""
    res = {'files': 0, 'slots': 0, 'names': 0, 'shared_pairs': 0, 'shared_slots': 0,
           'files_with_shared': 0, 'sndt_names': 0, 'sndt_files': 0, 'sndt': [],
           'untyped_slots': 0}
    per_pair = []
    for d in files:
        if 'error' in d: continue
        res['files'] += 1
        tops = [r for r in d['rules'] if r['kind'] == 'top']
        by_name = collections.defaultdict(list)
        for r in tops:
            for p in r['params']:
                res['slots'] += 1
                if p['type'] is None:
                    res['untyped_slots'] += 1
                by_name[p['name']].append((p['type'], r['name'], r['line']))
        res['names'] += len(by_name)
        any_shared = False
        sndt_here = False
        for nm, lst in by_name.items():
            bytype = collections.defaultdict(list)
            for t, rn, ln in lst:
                bytype[t].append((rn, ln))
            for t, rs in bytype.items():
                if t is not None and len(rs) >= 2:
                    res['shared_pairs'] += 1
                    res['shared_slots'] += len(rs)
                    any_shared = True
                    per_pair.append({'file': d['file'], 'name': nm, 'type': t, 'rules': rs})
            typed = [t for t in bytype if t is not None]
            if len(typed) >= 2:
                res['sndt_names'] += 1
                sndt_here = True
                res['sndt'].append({'file': d['file'], 'name': nm,
                                    'types': {t: [f'{rn}@{ln}' for rn, ln in rs][:3] for t, rs in bytype.items() if t is not None}})
        res['files_with_shared'] += any_shared
        res['sndt_files'] += sndt_here
    return res, per_pair

def m2(files, directives=False):
    """slot classification at calls into known rules"""
    cnt = collections.Counter()
    wit = collections.defaultdict(list)
    calls_total = collections.Counter()
    fully_short = 0; some_short = 0; known_calls = 0
    per_pair_evidence = collections.defaultdict(lambda: collections.Counter())
    for d in files:
        if 'error' in d: continue
        rules = {r['name']: r for r in d['rules']}
        topconst = {r['name'] for r in d['rules'] if r['kind'] in ('top', 'assume') and not r['params']}
        for c in d['calls']:
            calls_total[(c['callee_kind'], c['form'])] += 1
            cr = rules.get(c['caller'])
            caller_has_inputs = bool(cr and (cr['params'] or cr.get('section_inputs')))
            if c['callee_kind'] not in RULEKINDS or not c['slots']:
                continue
            if c['caller'].startswith('#') != directives:
                continue
            known_calls += 1
            nA = 0
            for s in c['slots']:
                if s['arg_kind'] == 'same' and s['scope_kind'] is not None:
                    cat = 'A same-name pass-through'
                    nA += 1
                elif s['scope_kind'] is None:
                    cat = 'C other arg, name not in scope' + (' (callee has TYPICALLY)' if s['pdefault'] else '') + (' <caller var of another name>' if s['arg_kind'] == 'othervar' else ' <expression or constant>')
                else:
                    tm = s['typematch']
                    cat = {'same': 'B other arg, same name+type in scope',
                           'diff': "B' other arg, same name in scope at other type",
                           'unknown': "B'' other arg, same name in scope, type unknown"}[tm]
                    cat += f" [{s['scope_kind']}]"
                    if 'arg_mentions' in s:
                        cat += ' (arg derived from the same name)' if s['arg_mentions'] else ' (arg independent of it)'
                if cat.startswith('C') and s['arg_kind'] == 'othervar':
                    cat = cat.replace('<caller var of another name>', '<a top-level constant>' if s['arg_var'] in topconst else '<a caller-local name of another spelling>')
                if not directives and not caller_has_inputs:
                    cat = cat + ' {caller has no inputs}'
                if c['caller'] == c['callee']:
                    cat = cat + ' {self-recursive call}'
                cnt[cat] += 1
                if cat.startswith('B other') and 'self-recursive' not in cat:
                    wit['B'].append((d['file'], c['line'], c['caller'], c['callee'], s['param'], s['ptype'], s['arg'], s['scope_kind']))
                if cat.startswith('C') and 'TYPICALLY' in cat:
                    wit['Cdef'].append((d['file'], c['line'], c['caller'], c['callee'], s['param'], s['ptype'], s['arg']))
                if c['callee_kind'] == 'rule' and c['caller'] != c['callee']:
                    key = (d['file'], s['param'], s['ptype'])
                    per_pair_evidence[key][cat[:2].strip()] += 1
            if nA == len(c['slots']) and len(c['slots']) == c['nargs']:
                fully_short += 1
            elif nA > 0:
                some_short += 1
    return cnt, wit, calls_total, known_calls, fully_short, some_short, per_pair_evidence

def sibling(files, pairs):
    """for each shared (name,type) pair: does some caller call two of its rules with different args in that slot?"""
    out = collections.Counter(); wit = []
    pairset = collections.defaultdict(set)
    for p in pairs:
        for rn, ln in p['rules']:
            pairset[(p['file'], p['name'], p['type'])].add(rn)
    for d in files:
        if 'error' in d: continue
        bycaller = collections.defaultdict(list)
        rules = {r['name']: r for r in d['rules']}
        for c in d['calls']:
            if c['callee_kind'] != 'rule' or c['caller'].startswith('#'): continue
            for s in c['slots']:
                bycaller[(c['caller'], s['param'], s['ptype'])].append((c['callee'], s['arg'], c['line']))
        for (caller, pn, pt), lst in bycaller.items():
            key = (d['file'], pn, pt)
            if key not in pairset: continue
            callees = {cl for cl, _, _ in lst if cl in pairset[key]}
            if len(callees) < 2: continue
            argsets = collections.defaultdict(set)
            pairs_ = [(cl, a) for cl, a, ln in lst if cl in pairset[key]]
            for cl, a in pairs_: argsets[a].add(cl)
            differ = any(c1 != c2 and a1 != a2 for c1, a1 in pairs_ for c2, a2 in pairs_)
            cr = rules.get(caller)
            tag = ' [caller has inputs]' if cr and cr['params'] else ' [caller has no inputs: a fixture or constant]'
            if not differ:
                out['caller supplies one value to all same-named inputs' + tag] += 1
            else:
                out['caller supplies DIFFERENT values to same-named inputs' + tag] += 1
                wit.append((d['file'], caller, pn, pt, {a: sorted(v)[:3] for a, v in argsets.items()}, bool(cr and cr['params'])))
    return out, wit

def m4(files):
    """most common shared input, factored into (i) the whole file (ii) the minimal common section"""
    rows = []
    for d in files:
        if 'error' in d: continue
        tops = [r for r in d['rules'] if r['kind'] == 'top']
        if not tops: continue
        cnt = collections.Counter()
        for r in tops:
            for p in r['params']:
                if p['type'] is not None:
                    cnt[(p['name'], p['type'])] += 1
        if not cnt: continue
        (nm, ty), k = cnt.most_common(1)[0]
        if k < 2: continue
        secs = {s['id']: s for s in d['sections']}
        def ancestors(sid):
            out = []
            while sid is not None:
                out.append(sid); sid = secs[sid]['parent']
            return out
        decl = [r for r in tops if any(p['name'] == nm and p['type'] == ty for p in r['params'])]
        anc_sets = [ancestors(r['section']) for r in decl]
        common = set(anc_sets[0])
        for a in anc_sets[1:]: common &= set(a)
        # the deepest common ancestor: first element of anc_sets[0] in common
        mca = next(s for s in anc_sets[0] if s in common)
        def in_sec(r, sid):
            return sid in ancestors(r['section'])
        dsecs = {r['section'] for r in decl}
        for scope_name, members in (('file', tops), ('section', [r for r in tops if in_sec(r, mca)]),
                                    ('each-own-section', [r for r in tops if r['section'] in dsecs])):
            N = len(members)
            D = [r for r in members if any(p['name'] == nm and p['type'] == ty for p in r['params'])]
            Dr = [r for r in D if nm in r['reads']]
            unread = [r for r in members if r not in Dr]
            un = {r['name'] for r in unread}
            mem = {r['name'] for r in members}
            dir_uses = sum(1 for (ln, kind, cs) in d.get('directive_callees', []) if un & set(cs))
            dir_total = sum(1 for (ln, kind, cs) in d.get('directive_callees', []) if mem & set(cs))
            out_rule_uses = sum(1 for r in tops if r['name'] not in mem and un & set(r['callees']))
            rows.append({'dir_uses': dir_uses, 'dir_total': dir_total, 'out_rule_uses': out_rule_uses,'file': d['file'], 'scope': scope_name, 'input': nm, 'type': ty, 'N': N,
                         'declaring': len(D), 'declaring_reading': len(Dr),
                         'unread': len(unread),
                         'unread_constants': sum(1 for r in unread if not r['params']),
                         'members_with_params': sum(1 for r in members if r['params']),
                         'unread_with_params': sum(1 for r in unread if r['params']),
                         'unread_exports': sum(1 for r in unread if r.get('export')),
                         'exports': sum(1 for r in members if r.get('export')),
                         'declared_not_read': [f"{r['name']}@{r['line']}" for r in D if r not in Dr][:5],
                         'mca_name': secs[mca]['name'], 'mca_line': secs[mca]['line']})
    return rows

def m5(files):
    """lambda / pattern binders whose names equal a callee's input inside their body"""
    cnt = collections.Counter()
    wit = collections.defaultdict(list)
    for d in files:
        if 'error' in d: continue
        calls = d['calls']
        for b in d['binders']:
            cnt[f"binders [{b['kind']}]"] += 1
            if b['shadows']:
                cnt[f"binder shadows an outer {b['shadows']} [{b['kind']}]"] += 1
                wit['shadow'].append((d['file'], b['line'], b['rule'], b['name'], b['kind'], b['shadows'], b['type'], b['shadow_type']))
            if b.get('shadows_rule'):
                cnt[f"binder spelled like a top-level rule [{b['kind']}]"] += 1
            rng = b.get('body_calls')
            if not rng: continue
            matched = False
            for c in calls[rng[0]:rng[1]]:
                if c['callee_kind'] not in RULEKINDS: continue
                for s in c['slots']:
                    if s['param'] == b['name']:
                        matched = True
                        if s['arg_kind'] == 'same':
                            cnt[f"body call passes the binder to the same-named input [{b['kind']}]"] += 1
                            wit['same'].append((d['file'], c['line'], c['callee'], b['name']))
                        else:
                            cnt[f"body call passes OTHER arg to an input named like the binder [{b['kind']}]"] += 1
                            wit['other'].append((d['file'], c['line'], c['callee'], b['name'], s['arg']))
                # binder in scope but input of same name omitted (partial app)
            if matched:
                cnt[f"binders whose body calls a rule with a same-named input [{b['kind']}]"] += 1
    return cnt, wit

def m6(files):
    cnt = collections.Counter()
    args = collections.Counter()
    for d in files:
        if 'error' in d: continue
        for c in d['calls']:
            k = c['callee_kind']
            grp = {'rule': 'same-file rule', 'imported': 'imported rule (sibling file)', 'local-fn': 'WHERE-local function',
                   'external': 'prelude/library or unresolved', 'constructor': 'constructor',
                   'rule-as-value': 'rule used as a value (bare)', 'assume': 'ASSUME-declared'}.get(k, 'call of a local binder (' + k + ')')
            if c['caller'].startswith('#'):
                grp = grp + ' {in a directive}'
            if c['form'] == 'bare':
                cnt[(grp, 'bare')] += 1; continue
            cnt[(grp, c['form'])] += 1
            if c['form'] == 'pos':
                args[(grp, min(c['nargs'], 3))] += 1
    return cnt, args

def main():
    corpus = sys.argv[1]
    files = load(corpus)
    errs = [d for d in files if 'error' in d]
    ok = [d for d in files if 'error' not in d]
    print(f'## corpus {corpus}: {len(files)} files, {len(errs)} failed to extract, '
          f"{sum(d['nlines'] for d in ok)} lines, {sum(len([r for r in d['rules'] if r['kind']=='top']) for d in ok)} top-level rules, {sum(len(d['calls']) for d in ok)} application nodes")
    for e in errs[:5]:
        print('  ERR', short(e['file']), e['error'][:200])
    r1, pairs = m1_m3(ok)
    print('\n### M1 name coincidences / M3 same name different type')
    for k in ('files', 'slots', 'untyped_slots', 'names', 'shared_pairs', 'shared_slots', 'files_with_shared', 'sndt_names', 'sndt_files'):
        print(f'  {k}: {r1[k]}')
    cnt, wit, calls_total, known_calls, fully_short, some_short, ev = m2(ok)
    dcnt, dwit, _, dknown, dfully, dsome, _ = m2(ok, directives=True)
    # per shared pair, evidence
    pe = collections.Counter()
    for p in pairs:
        e = ev.get((p['file'], p['name'], p['type']), {})
        a = e.get('A', 0); b = e.get('B', 0)
        if a and b: pe['pairs with both A and B calls'] += 1
        elif a: pe['pairs with only A (pass-through) calls'] += 1
        elif b: pe['pairs with only B (different arg, same name+type in scope) calls'] += 1
        else: pe['pairs with no in-file call evidence either way'] += 1
    for k, v in sorted(pe.items()):
        print(f'  {k}: {v}')
    sib, sibw = sibling(ok, pairs)
    for k, v in sorted(sib.items()):
        print(f'  (caller, input) groups where {k}: {v}')
    print('\n### M2 slots at calls into known rules (same file, sibling import, WHERE-local)')
    print(f'  calls into known rules with >=1 positional/named arg: {known_calls}; every slot pass-through: {fully_short}; some but not all: {some_short}')
    tot = sum(cnt.values())
    for k, v in sorted(cnt.items(), key=lambda x: -x[1]):
        print(f'  {v:6d} ({100*v/tot:5.1f}%)  {k}')
    print(f'\n### M2b the same, at calls from top-level directives (#EVAL, #ASSERT, ...): {dknown} calls; every slot pass-through {dfully}')
    tot = sum(dcnt.values()) or 1
    for k, v in sorted(dcnt.items(), key=lambda x: -x[1]):
        print(f'  {v:6d} ({100*v/tot:5.1f}%)  {k}')
    rows = m4(ok)
    print('\n### M4 factoring the most common shared input')
    for scope in ('file', 'section', 'each-own-section'):
        rs = [r for r in rows if r['scope'] == scope]
        if not rs: continue
        N = sum(r['N'] for r in rs); U = sum(r['unread'] for r in rs)
        Dr = sum(r['declaring_reading'] for r in rs); D = sum(r['declaring'] for r in rs)
        print(f"  scope={scope}: files {len(rs)}; definitions {N}; declaring {D}; declaring&reading {Dr}; would get an unread input {U} ({100*U/max(N,1):.1f}%); of which constants {sum(r['unread_constants'] for r in rs)}, @export {sum(r['unread_exports'] for r in rs)} (of {sum(r['exports'] for r in rs)} exports in scope)")
        med = sorted(100*r['unread']/r['N'] for r in rs)
        print(f"    per-file unread share: median {med[len(med)//2]:.0f}%, files with >50% unread {sum(1 for x in med if x>50)}")
        mp = sum(r['members_with_params'] for r in rs); up = sum(r['unread_with_params'] for r in rs)
        print(f"    rules with >=1 input of their own: {mp}; of these, would get an unread input: {up} ({100*up/max(mp,1):.1f}%)")
        print(f"    top-level directives using an in-scope definition: {sum(r['dir_total'] for r in rs)}; of which use one that would carry an unread input: {sum(r['dir_uses'] for r in rs)}; out-of-scope rules referencing such a definition: {sum(r['out_rule_uses'] for r in rs)}")
    cnt5, wit5 = m5(ok)
    print('\n### M5 binders')
    for k, v in sorted(cnt5.items()):
        print(f'  {v:6d}  {k}')
    cnt6, args6 = m6(ok)
    print('\n### M6 application sites by callee and form')
    for k, v in sorted(cnt6.items(), key=lambda x: -x[1]):
        print(f'  {v:6d}  {k[0]} / {k[1]}')
    print('  positional, by arg count (1, 2, 3+):')
    for g in sorted({k[0] for k in args6}):
        print(f'    {g}: ' + ', '.join(str(args6[(g, n)]) for n in (1, 2, 3)))
    json.dump({'dwit': dwit, 'sibw': sibw, 'm1': r1, 'pairs': pairs, 'm2': dict(cnt), 'm2wit': {k: v for k, v in wit.items()},
               'm4': rows, 'm5': dict(cnt5), 'm5wit': wit5, 'm6': {f'{a}|{b}': v for (a, b), v in cnt6.items()},
               'm6args': {f'{a}|{b}': v for (a, b), v in args6.items()}},
              open(os.path.join(HERE, f'agg-{corpus}.json'), 'w'), indent=0, default=str)

if __name__ == '__main__':
    main()
