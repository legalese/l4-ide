"""Fill outcome at body calls (non-self, non-field sources, name in scope), split by input name length and by input type kind."""
import json,glob,collections,sys,re
S=sys.argv[1]
PRIM=re.compile(r'^(?:(?:MAYBE|LIST)\()*(NUMBER|DATE|BOOLEAN|STRING|TIME|DATETIME)\)*$')
for corp in sys.argv[2:]:
  res=collections.Counter()
  for f in glob.glob(f'{S}/out2/{corp}/*.json'):
    d=json.load(open(f))
    if 'error' in d: continue
    rules={r['name']:r for r in d['rules']}
    for c in d['calls']:
      if c['callee_kind'] not in ('rule','imported','local-fn') or c['caller'].startswith('#') or c['caller']==c['callee']: continue
      ins=[p['name'] for p in rules.get(c['caller'],{}).get('params',[])]
      for s in c['slots']:
        if not s['scope_kind'] or s['scope_kind']=='field': continue
        if s['arg_kind']=='same' or any(s['arg']==f"{x}'s {s['param']}" for x in ins): k='right'
        elif s['typematch']=='same': k='wrong'
        else: continue
        ty=s['ptype'] or ''
        tk='primitive type' if PRIM.match(ty.replace(' ','')) else 'declared type'
        ln='1-2 chars' if len(s['param'])<=2 else 'longer'
        res[(ln,tk,k)]+=1
  print(corp)
  for ln in ('1-2 chars','longer'):
    for tk in ('primitive type','declared type'):
      r=res[(ln,tk,'right')]; w=res[(ln,tk,'wrong')]
      print(f'   name {ln:9s} {tk:15s} right {r:5d} silent-wrong {w:3d} ({100*w/max(r+w,1):.1f}%)')
  for tk in ('primitive type','declared type'):
    r=sum(res[(l,tk,'right')] for l in ('1-2 chars','longer')); w=sum(res[(l,tk,'wrong')] for l in ('1-2 chars','longer'))
    print(f'   any name  {tk:15s} right {r:5d} silent-wrong {w:3d} ({100*w/max(r+w,1):.1f}%)')
