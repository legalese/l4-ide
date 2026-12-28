#!/usr/bin/env python3
"""bare-duties.py: list every rule that imposes a duty, ban or permission, takes no input and tests nothing,
and beside it each other rule of the same module whose @ref is the same or overlaps and that no duty calls.

Why: a duty with no input says "must" in every case.
If the text puts a condition on it, the condition has to be in the rule.
The usual way that goes wrong: the condition sits in a function of its own beside the duty (a companion, often
`GIVETH A MAYBE BOOLEAN`) that only the tests and the seat modules call, so the duty is owed whatever the facts.
Each line printed here is either to be joined (the duty takes the companion's inputs and calls it) or to be explained in
NOTES.md (the text puts no condition on it, a clock runs from an event, or the condition cannot be joined).

How it reads: from the parse that `l4 ast` prints, not from the text.
That dump is for debugging and is not a stable format: if a new l4 changes it, the constructor names in TEST_HEADS and
DUTY_HEADS below, and the field names the functions read, are where to mend.
A rule is a duty rule when its body holds a Regulative (PARTY or EVERY ... MUST, MAY, SHANT or DO ...).
It takes no input when it has no GIVEN of its own (a GIVEN on a section is not read), and tests nothing when its body holds
no IF, BRANCH, CONSIDER or WHERE.
A file with none of the words MUST, MAY, SHANT or DO in its code (not in a comment, a string, a name between backticks or an annotation) is not parsed (it holds no duty rule),
which keeps the very large dumps of seat and test modules out of the way.
On the Companies Act row, whose seat module is 3.6 MB and holds the word MUST once, in a comment, one parse of it takes about 2.3 GB, and four workers parsing the biggest modules at once peaked at 18.8 GB over five `l4` processes, and one parse was killed.
A function is "called" when its name appears in the body of any duty rule of the same module.
The listing puts, under each bare duty that has a companion, who does what and the companion's inputs, so that the decision can be made from it:
join the duty only if every input is a condition on the duty and none is the act itself (the case of s 44 of the Supreme Court of Judicature Act).
With --joined it also lists each duty that takes inputs and calls a function of the same lines (the other way round), with the
duty's party and act beside the inputs it takes.
Not a gate: it exits 0 whatever it finds (a file it cannot read is named in a PROBLEM line and counted in the last line), and says in
the last line how many duty rules, bare ones and bare ones with a companion.

What it does not see, so that nobody reads its silence as an all-clear:
- a duty that takes an input and tests nothing, such as one whose only input is the company's name or a number of days: it is owed in every case just the same;
- a duty with a WHERE, or an IF only in its HENCE or LEST, which count as tests here though they test nothing about whether the duty arises;
- a function in an imported module, one reached through a helper or an AKA name, one whose @ref does not match the duty's (`s 7` against `Section 7 of the Act`; `s 4` against `s 4(2)`),
  and one that a different duty calls; a bare duty that another rule already guards (`IF test THEN the duty ELSE FULFILLED`) is listed as bare, with that rule as its companion;
- a duty reached only through another rule's HENCE (owed after that rule's duty is met, not in every case), and, on the unstable build, an `EVERY ... WHO condition` rule (its WHO tests something);
- a function with a mixfix name (`a` `is on or before` `b`), which is printed and compared under its first part only;
- a joined duty's second function: once a duty calls one function it takes an input and is no longer listed, so a second function beside it (one for "applies", one for "is lifted") is not mentioned again;
- whether the function means "the duty applies", "the duty is lifted" or "the duty was kept": that is for the reader (SKILL.md, step 7).

Both copies of this file (Commons `.claude/skills/encoding-a-subject/` and l4-ide `skills/encoding-a-subject/assets/`) are the same bytes: change one, copy it to the other in the same change.
The tests for it are in Commons, `.claude/skills/encoding-a-subject/tests/run-tests.sh`.

Run:  bare-duties.py [--l4 PATH] [-j N] [--quiet] [--joined] ROW_FOLDER_OR_FILE.l4 ...      (l4: --l4, else $L4, else `l4` on PATH)
Needs Python 3 and an l4 whose `ast` command prints the tree (main 124 and unstable-20261228 do).
Tested on the Supreme Court of Judicature Act row of Commons, which has 33 duty rules: 20 bare before its duties were joined
to their conditions, 12 after.
"""
import concurrent.futures, os, re, subprocess, sys

