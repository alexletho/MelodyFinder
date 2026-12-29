from lin import *
import rn
def bandset():
    f='c2/f/band.pkl'
    if os.path.exists(f):return pickle.load(open(f,'rb'))
    K=[f'b{s}' for s in range(260,520,5)]
    for k in K:
        if not os.path.exists(f'dm/h4/r_{k}'):os.symlink(k[1:],f'dm/h4/r_{k}')
    with Pool(4) as p:p.map(rn.carefulmap,K,chunksize=1)
    T={}
    for k in K:r=json.load(open(f'g/{k[1:]}/ref.json'))['ref'];T[k]=dict(name=k,ref=r,first=r[0][0],last=r[-1][1])
    D=real(T);S=[]
    for k,E in D.items():P=(0.,0,1.);S.append(dict(k=k,E=E,R=T[k],P=P,y=lab(E,T[k],P),m=inn(E,T[k],P),name=k))
    with Pool(4) as p:
        for s,x,g in zip(S,p.map(extra,[s['E'] for s in S]),p.map(gain,S)):s['X']=x;s['G']=g
    pickle.dump(S,open(f,'wb'));return S
def b0(n,s):v=score(n,s['R'],(0,0,0));return FF(v),*v
top=lambda s:np.flatnonzero(s['E'][:,12])
FX=lambda s,l:sq(F2(s,l,1,0))
def train(R,B,wb,lam=1e-3,cols=None):
    w=[]
    for sel in(top,lambda s:np.flatnonzero(s['y'])):
        XY=[(FX(s,sel(s))[s['m']],s['y'][s['m']]) for s in R]+[(FX(s,sel(s))[s['m']],s['y'][s['m']]) for s in B for _ in range(wb)]
        if cols is not None:XY=[(x*cols,y) for x,y in XY]
        w.append(fit(XY,np.zeros(XY[0][0].shape[1]+1),lam))
    return w
def pred(s,w,bi,rounds=2):
    E=s['E'];l=chain(E,FX(s,top(s))@w[0][:-1]+w[0][-1],bi)
    for _ in range(rounds):
        if len(l):l=chain(E,FX(s,l)@w[1][:-1]+w[1][-1],bi)
    return notes(E,l)
def jb(a):
    R,B,wb,lam,cols=a;o={b:([],[]) for b in(1.,1.5,2.)}
    for f in range(5):
        w=train([s for i,s in enumerate(R) if i%5!=f],[s for i,s in enumerate(B) if i%5!=f],wb,lam,cols)
        for bi in o:
            o[bi][0].extend(bestF(pred(s,w,bi),s['R'],s['P'][0]) for i,s in enumerate(R) if i%5==f);o[bi][1].extend(b0(pred(s,w,bi),s) for i,s in enumerate(B) if i%5==f)
    return wb,{b:(np.mean(x,0).round(3).tolist(),np.mean(y,0).round(3).tolist()) for b,(x,y) in o.items()}
if __name__=='__main__':
    R=[s for s in both() if s['P'][2]>=.4];B=bandset();import threadpoolctl
    for b in(.6,1.5):print('old',b,np.mean([b0(notes(s['E'],line(s['E'],bias=b)),s) for s in B],0).round(3))
    with threadpoolctl.threadpool_limits(1),Pool(4) as p:
        for x in p.imap(jb,[(R,B,w,1e-3,None) for w in(0,1,2)]):print(*x)
