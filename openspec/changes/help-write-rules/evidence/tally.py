import json,re,ast,collections,sys
S=sys.argv[1]; R=[ast.literal_eval(x) for x in json.load(open(S+'/suggest.json'))]
exec(open(S+'/suggest.py').read().split('def loopline')[0].split("E=re.compile")[1].join(["E=re.compile",""])) if False else None
def fnline(L,n):
    ind=len(L[n-1])-len(L[n-1].lstrip())
    for i in range(n-1,-1,-1):
        m=re.match(r'^(\s*)(pub |export |inline )*fn .*\{$',L[i])
        if m and len(m[1])<ind: return i
T=collections.Counter();K=collections.Counter();ok=[];local=0;false=0
for (f,(ln,col,msg,goal)),kind,x in R:
    k=re.search(r'\(([^()]*)\)$',msg)[1]; k=re.sub(r'^[ui]\w+ (overflow|cast|range)',r'int \1',k); T[k]+=1
    if kind!='assert': continue
    text=x[0]
    if text=='std.debug.assert(false);': false+=1; continue
    L=open(S+'/own/src/'+f).read().split('\n'); i=fnline(L,ln)
    sig=L[i]; params=set(re.findall(r'(\w+)\s*:',sig[sig.index('('):]))
    top=set(re.findall(r'^(?:pub )?(?:const|fn|var) (\w+)','\n'.join(L),re.M))
    body=text[len('std.debug.assert('):-2]
    roots=set(re.findall(r'(?<![\w.@])([A-Za-z_]\w*)',body))-{'and','or','null','true','false'}
    if roots<=params|top: K[k]+=1; ok.append((f,ln,body,x[1],x[2]))
    else: local+=1
print('false',false,'names a local',local,'usable',len(ok),'of',len(R)); print({k:(K[k],T[k]) for k in T})
import random; random.seed(1)
for o in random.sample(ok,min(22,len(ok))): print(o)
print('caller errors added, median', sorted(o[4] for o in ok)[len(ok)//2])