TEST_HEADS = {'IfThenElse', 'MultiWayIf', 'Consider', 'Where'}   # a duty body that holds one of these tests something
DUTY_HEADS = {'Regulative'}
TOK = re.compile(r'"(?:\\.|[^"\\])*"|[()\[\]{},=]|[^\s()\[\]{},="]+', re.S)


def fix_quotes(line):
    """`l4 ast` prints a string without escaping the quotation marks inside it, and a name may hold some, or end in a backslash:
    a string runs from the first quotation mark of its line to the last (a `TStringLit` line holds two strings, which this joins, and no name sits on such a line)."""
    i, j = line.find('"'), line.rfind('"')
    if i < 0 or i == j:
        return line
    return line[:i] + '"' + line[i + 1:j].replace('\\', '\\\\').replace('"', '\\"') + '"' + line[j + 1:]


def dump_lines(l4, path):
    """The `l4 ast` dump with its `payload` token lists dropped: they are most of the bytes and none of the meaning.
    A string in the dump is not always escaped (a comment with "quotes" in it prints them bare) and a string may run over
    several lines, so quotes are not counted: inside a payload, a line ends the payload only when it is indented no deeper than
    the `payload =` line and its first character is one that closes or separates a record field: ) ] } or a comma."""
    p = subprocess.Popen([l4, 'ast', path], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, errors='replace')
    skip = None
    out = []
    for line in p.stdout:
        stripped = line.lstrip(' ')
        ind = len(line) - len(stripped)
        if skip is not None:
            if stripped.strip() == '' or ind > skip or stripped[0] not in ')]},':
                continue
            skip = None
        if re.search(r'\bpayload =\s*$', line):
            skip = ind
            out.append(line.rstrip() + ' []\n')
            continue
        out.append(fix_quotes(line))
    err = p.stderr.read()
    rc = p.wait()
    return out, rc, err


class Parser:
    def __init__(self, text):
        self.t = TOK.findall(text)
        self.i = 0

    def term(self):
        x = self.t[self.i]
        if x == '(' or x == '[':
            close = ')' if x == '(' else ']'
            self.i += 1
            items = []
            while self.t[self.i] != close:
                if self.t[self.i] == ',':
                    self.i += 1
                    continue
                items.append(self.app())
            self.i += 1
            return ('L' if x == '[' else 'G', items)
        if x == '{':
            self.i += 1
            d = {}
            while self.t[self.i] != '}':
                if self.t[self.i] == ',':
                    self.i += 1
                    continue
                name = self.t[self.i]
                self.i += 2
                d[name] = self.app()
            self.i += 1
            return ('R', d)
        self.i += 1
        return x

    def app(self):
        items = [self.term()]
        while self.i < len(self.t) and self.t[self.i] not in ')]},':
            items.append(self.term())
        if len(items) == 1:
            return items[0]
        return ('A', items)


def walk(n):
    """Every node below n, as (head, node) for applications."""
    if isinstance(n, tuple):
        if n[0] == 'A':
            yield n[1][0], n
            for x in n[1][1:]:
                yield from walk(x)
        elif n[0] == 'R':
            for v in n[1].values():
                yield from walk(v)
        else:
            for x in n[1]:
                yield from walk(x)


def first(n, head):
    for h, x in walk(n):
        if h == head:
            return x
    return None


def unquote(tok):
    return re.sub(r'\\(.)', r'\1', tok[1:-1])


def strings_after(n, head):
    """The string argument of every `head "..."` node below n (names are NormalName "...")."""
    out = []
    for h, x in walk(n):
        if h == head:
            for a in x[1][1:]:
                if isinstance(a, str) and a.startswith('"'):
                    out.append(unquote(a))
    return out


def line_of(anno_group):
    for h, x in walk(anno_group):
        if h == 'MkSrcPos':
            r = x[1][1] if len(x[1]) > 1 else None
            if isinstance(r, tuple) and r[0] == 'R' and 'line' in r[1]:
                return int(r[1]['line'])
    return 0


def refs_of(decide):
    """(text, line) of each @ref of the rule, and the source ranges they cite as (src:a-b)."""
    out = []
    for h, x in walk(decide):
        if h == 'MkRef':
            for a in x[1][1:]:
                if isinstance(a, str) and a.startswith('"'):
                    out.append(unquote(a))
    return out


def src_ranges(ref):
    """Each source locator of an @ref as (file id, first line, last line): (src:12-14), (src:act:12-14) and (src:20-21; src:30)."""
    out = []
    for m in re.finditer(r'\bsrc:(?:([^\s:;()]+):)?(\d+)(?:-(\d+))?', ref):
        out.append((m.group(1) or '', int(m.group(2)), int(m.group(3) or m.group(2))))
    return out


