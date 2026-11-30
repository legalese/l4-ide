"""Shared (name,type) pairs that no rule-body call supplies, and a seeded sample of 15 (report corpus-8)."""
import json,glob,sys,random,collections
S=sys.argv[1]
a=json.load(open(f'{S}/agg-commons.json'))
calls=set()
for f in glob.glob(f'{S}/out2/commons/*.json'):
  d=json.load(open(f))
  for c in d['calls']:
    if c['caller'].startswith('#') or c['callee_kind']!='rule': continue
    for s in c['slots']: calls.add((d['file'],c['callee'],s['param']))
noev=[p for p in a['pairs'] if not any((p['file'],r[0],p['name']) in calls for r in p['rules'])]
print(len(noev),'of',len(a['pairs']))
random.seed(15)
for p in random.sample(noev,15):
  print(p['file'].split('subjects/')[1], '|', p['name'], ':', p['type'], '|', '; '.join(f'{r[0][:45]}@{r[1]}' for r in p['rules'][:3]))
