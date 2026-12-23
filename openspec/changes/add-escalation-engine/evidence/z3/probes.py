from z3 import *
import time
def t(name,s,true,false):
    out=[]
    for c in (true,false):
        s.push(); s.set('timeout',10000); s.add(Not(c)); a=time.time(); r=s.check(); out.append('%s %.1f ms'%({'unsat':'proved','sat':'rejected','unknown':'unknown'}[str(r)],(time.time()-a)*1e3)); s.pop()
    print('%-9s true: %-18s false: %s'%(name,*out))
x,z=BitVecs('x z',8); w=BitVec('w',32); S=Solver
t('mask',S(),ULE(x&7,7),ULE(x&7,6)); t('xorSelf',S(),x^x==0,x^x==1); t('mod',S(),ULT(URem(w,8),8),ULT(URem(w,8),7)); t('shift',S(),ULE(LShR(w,4),w),ULT(LShR(w,4),w))
s=S(); s.add(x!=0); t('lowBit',s,ULT(x&(x-1),x),And(ULT((x&(x-1))+1,x)))
s=S(); s.add(ULE(x,15),ULE(z,15)); t('orBound',s,ULE(x|z,15),ULE(x|z,14))
a,b=Ints('a b'); s=S(); s.add(a>=0,a<1000,b>=0,b<1000); t('parity',s,2*a!=2*b+1,2*a!=2*b+2)
s=S(); s.add(a>=0,a<=b,b<2**64); y=a+(b-a)/2; t('middle',s,And(a<=y,y<=b),a<y)
s=S(); s.add(a>=0,a<=b,b<=1000); t('square',s,a*a<=b*b,a*a<b*b)
s=S(); s.add(a>=0,b>=0,a<=100,b<=100); t('product',s,a*b<=10000,a*b<=9999)