def ref_key(ref):
    return re.sub(r'\([^()]*\bsrc:[^()]*\)', '', ref.replace('@ref', '')).strip()


def overlaps(r1, r2):
    for a in r1:
        for b in r2:
            if ref_key(a) and ref_key(a) == ref_key(b):
                return True
            for x in src_ranges(a):
                for y in src_ranges(b):
                    if x[0] == y[0] and x[1] <= y[2] and y[1] <= x[2]:
                        return True
    return False


def deontons(body):
    """(party, action) of each MkDeonton in body, read from its `party` (or `subject`) and `action` fields; HENCE and LEST parts count too."""
    out = []
    for h, x in walk(body):
        if h == 'MkDeonton' and isinstance(x[1][-1], tuple) and x[1][-1][0] == 'R':
            rec = x[1][-1][1]
            party = strings_after(rec.get('party') or rec.get('subject') or ('L', []), 'NormalName')[:1]   # main 124 says party, unstable-20261228 subject
            action = strings_after(rec.get('action', ('L', [])), 'NormalName')[:1]
            out.append((party[0] if party else '?', action[0] if action else '?'))
    return out


def rules_of(tree):
    rules = []
    for h, d in walk(tree):
        if h != 'Decide':
            continue
        md = first(d, 'MkDecide')
        if md is None:
            continue
        sig = first(md, 'MkTypeSig')
        app = first(md, 'MkAppForm')
        body = md[1][-1]
        names = strings_after(app, 'NormalName') if app else []
        givens = [x for h2, x in walk(sig) if h2 == 'MkOptionallyTypedName'] if sig else []
        heads = {h2 for h2, _ in walk(body) if isinstance(h2, str)}   # a head can be a bracketed group, as in (-1) % 1
        refs = refs_of(d)
        # the line of the first thing written: the @ref line if there is one, else the rule's own first line
        line = 0
        for h2, x in walk(d):
            if h2 == 'MkRef':
                line = line_of(x)
                break
        if not line:
            line = line_of(d[1][1])
        rules.append(dict(
            name=names[0] if names else '?',
            line=line,
            refs=refs,
            ngiven=len(givens),
            duty=bool(heads & DUTY_HEADS),
            tests=bool(heads & TEST_HEADS),
            givens=[(strings_after(x, 'NormalName') + ['?', '?'])[:2] for x in givens],
            deontons=deontons(body),
            calls=set(strings_after(body, 'NormalName')),
            giveth=' '.join(s for s in strings_after(first(md, 'MkGivethSig') or ('L', []), 'NormalName')) if first(md, 'MkGivethSig') else '',
        ))
    return rules


MODALS = re.compile(r'\b(MUST|MAY|SHANT|DO)\b')
# What the lexer does not read as code, so that a MUST in it is no duty: a string, a name between backticks, a line comment (-- or //),
# a block comment ({- -} or /* */), an annotation (@ref, @desc, @nlg, @export, any @name, to the end of its line, except @nonassertable, whose
# line is code), an inline annotation ([...] or <<...>>).
# The first match on the left wins, as in the lexer, so a -- inside a string stays in the string.
# Where it is not sure it parses: a block comment that holds another one (it is not clear here where the outer one ends) puts the whole file
# to the parse.
# A false "skip" is the one failure that is silent, because a file that is skipped has no duty rule to report; a needless parse only costs time.
NON_CODE = re.compile(
    r'"(?:\\\^[@-_]|\\.|[^"\\])*"|`[^`\n]*`'
    r'|@(?!nonassertable\b)[^\W\d_][^\n]*|\[(?:\\.|[^\]\\])*\]|<<(?:\\.|[^\\>]|>(?!>))*>>'
    r'|--[^\n]*|//[^\n]*|\{-.*?-\}|/\*.*?\*/', re.S)
def code_of(text):
    for m in NON_CODE.finditer(text):
        if m.group()[:2] in ('{-', '/*') and re.search(r'\{-|/\*', m.group()[2:]):
            return text   # a comment inside a comment: do not guess where it ends, parse the file
    return NON_CODE.sub(' ', text)


