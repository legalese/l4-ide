"""SILENT sites of migr2 (each-own-section and file), split by whether the caller declares the factored name itself."""
import json,glob,collections,sys,random,re
S=sys.argv[1]
for corp in sys.argv[2:]:
  cnt=collections.Counter(); wit=collections.defaultdict(list)
  for f in sorted(glob.glob(f'{S}/out2/{corp}/*.json')):
    d=json.load(open(f))
    if 'error' in d: continue
    tops=[r for r in d['rules'] if r['kind']=='top']
    pc=collections.Counter((p['name'],p['type']) for r in tops for p in r['params'] if p['type'])
    if not pc or pc.most_common(1)[0][1]<2: continue
    nm,ty=pc.most_common(1)[0][0]
    decl=[r for r in tops if any(p['name']==nm and p['type']==ty for p in r['params'])]
    dsecs={r['section'] for r in decl}
    rules={r['name']:r for r in d['rules']}
    consts={r['name'] for r in d['rules'] if not r['params']}
    for scope,members in (('file',tops),('each-own-section',[r for r in tops if r['section'] in dsecs])):
      mem={r['name'] for r in members}; D={r['name'] for r in members if r in decl}
      for c in d['calls']:
        if c['callee_kind']!='rule' or c['callee'] not in D or c['caller'].startswith('#'): continue
        for s in c['slots']:
          if (s['param'],s['ptype'])!=(nm,ty): continue
          cr=rules.get(c['caller'],{}); ins=[p['name'] for p in cr.get('params',[])]
          same = s['scope_kind'] and (s['arg_kind']=='same' or any(s['arg']==f"{x}'s {nm}" for x in ins))
          if same or not (c['caller'] in mem or s['scope_kind']): continue
          owns = s['scope_kind'] is not None
          who = ('caller already has the name in scope' if owns else ('caller is a constant (no inputs), acquires it by factoring' if not cr.get('params') else 'caller has other inputs, acquires the name by factoring'))
          a=s['arg']
          if re.fullmatch(r'-?[0-9/.]+|".*|TRUE|FALSE|NOTHING|EMPTY|\(0 MINUS 1\)', a) or a in consts: kind='literal or named constant'
          elif s.get('arg_mentions'): kind='derived from the same name'
          elif re.search(r"'s ", a) and s['arg_kind']!='othervar': kind='projection or expression'
          elif s['arg_kind']=='othervar': kind='another variable'
          else: kind='projection or expression'
          if c['caller']==c['callee']: kind+=' [self-call]'
          cnt[(scope,who,kind)]+=1
          if scope=='each-own-section': wit[who].append((d['file'].split('/examples/')[-1].split('subjects/')[-1], c['line'], c['caller'][:40], nm[:30], a[:50], kind))
  print(corp)
  for k,v in sorted(cnt.items()): print(f'  {v:5d}  {k[0]:17s} {k[1]:60s} {k[2]}')
  import collections as C2; print("  by file:", C2.Counter(w[0].split("/")[-1] for ws in wit.values() for w in ws).most_common(8)); random.seed(9)
  for who,ws in wit.items():
    print('  --', who)
    for w in random.sample(ws, min(5,len(ws))): print('    ', w)
