import json,glob,collections,sys
S=sys.argv[1]
for corp in sys.argv[2:]:
  cnt=collections.Counter(); files=0
  for f in sorted(glob.glob(f'{S}/out2/{corp}/*.json')):
    d=json.load(open(f))
    if 'error' in d: continue
    tops=[r for r in d['rules'] if r['kind']=='top']
    pc=collections.Counter((p['name'],p['type']) for r in tops for p in r['params'] if p['type'])
    if not pc or pc.most_common(1)[0][1]<2: continue
    files+=1
    top1=pc.most_common(1)[0][0]
    rules={r['name']:r for r in d['rules']}
    for c in d['calls']:
      if c['callee_kind'] not in ('rule','local-fn'): continue
      for s in c['slots']:
        if (s['param'],s['ptype'])!=top1: continue
        where='directive' if c['caller'].startswith('#') else ('self-call' if c['caller']==c['callee'] else 'rule body')
        cr=rules.get(c['caller'],{}); ins=[p['name'] for p in cr.get('params',[])]
        if s['scope_kind'] and (s['arg_kind']=='same' or any(s['arg']==f"{x}'s {s['param']}" for x in ins)): k='drop (fill supplies the same value)'
        elif s['scope_kind'] and s['typematch']=='same': k='must become WITH; silent if forgotten'
        elif s['scope_kind']: k='must become WITH; loud if forgotten (type differs)'
        else: k='must become WITH; loud if forgotten (nothing to fill from)'
        cnt[(where,k)]+=1
  print(corp, 'files with a shared most-common input:', files)
  for k,v in sorted(cnt.items()): print(f'  {v:6d}  {k[0]:10s} {k[1]}')
