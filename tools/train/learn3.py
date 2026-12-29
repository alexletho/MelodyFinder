from learn import *;import warnings;warnings.filterwarnings('ignore')
from multiprocessing import Pool
D=pickle.load(open('feat.pkl','rb'))+pickle.load(open('feat2.pkl','rb'));O=pickle.load(open('ood.pkl','rb'));tr=[d for d in D if d[0]%5];te=[d for d in D if d[0]%5==0 and d[0]>=260]
N='str ons len hgt ahgt cov nup g gd loud lrel cen cenrel prof same p1 p2 abs'.split()
SETS={'all':N,'noabs':[n for n in N if n not in('cen','abs','p1','p2')],'nocen':[n for n in N if n not in('cen','abs','p1','p2','cenrel')],'simple':'str ons len hgt ahgt cov nup g gd lrel loud'.split()}
X1=np.vstack([feats(*d[1:4]) for d in tr]);Y=np.concatenate([d[4] for d in tr]);X2=np.vstack([feats(*d[1:4],np.where(d[4]>0)[0]) for d in tr])
from sklearn.preprocessing import FunctionTransformer
class Sel:
    def __init__(s,m,ix): s.m=m;s.ix=ix
    def predict_proba(s,X): return s.m.predict_proba(X[:,s.ix])
def fit(a):
    X,S_,kind=a;ix=[N.index(n) for n in SETS[S_]]
    c=LogisticRegression(C=.3) if kind=='lr' else MLPClassifier(kind,alpha=1.,max_iter=50,early_stopping=True,random_state=1)
    return Sel(make_pipeline(StandardScaler(),c).fit(X[:,ix],Y),ix)
def ev_(a):
    n,m1,m2,k=a;t=run(te,m1,m2,**k).mean(0);o=run(O,m1,m2,**k).mean(0);G=lambda v:2*v[0]*v[1]/v.sum();return f'{n} {k} test {t.round(3)} {G(t):.3f} ood {o.round(3)} {G(o):.3f}'
if __name__=='__main__':
    with Pool(4) as p:
        cf=[(s,k) for s in SETS for k in('lr',(16,))]
        ms=p.map(fit,[(X,*c) for c in cf for X in(X1,X2)])
        jobs=[(c,ms[2*i],ms[2*i+1],dict(leap=.05,trunc=3,bias=b)) for i,c in enumerate(cf) for b in(.3,.8)]
        for r in p.imap(ev_,jobs): print(r,flush=True)
    from ev import refof
    print('today',np.mean([f1(track(f'g/{s}/mix','high')[0],refof(s)['ref']) for s in range(260,520,5)],0).round(3),'ood [.913 .818]')
