"""Rules flagged @export by the 6-line window, against @export lines in the source."""
import json,glob,sys,re
S=sys.argv[1]
for corp in sys.argv[2:]:
  flagged=0; src=0; mism=[]
  for f in glob.glob(f'{S}/out2/{corp}/*.json'):
    d=json.load(open(f))
    if 'error' in d: continue
    n=sum(1 for r in d['rules'] if r['kind']=='top' and r.get('export'))
    m=sum(1 for l in open(d['file'],encoding='utf-8').read().split('\n') if re.match(r'\s*@export\b',l))
    flagged+=n; src+=m
    if n!=m: mism.append((d['file'].split('/')[-1],n,m))
  print(corp,'flagged',flagged,'source lines',src,'files differing',mism)