def check_file(l4, path):
    try:
        with open(path, encoding='utf-8', errors='replace') as fh:
            if not MODALS.search(code_of(fh.read())):
                return (0, [], []), None   # no MUST, MAY, SHANT or DO in the code: no duty rule, and no need for a dump
    except OSError as e:
        return None, 'could not open %s: %s' % (path, e)
    lines, rc, err = dump_lines(l4, path)
    text = ''.join(lines)
    if not text.strip():
        return None, 'l4 ast printed nothing for %s (exit %s): %s' % (path, rc, err.strip()[:200])
    try:
        tree = Parser(text).app()
    except Exception as e:
        return None, 'could not read the dump of %s: %s' % (path, e)
    rules = rules_of(tree)
    if os.environ.get('BARE_DUTIES_DEBUG'):
        for r in rules:
            print('  rule', {k: (sorted(v)[:5] if k == 'calls' else v) for k, v in r.items()})
    duties = [r for r in rules if r['duty']]
    called = set()
    for r in duties:
        called |= r['calls']
    bare = [r for r in duties if r['ngiven'] == 0 and not r['tests']]
    out = []
    for r in bare:
        comps = [c for c in rules if c is not r and not c['duty'] and c['name'] not in called and overlaps(r['refs'], c['refs'])]
        out.append((r, comps))
    joined = []
    for r in duties:
        if r['ngiven'] > 0:
            comps = [c for c in rules if c is not r and not c['duty'] and c['name'] in r['calls'] and overlaps(r['refs'], c['refs'])]
            if comps:
                joined.append((r, comps))
    return (len(duties), out, joined), None


def one(args):
    l4, f = args
    try:
        return f, check_file(l4, f)
    except Exception as e:   # one file the script cannot read must not cost the answer for the others
        return f, (None, 'could not read %s: %s: %s' % (f, type(e).__name__, e))


def main(argv):
    l4 = os.environ.get('L4', 'l4')
    quiet = False
    show_joined = False
    jobs = min(8, os.cpu_count() or 1)
    paths = []
    it = iter(argv)
    for a in it:
        if a == '--l4':
            l4 = next(it)
        elif a == '--quiet':
            quiet = True
        elif a == '--joined':
            show_joined = True
        elif a == '-j':
            jobs = int(next(it))
        else:
            paths.append(a)
    files = []
    for p in paths:
        if os.path.isdir(p):
            for root, _, names in os.walk(p):
                files += [os.path.join(root, n) for n in sorted(names) if n.endswith('.l4')]
        else:
            files.append(p)
    files = sorted(files)
    total_duties = total_bare = with_comp = n_joined = 0
    problems = []
    with concurrent.futures.ProcessPoolExecutor(max_workers=jobs) as ex:
        results = list(ex.map(one, [(l4, f) for f in files]))
    for f, (res, err) in results:
        if err:
            problems.append(err)
            continue
        nd, rows, joined = res
        total_duties += nd
        n_joined += len(joined)
        if show_joined:
            for r, comps in joined:
                print('%s:%d  `%s`  %s' % (f, r['line'], r['name'], ' '.join(r['refs'])))
                print('    who does what: %s' % '; '.join('`%s` `%s`' % d for d in r['deontons']))
                for c in comps:
                    print('    calls `%s` (line %d) with the inputs: %s' % (c['name'], c['line'], '; '.join('`%s` IS A %s' % (g[0], g[1]) for g in r['givens']) or '(none)'))
        for r, comps in rows:
            total_bare += 1
            if comps:
                with_comp += 1
            if not quiet:
                print('%s:%d  `%s`  %s' % (f, r['line'], r['name'], ' '.join(r['refs'])))
                if comps:
                    print('    who does what: %s' % '; '.join('`%s` `%s`' % d for d in r['deontons']))
                for c in comps:
                    print('    companion not called by any duty: `%s` (line %d, %d input%s%s)' % (
                        c['name'], c['line'], c['ngiven'], '' if c['ngiven'] == 1 else 's', ', gives ' + c['giveth'] if c['giveth'] else ''))
                    print('        its inputs: %s' % ('; '.join('`%s` IS A %s' % (g[0], g[1]) for g in c['givens']) or '(none)'))
    for p in problems[:3]:
        print('PROBLEM: ' + p)
    if len(problems) > 3:
        print('PROBLEM: and %d more files' % (len(problems) - 3))
    tail = '; %d of %d files could not be read, and are not counted' % (len(problems), len(files)) if problems else ''
    if show_joined:
        print('duty rules that take inputs and call a function of the same lines: %d' % n_joined)
    print('%d duty rules, %d with no input and no test, %d of those with a companion beside them that no duty calls%s' % (total_duties, total_bare, with_comp, tail))
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
