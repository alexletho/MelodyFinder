from fo5 import *
def support(ev,n):
    """how strongly notes begin one, two, three... steps before and after; and the step"""
    P=np.zeros(n)
    for e in ev:
        i=int(round(e[0]/HOP));P[i]=max(P[i],e[4]+max(0,e[5]))
    Q=np.maximum.reduce([np.roll(P,j)*w for j,w in((-3,.4),(-2,.8),(-1,1),(0,1),(1,1),(2,.8),(3,.4))]);X=Q-Q.mean()
    F=np.fft.rfft(X,2*n);ac=np.fft.irfft(np.abs(F)**2)[:n];ac/=ac[0]
    C_=[i for i in range(9,75) if ac[i]==ac[max(0,i-4):i+5].max()]
    if not C_:return np.zeros(n),0,0
    b=max(ac[i] for i in C_);st=min(i for i in C_ if ac[i]>=.85*b);L=float(st)
    for m in(2,4,8,16):
        a=int(round(L*m));z=np.arange(a-m//2-1,a+m//2+2);L=z[np.argmax(ac[z])]/m
    s=np.zeros(n);w=0
    for k in(-6,-5,-4,-3,-2,-1,1,2,3,4,5,6):
        i=np.arange(n)+int(round(k*L));s+=np.where((i>=0)&(i<n),Q[np.clip(i,0,n-1)],Q.mean());w+=1
    return s/w,L*HOP,ac[st]
def pick3(ev,sup,th,wr,ws,leap=.003,gap=.09):
    e2=[(*e[:4],e[4]+ws*(sup[min(len(sup)-1,int(round(e[0]/HOP)))]),e[5]) for e in ev];return pick2(e2,th,wr,0.,leap,gap)
if __name__=='__main__':
    r=ref()
    for fold_ in(0,1):
        t,N,O,C=load('c2/ag_tuned');g,N,O=uniform(t,N,O)
        if fold_:N,O,W=fold(N,O,period2(N,O)[0])
        ev=cand(g,N,O);sup,st,q=support(ev,len(N));print('step',st,round(q,2),'support percentiles',np.percentile(sup,(5,50,95)).round(2));R=[]
        for wr in(.0,.4,.8):
            for ws in(0,.3,.6,1.):
                for th in np.arange(.35,1.5,.05):
                    m=pick3(ev,sup,th,wr,ws);v=f1(m,r,.1);R.append((FF(v),round(th,2),wr,ws,len(m),v,pf(m,r)))
        for ws in(0,.3,.6,1.):print('fold' if fold_ else 'plain',max(x for x in R if x[3]==ws))
