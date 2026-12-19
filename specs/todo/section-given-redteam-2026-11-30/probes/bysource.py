import json,glob,collections,sys
S=sys.argv[1]
for corp in sys.argv[2:]:
  cnt=collections.Counter()
  for f in sorted(glob.glob(f'{S}/out2/{corp}/*.json')):
    d=json.load(open(f))
    if 'error' in d: continue
    rules={r['name']:r for r in d['rules']}
    for c in d['calls']:
      if c['callee_kind'] not in ('rule','imported','local-fn') or c['caller'].startswith('#') or c['caller']==c['callee']: continue
      cr=rules.get(c['caller'],{}); ins=[p['name'] for p in cr.get('params',[])]+[p['name'] for p in cr.get('section_inputs',[])]
      for s in c['slots']:
        if not s['scope_kind']: continue
        if s['arg_kind']=='same' or any(s['arg']==f"{x}'s {s['param']}" for x in ins): k='right'
        elif s['typematch']=='same': k='WRONG, same type (silent)'
        elif s['typematch']=='diff': k='type differs (loud)'
        else: k='type unknown'
        cnt[(s['scope_kind'],k)]+=1
  print(corp)
  for sk in sorted({k[0] for k in cnt}):
    print(f'  source={sk:15s} ' + '; '.join(f'{k} {cnt[(sk,k)]}' for k in ('right','WRONG, same type (silent)','type differs (loud)','type unknown') if cnt[(sk,k)]))
