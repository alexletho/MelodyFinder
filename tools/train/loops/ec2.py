from ec import *
from feat import spec,harm
def amps(ev,wav,u,L,starts=None):
    x,_=sf.read(wav);M,S_=spec(resample_poly(x,1,2,axis=0).astype(np.float32));a=[]
    for e in ev:
        i=int(e[0]*22050/512);f=lambda p,q:np.sqrt(harm(M,max(0,p),max(1,q),e[2]+u)[:3].sum());a.append(f(i+1,i+5)-f(i-4,i-1))
    a=np.maximum(0,np.array(a));by=collections.defaultdict(list)
    for i,e in enumerate(ev):by[e[2]].append(i)
    o=a.copy()      # same place in the other repeats
    for i,e in enumerate(ev):
        z=[a[j] for j in by[e[2]] if abs((ev[j][0]-e[0]+L/2)%L-L/2)<.05];o[i]=np.mean(z)
    return o
def echoes2(ev,A,mn=.12,mx=1.4,rel=.6,need=.3):
    by=collections.defaultdict(list)
    for i,e in enumerate(ev):by[e[2]].append(i)
    top={p:max(A[i] for i in q) for p,q in by.items()};n=int(mx/HOP)+6;weak=np.zeros(n);same=np.zeros(n);tot=0
    for i,e in enumerate(ev):
        if A[i]<.5*top[e[2]]:continue
        tot+=1;w_=set();s_=set()
        for j in by[e[2]]:
            d=ev[j][0]-e[0]
            if mn<=d<=mx:k=int(round(d/HOP));(w_ if A[j]<rel*A[i] else s_).update(range(k-2,k+3))
        for k in w_:
            if 0<=k<n:weak[k]+=1
        for k in s_:
            if 0<=k<n:same[k]+=1
    sc=(weak-same)/max(1,tot);D=[k for k in range(int(mn/HOP),n-3) if sc[k]>=need and sc[k]==sc[max(0,k-4):k+5].max()];pen=np.zeros(len(ev))
    for k in D:
        for i,e in enumerate(ev):
            for j in by[e[2]]:
                if abs(e[0]-ev[j][0]-k*HOP)<=.035 and A[i]<rel*A[j]:pen[i]=max(pen[i],1-A[i]/A[j])
    return pen,sorted({round(k*HOP,2):round(sc[k],2) for k in D}.items())
def setup(s):
    if s=='ag':
        r=ref();d='c2/ag_tuned';w='/tmp/lp_ag.wav'
        if not os.path.exists(w):sf.write(w,sum(sf.read(f'dm/h4/aglow/{k}.wav')[0] for k in('other','vocals')),44100,subtype='FLOAT')
    else:r=json.load(open(f'wav/loop{s}.json'))['ref'];d=f'c2/lp_{s}';w=f'/tmp/lp_{s}.wav'
    t,N,O,C=load(d);g,N,O=uniform(t,N,O);L,q,_=period2(N,O);N2,O2,W=fold(N,O,L);ev=cand(g,N2,O2,lo=45)
    u=.37 if s=='ag' else tun(analyze(resample_poly(sf.read(w)[0].mean(1),1,2).astype(np.float32))[3])
    A=amps(ev,w,u,L);return s,r,ev,A,len(N),L
def cached():
    if not os.path.exists('c2/f/set.pkl'):
        with Pool(4) as p:pickle.dump(p.map(setup,['ag',*range(24)],chunksize=1),open('c2/f/set.pkl','wb'))
    return pickle.load(open('c2/f/set.pkl','rb'))
def run2(ev,A,n,th,ws,we,off,**k):
    p,D=echoes2(ev,A,**k);kept=[(*e[:4],e[4]-we*x-(off if x else 0),e[5]) for e,x in zip(ev,p)];sup=support([e for e,x in zip(ev,p) if x<.4],n)[0];return pick3(kept,sup,th,.8,ws),D
P_=[(.95,.6,0,0),(.8,.6,1,0),(.95,.6,1,0),(.95,.6,2,0),(.8,.6,2,0),(.7,.3,2,0),(.8,.3,1,.3)]
def j(a):s,r,ev,A,n,L=a;o=[];return s,run2(ev,A,n,*P_[0])[1],[f1(run2(ev,A,n,*q)[0],r,.1) for q in P_]
if __name__=='__main__':
    S=cached()
    with Pool(4) as p:X=p.map(j,S,chunksize=1)
    for s,D,o in X:print(s,D,[FF(v) for v in o])
    A=np.array([x[2] for x in X[1:]]).mean(0)
    for q,a in zip(P_,A):print(q,a.round(3),FF(a))
