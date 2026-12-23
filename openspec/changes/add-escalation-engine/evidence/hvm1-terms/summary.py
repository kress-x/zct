import sys,statistics as st
S,hv,fo=sys.argv[1:4]
src={l.split('\t')[0]:l.rstrip('\n').split('\t') for l in open(S+'/terms.hvm')}
port={l.split('\t')[0]:l.rstrip('\n').split('\t') for l in open(S+'/forms.txt')}
zt={l.split('\t')[0]:l.rstrip('\n').split('\t') for l in open(S+'/times.tsv')}
hf={l.split('\t')[0]:l.rstrip('\n').split('\t',1)[1] for l in open(fo)}
rows=[l.rstrip('\n').split('\t') for l in open(hv)]
B=[i for i in src if src[i][1]=='B']
print('bench terms',len(B),'skipped >60 bits',sum(src[i][4]!='1' for i in B))
cnt={};both=[]
for r in rows:
  i=r[0]
  if len(r)<5: k='HVM died/timeout'
  elif hf[i].startswith('FAIL'): k='HVM '+hf[i]
  elif port[i][1].startswith('FAIL'): k='reference '+port[i][1]
  elif port[i][1]==hf[i]: k='same'
  else: k='DIFFERENT'+(' (reference has >60-bit ints)' if port[i][2]!='1' else '')
  cnt.setdefault(k,[]).append(i)
  zok=all(zt[i][3+3*n]=='1' for n in range(5))
  if k=='same' and zok: both.append(r)
for k,v in cnt.items(): print(k,len(v),v[:12] if k!='same' else '')
def show(name,f):
  t=[f(n) for n in range(5)]; print(f'{name:34s} min {min(t)/1e6:10.3f} ms  median {st.median(t)/1e6:10.3f} ms')
for lab,w in (('each term once',lambda i:1),('each call',lambda i:int(src[i][2]))):
  print('--',lab,len(both),'terms, calls',sum(w(r[0]) for r in both))
  show('normalizer nf',lambda n:sum(w(r[0])*float(zt[r[0]][5+3*n])/20 for r in both))
  show('normalizer head',lambda n:sum(w(r[0])*float(zt[r[0]][4+3*n])/20 for r in both))
  for j,name in enumerate(['HVM parse text','HVM dups+compile','HVM build in heap','HVM reduce nf','HVM read back','HVM reduce head','HVM rest of nf + read, lazily']):
    show(name,lambda n:sum(w(r[0])*float(r[3+7*n+j]) for r in both))
  print('rewrites',sum(w(r[0])*int(r[1]) for r in both))
