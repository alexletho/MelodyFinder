from poly import *
import t1,itertools
def ghosts(ev):
    out=[]
    for e in ev:
        g=False
        for f in ev:
            if f[2]<e[2] and e[2]-f[2] in(12,19,24,28,31) and f[0]<e[0]+.06 and f[1]>e[0]+.05 and e[3]<.45+0*f[3] and f[3]>e[3]*1.25: g=True;break
        if not g: out.append(e)
    return out
COV=.15;MO=.62
def merge(ev,o=.62):
    out=[];last={}
    for e in ev:
        l=last.get(e[2])
        if l is not None and e[0]-l[1]<.04 and e[4]<o: l[1]=max(l[1],e[1]);continue
        l=list(e);out.append(l);last[e[2]]=l
    return out
def covered(ev):
    r=[]
    for e in ev:
        r.append(max([min(e[1],f[1])-max(e[0],f[0]) for f in ev if 0<f[2]-e[2]<=14 and f[3]>.27 and f[0]<e[0]+.1]+[0])/(e[1]-e[0]))
    return r
def chain(ev,C,sl,base,leap,trunc,dn):
    n=len(ev)
    if not n: return []
    cv=covered(ev)
    best=[0]*n;bk=[-1]*n
    for i,(s,e,p,c,o) in enumerate(ev):
        a=min(1,(e-s)/.4)**.5*(c+sl*max(-12,min(12,p-C))) - base - COV*cv[i] - (dn*max(0,C-9-p))
        b=0;k=-1
        for j in range(i-1,max(-1,i-60),-1):
            S,E,P,_,_=ev[j]
            if s-S<.06: continue
            v=best[j]-leap*max(0,abs(p-P)-2)*(1 if s-E<1 else .3)-trunc*max(0,min(E,e)-s)/.25*(1 if E-s>.08 else 0)
            if v>b: b=v;k=j
        best[i]=a+b;bk[i]=k
    i=int(np.argmax(best));r=[]
    while i>=0:r.append(list(ev[i]));i=bk[i]
    r=r[::-1]
    for a,b in zip(r,r[1:]): a[1]=min(a[1],b[0])
    return r
def melody(ev,sl=.025,base=.15,leap=.01,trunc=.25,dn=.03):
    ev=ghosts(merge(ev,MO))
    if not ev:return ev
    # center: loud notes on top of the texture
    top=[e for e in ev if not any(f[2]>e[2] and f[0]<e[0]+.06 and f[1]>e[0]+.06 for f in ev)]
    C=np.median([e[2] for e in top])
    r=chain(ev,C,sl,base,leap,trunc,dn)
    C=np.median([e[2] for e in r]) if r else C
    return chain(ev,C,sl,base,leap,trunc,dn)
if __name__=='__main__':
    P={}
    for n in t1.songs:
        for i in('piano','flute','violin','saw','gtr'):
            P[n,i]=(poly(f'c/{n}_{i}_1'),t1.mel(t1.songs[n][0],t1.songs[n][1])[0])
    import sys
    res=[]
    for COV,MO,sl,base,tr in itertools.product((0,.15,.3,.5),(.55,.62,.7),(.025,.04),(.1,.2),(.25,)):
        a=np.array([f1(melody(e,sl,base,.01,tr,.03),r) for e,r in P.values()]);m=a.mean(0);res.append((round(2*m[0]*m[1]/m.sum(),3),m.round(2).tolist(),(COV,MO,sl,base)))
    res.sort(reverse=True)
    for r in res[:8]:print(r)
    COV,MO,sl,base=res[0][2]
    for k,(e,r) in P.items(): print(k,f1(melody(e,sl,base,.01,.25,.03),r),end=' ')
