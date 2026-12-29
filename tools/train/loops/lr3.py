from ec2 import *
from sklearn.linear_model import LogisticRegression
from sklearn.preprocessing import StandardScaler
from sklearn.pipeline import make_pipeline
NM='v rise relp relt sup supr echo near above len'.split()
def X_(ev,A,n):
    p,D=echoes2(ev,A);sup=support([e for e,x in zip(ev,p) if x<.4],n)[0];S=np.array([e[0] for e in ev]);P=np.array([e[2] for e in ev]);V=np.array([e[4] for e in ev]);top={q:np.percentile(A[P==q],90) for q in set(P)};F=[]
    ms=np.percentile(sup[[int(round(s/HOP)) for s in S]],90)+1e-6;q90=np.percentile(A,90)+1e-9
    for i,e in enumerate(ev):
        now=(abs(S-S[i])<.05);now[i]=False;loc=abs(S-S[i])<1.;si=sup[int(round(S[i]/HOP))]
        F.append([V[i],e[5],np.log2(max(.03,A[i]/(top[e[2]]+1e-9))),np.log2(max(.03,A[i]/q90)),si,si/ms,p[i],V[i]-max(V[now],default=.2),float(any(now&(P>P[i])&(V>V[i]*.8))),min(1,e[1]-e[0])])
    return np.array(F)
def lab(ev,r):return np.array([any(p==e[2] and abs(a-e[0])<.09 for a,b,p in r) for e in ev])
def dp_(ev,z,bias=0.,leap=.03,gap=.085):
    n=len(ev);best=np.zeros(n);bk=[-1]*n
    for i,e in enumerate(ev):
        b=0;k=-1
        for j in range(i-1,max(-1,i-50),-1):
            if e[0]-ev[j][0]<gap:continue
            q=best[j]-leap*max(0,abs(e[2]-ev[j][2])-2)
            if q>b:b=q;k=j
        best[i]=z[i]+bias+b;bk[i]=k
    i=int(np.argmax(best));r=[]
    while i>=0:r.append(list(ev[i]));i=bk[i]
    return r[::-1]
if __name__=='__main__':
    S=cached();F=[(X_(ev,A,n),lab(ev,r)) for s,r,ev,A,n,L in S];sets={'all':list(range(10)),'noecho':[0,1,2,3,4,5,7,8,9],'simple':[0,1,2,3,5,6,7]}
    for nme,ix in sets.items():
        T_=[];res={}
        for h in(0,1):
            tr=[i for i in range(1,25) if (i//3)%2!=h];te=[i for i in range(1,25) if (i//3)%2==h]
            m=make_pipeline(StandardScaler(),LogisticRegression(C=.3)).fit(np.vstack([F[i][0][:,ix] for i in tr]),np.concatenate([F[i][1] for i in tr]))
            for b in(-1.,-.5,0,.5,1.):
                for i in te+[0]:
                    q=np.clip(m.decision_function(F[i][0][:,ix]),-8,8);res.setdefault(b,{}).setdefault(i,[]).append(f1(dp_(S[i][2],q,b),S[i][1],.1))
        for b,R in res.items():a=np.array([np.mean(R[i],0) for i in range(1,25)]).mean(0);print(nme,b,'loops held out',a.round(3),FF(a),'| Aglow',np.mean(R[0],0).round(3),FF(np.mean(R[0],0)))
        w=m[1].coef_[0];print({NM[i]:round(x,2) for i,x in zip(ix,w)})
        if nme=='all':print([FF(np.mean(res[0][i],0)) for i in range(1,25)])
