import hashlib
def load(p,strip):
  d={}
  for l in open(p):
    i,x=l.rstrip('\n').split('\t',1)
    if strip: x,fit=x.rsplit('\t',1)
    d[i]=(x if x.startswith('FAIL') else hashlib.md5(x.encode()).digest(), strip and fit)
  return d
port=load('outT/forms.txt',True); h=load('hT.f',False)
zt={l.split('\t')[0]:l.rstrip('\n').split('\t') for l in open('outT/times.tsv')}
c={}
for l in open('hT.t'):
  r=l.rstrip('\n').split('\t'); i=r[0]; z='norm ok' if zt[i][3]=='1' else 'norm timeout'
  if len(r)<5: k='HVM timeout/died'
  elif isinstance(h[i][0],str): k='HVM '+h[i][0]
  elif isinstance(port[i][0],str): k='HVM ok, reference '+port[i][0]
  elif h[i][0]==port[i][0]: k='same'
  else: k='DIFFERENT, reference fits 60 bits: '+port[i][1]
  c.setdefault((z,k),[]).append(i)
for k,v in c.items(): print(k,len(v),v[:10])
