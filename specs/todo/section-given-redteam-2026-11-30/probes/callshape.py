import json,glob,collections,sys
S=sys.argv[1]
for corp in sys.argv[2:]:
  cnt=collections.Counter()
  for f in sorted(glob.glob(f'{S}/out2/{corp}/*.json')):
    d=json.load(open(f))
    if "error" in d: continue
    rules={r["name"]:r for r in d["rules"]}
    for c in d['calls']:
      if c['callee_kind'] not in ('rule','imported','local-fn') or not c['slots']: continue
      if c['caller'].startswith('#'): grp='directive'
      else:
        cr=rules.get(c['caller'],{})
        grp='caller with inputs' if (cr.get('params') or cr.get('section_inputs')) else 'caller without inputs'
      if c['caller']==c['callee']: grp+=' (self)'
      ins=[p['name'] for p in rules.get(c['caller'],{}).get('params',[])]
      def isA(s): return s['scope_kind'] is not None and (s['arg_kind']=='same' or any(s['arg']==f"{x}'s {s['param']}" for x in ins))
      nA=sum(1 for s in c['slots'] if isA(s))
      shape='every argument fillable' if nA==len(c['slots']) else ('some fillable' if nA else 'none fillable')
      cnt[(grp,shape)]+=1
  print(corp)
  for g in sorted({k[0] for k in cnt}):
    tot=sum(v for k,v in cnt.items() if k[0]==g)
    print(f'  {g}: {tot} calls; ' + '; '.join(f'{s} {cnt[(g,s)]} ({100*cnt[(g,s)]/tot:.0f}%)' for s in ('every argument fillable','some fillable','none fillable')))
