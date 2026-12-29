from gb import *
T2=json.load(open('../real/truth2.json'));T2={k:v for k,v in T2.items()}
def both(x=True):
    f='c2/f/all.pkl'
    if os.path.exists(f):return pickle.load(open(f,'rb'))
    S=data()+data(T2)
    with Pool(4) as p:X=p.map(extra,[s['E'] for s in S],chunksize=1)
    for s,x in zip(S,X):s['X']=x
    pickle.dump(S,open(f,'wb'));return S
if __name__=='__main__':
    S=both();ok=np.array([s['P'][2]>=.4 for s in S]);print(len(S),'usable',ok.sum(),'coverage',np.mean([s['P'][2] for s in S]).round(2));sh=lambda x:x[ok].mean(0).round(3)
    for b in(.6,1.5,2.5):print('old',b,sh(ev(S,W1,W2,bias=b)))
    for lam in(1e-2,1e-3,1e-4):
        for b in(.7,1.4,2.1):print('new',lam,b,sh(cv(S,lam,bias=b,folds=5)))
    r=run(S,folds=5,bias=(.5,1,1.5,2))
    for b,x in r.items():print('trees',b,sh(x))
