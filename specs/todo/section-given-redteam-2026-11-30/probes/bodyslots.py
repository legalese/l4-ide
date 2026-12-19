"""Body-call argument slots into known rules, by what a fill would do (report §3.2 M2 rows)."""
import json,glob,collections,sys
S=sys.argv[1]
for corp in sys.argv[2:]:
  c=collections.Counter()
  for f in glob.glob(f'{S}/out2/{corp}/*.json'):
    d=json.load(open(f))
    if 'error' in d: continue
    rules={r['name']:r for r in d['rules']}
    for cl in d['calls']:
      if cl['callee_kind'] not in ('rule','imported','local-fn'): continue
      if cl['caller'].startswith('#'): c['directive slots']+=len(cl['slots']); continue
      ins=[p['name'] for p in rules.get(cl['caller'],{}).get('params',[])]
      for s in cl['slots']:
        if not s['scope_kind']: k='name not in scope (an omission is loud)'
        elif s['arg_kind']=='same' or any(s['arg']==f"{x}'s {s['param']}" for x in ins): k='same-named value passed (a fill is right)'
        elif s['typematch']=='same': k='other value, same name+type in scope (an omission is silent)'
        else: k='other value, same name at other or unknown type (loud)'
        if cl['caller']==cl['callee']: k+=' [self-call]'
        c[k]+=1
  tot=sum(v for k,v in c.items() if k!='directive slots')
  print(corp,'body-call slots',tot,'directive slots',c['directive slots'])
  for k,v in sorted(c.items()):
    if k!='directive slots': print(f'   {v:6d} {100*v/tot:5.1f}%  {k}')
