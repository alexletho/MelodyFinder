from lr3 import *
S=cached();F=[(X_(ev,A,n),lab(ev,r)) for s,r,ev,A,n,L in S];ix=[1,2,5,6,7]
def Q(f):f=f.copy();f[:,7]=np.clip(f[:,7],-.25,.25);return f[:,ix]
m=make_pipeline(StandardScaler(),LogisticRegression(C=.3)).fit(np.vstack([Q(F[i][0]) for i in range(1,25)]),np.concatenate([F[i][1] for i in range(1,25)]))
w=m[1].coef_[0]/m[0].scale_;b0=m[1].intercept_[0]-(w*m[0].mean_).sum();w=w.round(3);b0=round(float(b0),3);print([NM[i] for i in ix],w.tolist(),b0)
json.dump([w.tolist(),b0],open('../song/loopw.json','w'))
for b in(1.,1.25,1.5):
    R=[f1(dp_(s[2],np.clip(Q(f)@w+b0,-8,8),b),s[1],.1) for s,(f,_) in zip(S,F)];a=np.mean(R[1:],0);print(b,a.round(3),FF(a),'Aglow',R[0],pf(dp_(S[0][2],np.clip(Q(F[0][0])@w+b0,-8,8),b),S[0][1]),len(dp_(S[0][2],np.clip(Q(F[0][0])@w+b0,-8,8),b)))
r=dp_(S[0][2],np.clip(Q(F[0][0])@w+b0,-8,8),1.25);st=S[0][1][1][0]-S[0][1][0][0]
for k in(32,160):
    print('real ',' '.join(f'{nm(z[2]):>4}' for z in S[0][1][k:k+32]));print('found',' '.join('%4s'%('/'.join(nm(e[2]) for e in r if abs(e[0]-z[0])<st/2) or '.') for z in S[0][1][k:k+32]))
