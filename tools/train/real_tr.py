from rt import *
from scipy.optimize import minimize
def place(E,R):
    pc=E[:,2]%12;ref=np.array(R['ref']);b=(-1,)
    for d in np.arange(-.4,.401,.02):
        s=np.mean([max([0,*E[(pc==p%12)&(abs(E[:,0]-a-d)<.05)][:,4]]) for a,_,p in ref])-.05*abs(d)
        if s>b[0]:b=(s,d)
    d=b[1];o=(-1,)
    for oc in(-24,-12,0,12,24):
        s=sum(max([0,*E[(E[:,2]==p+oc)&(abs(E[:,0]-a-d)<.08)][:,3]]) for a,_,p in ref)/len(ref);cov=np.mean([((E[:,2]==p+oc)&(abs(E[:,0]-a-d)<.08)).any() for a,_,p in ref])
        if s*(1 if oc==0 else .9)>o[0]:o=(s*(1 if oc==0 else .9),oc,cov)
    return d,o[1],o[2]
def bestF(n,R,d):
    v=max((score(n,R,(0,d,o)) for o in(-24,-12,0,12,24)),key=FF);return FF(v),*v
def lab(E,R,P):
    y=np.zeros(len(E));d,o,_=P
    for a,b,p in R['ref']:
        q=np.flatnonzero((E[:,2]==p+o)&(abs(E[:,0]-a-d)<.09))
        if len(q):y[q[np.argmax(E[q,3])]]=1
    return y
def inn(E,R,P):return (E[:,0]>=R['first']+P[0]-.1)&(E[:,0]<R['last']+P[0]-.05)
def fit(XY,w0,lam):
    X=np.concatenate([x for x,y in XY]);y=np.concatenate([y for x,y in XY]);sw=np.concatenate([np.full(len(y),1/len(XY)/len(y)) for x,y in XY])
    m,s=X.mean(0),X.std(0)+1e-9;Z=(X-m)/s;v0=np.r_[w0[:-1]*s,w0[-1]+w0[:-1]@m]
    def f(v):
        z=Z@v[:-1]+v[-1];p=1/(1+np.exp(-z));g=sw*(p-y);r=v-v0;r[-1]=0
        return (sw*(np.logaddexp(0,z)-y*z)).sum()+lam*r@r,np.r_[Z.T@g,g.sum()]+2*lam*r
    v=minimize(f,v0,jac=True,method='L-BFGS-B').x;return np.r_[v[:-1]/s,v[-1]-(v[:-1]/s)@m]
def data(T=TR,p='r_'):
    D=real(T,p);S=[]
    for k,E in D.items():
        R=T[k];P=place(E,R);S.append(dict(k=k,E=E,R=R,P=P,y=lab(E,R,P),m=inn(E,R,P),name=R['name']))
    return S
def rows(s,F=feats):
    i=np.flatnonzero(s['y']);E=s['E'];m=s['m'];return (F(E,np.flatnonzero(E[:,12]))[m],s['y'][m]),(F(E,i)[m],s['y'][m])
def ev(S,w1,w2,**k):return np.array([bestF(notes(s['E'],line(s['E'],w1,w2,**k)),s['R'],s['P'][0]) for s in S])
def cv(S,lam,F=feats,o1=W1,o2=W2,folds=6,**k):
    U=[s for s in S if s['P'][2]>=.4];Q=[rows(s,F) for s in S];out=np.zeros((len(S),3))
    for f in range(folds):
        t=[i for i,s in enumerate(S) if s['P'][2]>=.4 and i%folds!=f];h=[i for i in range(len(S)) if i%folds==f]
        w1=fit([Q[i][0] for i in t],o1,lam);w2=fit([Q[i][1] for i in t],o2,lam);out[h]=ev([S[i] for i in h],w1,w2,F=F,**k)
    return out
if __name__=='__main__':
    S=data();print([(s['name'],s['P']) for s in S if s['P'][2]<.4]);ok=np.array([s['P'][2]>=.4 for s in S]);sh=lambda x:(x.mean(0).round(3),x[ok].mean(0).round(3))
    for b in(.6,1.5,2.5,3.5):print('old',b,*sh(ev(S,W1,W2,bias=b)))
    for lam in(1e-1,1e-2,1e-3,1e-4):
        for b in(0,.7,1.4,2.1):print('new',lam,b,*sh(cv(S,lam,bias=b)))
