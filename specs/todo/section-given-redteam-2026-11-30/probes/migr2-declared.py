"""Factor each file's most common (name,type) input; classify every call site that supplies it."""
import json,glob,collections,sys
S=sys.argv[1]
for corp in sys.argv[2:]:
  cnt=collections.Counter(); wit=collections.defaultdict(list)
  for f in sorted(glob.glob(f'{S}/out2/{corp}/*.json')):
    d=json.load(open(f))
    if 'error' in d: continue
    tops=[r for r in d['rules'] if r['kind']=='top']
    pc=collections.Counter((p['name'],p['type']) for r in tops for p in r['params'] if p['type'])
    import re as _r
    if not pc or pc.most_common(1)[0][1]<2 or _r.match(r'^(?:(?:MAYBE|LIST)\()*(NUMBER|DATE|BOOLEAN|STRING)\)*$', pc.most_common(1)[0][0][1].replace(' ','')): continue
    nm,ty=pc.most_common(1)[0][0]
    decl=[r for r in tops if any(p['name']==nm and p['type']==ty for p in r['params'])]
    dsecs={r['section'] for r in decl}
    rules={r['name']:r for r in d['rules']}
    for scope,members in (('file',tops),('each-own-section',[r for r in tops if r['section'] in dsecs])):
      mem={r['name'] for r in members}
      D={r['name'] for r in members if r in decl}
      for c in d['calls']:
        if c['callee_kind']!='rule' or c['callee'] not in D: continue
        for s in c['slots']:
          if (s['param'],s['ptype'])!=(nm,ty): continue
          cr=rules.get(c['caller'],{}); ins=[p['name'] for p in cr.get('params',[])]
          same = s['scope_kind'] and (s['arg_kind']=='same' or any(s['arg']==f"{x}'s {nm}" for x in ins))
          if c['caller'].startswith('#'): k='directive: must be written WITH; loud if left out'
          elif c['caller'] in mem or s['scope_kind']:
            k = 'body: argument can be dropped (fill gives the same value)' if same else 'body: must be written WITH; SILENT if left out'
          else: k='body, caller outside the scope: must be written WITH; loud if left out'
          if c['caller']==c['callee']: k+=' [self-call]'
          cnt[(scope,k)]+=1
          if 'SILENT' in k and scope=='each-own-section': wit[corp].append((d['file'].split('/examples/')[-1].split('subjects/')[-1], c['line'], c['caller'][:40], nm, s['arg'][:50]))
  print(corp)
  for k,v in sorted(cnt.items()): print(f'  {v:6d}  {k[0]:17s} {k[1]}')
  import random; random.seed(3)
  for w in random.sample(wit[corp], min(8,len(wit[corp]))): print('   ', w)
