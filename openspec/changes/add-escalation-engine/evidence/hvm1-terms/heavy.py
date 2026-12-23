import sys,statistics as st
z={l.split('\t')[0]:l.rstrip('\n').split('\t') for l in open('out2/times.tsv')}
p={l.split('\t')[0]:l.rstrip('\n').split('\t') for l in open('out2/forms.txt')}
for t in sys.argv[1:]:
  f=dict(l.rstrip('\n').split('\t',1) for l in open(f'hv{t}.f'))
  for l in open(f'hv{t}.t'):
    r=l.rstrip('\n').split('\t'); i=r[0]
    n=[float(z[i][5+3*k])/1e6 for k in range(5)]
    if len(r)<5: print(t,i,'DIED','norm',min(n),st.median(n)); continue
    g=lambda j:[float(r[3+7*k+j])/1e6 for k in range(5)]
    q=lambda x:f'{min(x):.3f}/{st.median(x):.3f}'
    print('tids',t,i,'norm',q(n),'| build',q(g(2)),'reduce',q(g(3)),'read',q(g(4)),'head',q(g(5)),'lazyrest',q(g(6)),'rewrites',r[1],'cells',r[2],'SAME' if f[i]==p[i][1] else 'hvm='+f[i][:50]+' ref='+p[i][1][:50])
