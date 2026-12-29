import json,glob,collections,sys
S=sys.argv[1]; corp=sys.argv[2]
cnt=collections.Counter(); wit=[]
for f in sorted(glob.glob(f'{S}/out2/{corp}/*.json')):
  d=json.load(open(f)); rules={r['name']:r for r in d['rules']}
  tops=[r for r in d['rules'] if r['kind']=='top']
  pc=collections.Counter((p['name'],p['type']) for r in tops for p in r['params'] if p['type'])
  top1 = pc.most_common(1)[0][0] if pc else None
  for c in d['calls']:
    if c['callee_kind'] not in ('rule','imported','local-fn') or c['caller'].startswith('#'): continue
    selfc = c['caller']==c['callee']
    cr=rules.get(c['caller'],{}); ins=[p['name'] for p in cr.get('params',[])]+[p['name'] for p in cr.get('section_inputs',[])]
    for s in c['slots']:
      if not s['scope_kind']: continue
      key=(s['param'],s['ptype'])
      share = 'most-common input of the file' if key==top1 else ('shared by >=2 rules' if pc[key]>=2 else 'declared by one rule')
      if s['arg_kind']=='same': k='A'
      elif s['typematch']!='same': k="B' (type differs: loud)"
      elif any(s['arg']==f"{x}'s {s['param']}" for x in ins): k='A (explicit projection of the opened field)'
      else: k='B'
      if selfc: k += ' self-recursive'
      cnt[(k, share)]+=1
      if k=='B' and share!='declared by one rule': wit.append((d['file'].split('/examples/')[-1].split('subjects/')[-1], c['line'], c['caller'][:40], c['callee'][:40], s['param'], s['ptype'], s['arg'][:60], share))
for k,v in sorted(cnt.items()): print(f'{v:6d}  {k[0]:45s} {k[1]}')
print(len(wit))
for w in wit: print(w)
