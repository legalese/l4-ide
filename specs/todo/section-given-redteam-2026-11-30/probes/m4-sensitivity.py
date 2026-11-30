"""M4 unread-input shares, all files vs files whose most common input is declared by >=5 rules."""
import json,sys
S=sys.argv[1]
for corp in ['canon','commons']:
  a=json.load(open(f'{S}/agg-{corp}.json'))
  for scope in ('file','each-own-section'):
    rows=[r for r in a['m4'] if r['scope']==scope]
    for lab,sel in (('all',rows),('declared by >=5 rules',[r for r in rows if r['declaring']>=5])):
      wp=sum(r['members_with_params'] for r in sel); uwp=sum(r['unread_with_params'] for r in sel)
      print(f'{corp:8s} {scope:17s} {lab:22s} files {len(sel):4d} rules-with-inputs unread {uwp}/{wp} ({100*uwp/max(wp,1):.0f}%)')
