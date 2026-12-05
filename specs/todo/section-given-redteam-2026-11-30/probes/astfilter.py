#!/usr/bin/env python3
"""Reduce an `l4 ast` pretty-show dump: drop Anno.extra / Anno.payload blocks,
collapse Anno.range to its start line, keep mixfixCanonical if present.
Line-based, relies on pretty-show putting each record field on its own line."""
import sys, re

FIELD_RE = re.compile(r'^(\s*)([{,]) (\w+) =(.*)$')

def indent(s):
    return len(s) - len(s.lstrip(' '))

def run(inp, out):
    lines = inp.read().split('\n')
    i = 0
    n = len(lines)
    while i < n:
        ln = lines[i]
        m = FIELD_RE.match(ln)
        if m and m.group(3) in ('extra', 'payload', 'range'):
            ind = len(m.group(1))
            j = i + 1
            while j < n and (lines[j].strip() == '' or indent(lines[j]) > ind):
                j += 1
            block = lines[i:j]
            fld = m.group(3)
            if fld == 'range':
                startline = None
                for b in block:
                    mm = re.search(r'\bline = (\d+)', b)
                    if mm:
                        startline = mm.group(1)
                        break
                out.write(f"{m.group(1)}{m.group(2)} range = {startline if startline else 'Nothing'}\n")
            elif fld == 'extra':
                mix = None
                for b in block:
                    mm = re.search(r'mixfixCanonical = (Just .*)$', b)
                    if mm:
                        mix = mm.group(1)
                # keep only an atomic marker; mixfix canonical name may span lines, skip
                out.write(f"{m.group(1)}{m.group(2)} extra = {'MIX' if mix else 'NOX'}\n")
            else:
                out.write(f"{m.group(1)}{m.group(2)} payload = []\n")
            i = j
            continue
        out.write(ln + '\n')
        i += 1

if __name__ == '__main__':
    run(sys.stdin, sys.stdout)
