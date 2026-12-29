from learn3 import *
if __name__=='__main__':
    ix=[N.index(n) for n in SETS['noabs']];Dtr=tr
    Y=np.concatenate([d[4] for d in Dtr])
    L=[]
    for X in(X1,X2):
        c=make_pipeline(StandardScaler(),LogisticRegression(C=.3)).fit(X[:,ix],Y);sc,lr=c[0],c[1];w=lr.coef_[0]/sc.scale_;b=lr.intercept_[0]-(w*sc.mean_).sum();L.append((w,b))
    class M:
        def __init__(s,w,b):s.w=w.round(3);s.b=round(b,3)
        def predict_proba(s,X): p=1/(1+np.exp(-(X[:,ix]@s.w+s.b)));return np.stack([1-p,p],1)
    m=[M(*l) for l in L];pickle.dump([(x.w,x.b) for x in m],open('w.pkl','wb'))
    print([N[i] for i in ix]);[print([float(v) for v in x.w],float(x.b)) for x in m]
    for K in(dict(leap=.05,trunc=3,bias=.6),dict(leap=.03,trunc=2,bias=.6),dict(leap=.08,trunc=3,bias=.6),dict(leap=.05,trunc=5,bias=.6)):print(K,'hard',run(te,*m,**K).mean(0).round(3),'normal',run([d for d in D if d[0]<260 and d[0]%5==0],*m,**K).mean(0).round(3),'ood',run(O,*m,**K).mean(0).round(3))
