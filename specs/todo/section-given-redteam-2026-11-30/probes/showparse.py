"""Generic parser for Haskell Show / pretty-show output (after astfilter).
Representation:
  ('C', name, [args])     constructor application
  ('R', name, {field: v}) record
  ('T', [items])          tuple
  list                    list
  str                     string literal (decoded)
  int/float               number
"""
import re, sys

TOK = re.compile(r'''
   (?P<ws>\s+)
 | (?P<str>"(?:[^"\\]|\\[\s\S])*")
 | (?P<chr>'(?:[^'\\]|\\.[^']*)')
 | (?P<num>-?\d+(?:\.\d+)?(?:e-?\d+)?)
 | (?P<id>[A-Za-z_][A-Za-z0-9_'.]*)
 | (?P<p>[()\[\]{},=%:])
''', re.X)

ESC = {'n': '\n', 't': '\t', '\\': '\\', '"': '"', "'": "'", 'r': '\r', '&': ''}

def decode(s):
    s = re.sub(r'\\\s+\\', '', s[1:-1])
    out = []
    i = 0
    while i < len(s):
        c = s[i]
        if c != '\\':
            out.append(c); i += 1; continue
        i += 1
        c = s[i]
        if c.isdigit():
            j = i
            while j < len(s) and s[j].isdigit():
                j += 1
            out.append(chr(int(s[i:j]))); i = j; continue
        if c in ESC:
            out.append(ESC[c]); i += 1; continue
        # named control chars like \SOH: skip letters
        j = i
        while j < len(s) and s[j].isupper():
            j += 1
        if j > i:
            i = j; continue
        out.append(c); i += 1
    return ''.join(out)

CLOSE = re.compile(r'"(?=[ \t)\]},]*$|\s*:\||\s+(?:InertCtx\w+|Nothing|Just|True|False)\b)', re.M)
TOK2 = re.compile(r"""
   (?P<ws>\s+)
 | (?P<num>-?\d+(?:\.\d+)?(?:e-?\d+)?)
 | (?P<id>[A-Za-z_][A-Za-z0-9_'.]*)
 | (?P<p>[()\[\]{},=%:|])
 | (?P<q>")
""", re.X)

def tokenize(text):
    toks = []
    i = 0
    n = len(text)
    while i < n:
        m = TOK2.match(text, i)
        if not m:
            raise SyntaxError(f'bad char {text[i]!r} at {i}')
        k = m.lastgroup
        if k == 'q':
            c = CLOSE.search(text, i + 1)
            if not c:
                raise SyntaxError(f'unterminated string at {i}')
            toks.append(('s', text[i+1:c.start()]))
            i = c.end()
            continue
        i = m.end()
        if k == 'ws':
            continue
        v = m.group()
        if k == 'num':
            toks.append(('n', float(v) if ('.' in v or 'e' in v) else int(v)))
        elif k == 'id':
            toks.append(('i', v))
        else:
            toks.append(('p', v))
    return toks

class Parser:
    def __init__(self, toks):
        self.t = toks
        self.i = 0

    def peek(self):
        return self.t[self.i] if self.i < len(self.t) else ('eof', None)

    def value(self):
        # sequence of atoms; first may be constructor
        k, v = self.peek()
        if k == 'i' and v[0].isupper():
            self.i += 1
            name = v
            k2, v2 = self.peek()
            if k2 == 'p' and v2 == '{':
                return self.record(name)
            args = []
            while True:
                a = self.atom_opt()
                if a is None:
                    break
                args.append(a)
            return ('C', name, args)
        a = self.atom_opt()
        if a is None:
            raise SyntaxError(f'unexpected {self.peek()} at {self.i}')
        # NonEmpty: a :| [..]
        if self.peek() == ('p', ':') and self.i + 1 < len(self.t) and self.t[self.i+1] == ('p', '|'):
            self.i += 2
            rest = self.atom_opt()
            return [a] + (rest if isinstance(rest, list) else [rest])
        # rational: a % b
        k2, v2 = self.peek()
        if k2 == 'p' and v2 == '%':
            self.i += 1
            b = self.atom_opt()
            return ('Rat', a, b)
        return a

    def record(self, name):
        self.i += 1  # {
        fields = {}
        while True:
            k, v = self.peek()
            if k == 'p' and v == '}':
                self.i += 1
                break
            if k == 'p' and v == ',':
                self.i += 1
                continue
            fname = v
            self.i += 1
            assert self.peek() == ('p', '='), self.peek()
            self.i += 1
            fields[fname] = self.value()
        return ('R', name, fields)

    def atom_opt(self):
        k, v = self.peek()
        if k == 's' or k == 'n':
            self.i += 1
            return v
        if k == 'i':
            if v[0].isupper():
                self.i += 1
                k2, v2 = self.peek()
                if k2 == 'p' and v2 == '{':
                    return self.record(v)
                return ('C', v, [])
            # lowercase id as atom (e.g. True/False are upper; lowercase rare)
            self.i += 1
            return ('V', v)
        if k == 'p':
            if v == '(':
                self.i += 1
                if self.peek() == ('p', ')'):
                    self.i += 1
                    return ('T', [])
                first = self.value()
                items = [first]
                while self.peek() == ('p', ','):
                    self.i += 1
                    items.append(self.value())
                assert self.peek() == ('p', ')'), (self.peek(), self.i)
                self.i += 1
                if len(items) == 1:
                    return first
                return ('T', items)
            if v == '[':
                self.i += 1
                items = []
                if self.peek() == ('p', ']'):
                    self.i += 1
                    return items
                items.append(self.value())
                while self.peek() == ('p', ','):
                    self.i += 1
                    items.append(self.value())
                assert self.peek() == ('p', ']'), (self.peek(), self.i)
                self.i += 1
                return items
        return None

def parse(text):
    p = Parser(tokenize(text))
    return p.value()
