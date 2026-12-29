import pickle,sys;from feat import *;from sklearn.neural_network import MLPClassifier;from sklearn.linear_model import LogisticRegression;from sklearn.pipeline import make_pipeline;from sklearn.preprocessing import StandardScaler
def chain(ev,z,leap=.12,trunc=6.,bias=0.):
    n=len(ev);best=np.zeros(n);bk=[-1]*n
    for i,(s,e,p,c,o) in enumerate(ev):
        b=0;k=-1
        for j in range(i-1,max(-1,i-60),-1):
            S,E,P=ev[j][:3]
            if s-S<.06: continue
            v=best[j]-leap*max(0,abs(p-P)-2)*(1 if s-E<1 else .3)
            if E-s>.08: v-=trunc*(min(E,e)-s)
            if v>b:b=v;k=j
        best[i]=z[i]+bias+b;bk[i]=k
    i=int(np.argmax(best));r=[]
    if best[i]<=0:return r
    while i>=0:r.append(i);i=bk[i]
    return r[::-1]
def run(D,m1,m2,**k):
    R=[]
    for s,ev,H,C,y,ref in D:
        lo=lambda m,X:(lambda p:np.log(p+1e-4)-np.log(1-p+1e-4))(m.predict_proba(X)[:,1])
        r=chain(ev,lo(m1,feats(ev,H,C)),**k)
        if m2:
            for _ in range(2): r=chain(ev,lo(m2,feats(ev,H,C,r)),**k)
        R.append(f1([ev[i] for i in r],ref))
    return np.array(R)
if __name__=='__main__':
    D=pickle.load(open('feat.pkl','rb'));tr=[d for d in D if d[0]%3];te=[d for d in D if d[0]%3==0]
    for nm_,mk in(('logit',lambda:make_pipeline(StandardScaler(),LogisticRegression(C=.3))),('mlp',lambda:make_pipeline(StandardScaler(),MLPClassifier((16,),alpha=.3,max_iter=400,random_state=0)))):
        X1=np.vstack([feats(d[1],d[2],d[3]) for d in tr]);Y=np.concatenate([d[4] for d in tr]);m1=mk().fit(X1,Y)
        X2=np.vstack([feats(d[1],d[2],d[3],np.where(d[4]>0)[0]) for d in tr]);m2=mk().fit(X2,Y)
        for k in(dict(),dict(leap=.05),dict(leap=.2),dict(trunc=3),dict(bias=.7),dict(bias=-.5)): print(nm_,k,'pass1',run(te,m1,None,**k).mean(0).round(3),'refined',run(te,m1,m2,**k).mean(0).round(3),flush=True)
        if nm_=='logit': print(dict(zip('str ons len hgt ahgt cov nup g gd loud lrel cen cenrel prof same p1 p2 abs'.split(),m2[1].coef_[0].round(2))))
