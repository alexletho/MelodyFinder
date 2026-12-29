from fo4 import *
def fold(N,O,L,a0=.6,a1=.8):
    X=np.maximum(N-.1,0)+np.maximum(O-.15,0);n=len(X);box=np.ones(int(2/HOP));sm=lambda v:np.convolve(v,box,'same')
    e=sm((X**2).sum(1))+1e-9;R=int(n*HOP/L)+1;A=N.copy();B_=O.copy();W=np.ones(n);sim=[]
    for k in range(-R,R+1):
        d=int(round(k*L/HOP))
        if k==0 or abs(d)>=n:continue
        i=np.arange(n)+d;ok=(i>=0)&(i<n);i=np.clip(i,0,n-1);c=sm((X*X[i]).sum(1)*ok)/np.sqrt(sm((X**2).sum(1)*ok).clip(1e-9)*sm((X[i]**2).sum(1)*ok).clip(1e-9))
        a=np.clip((c-a0)/(a1-a0),0,1)*ok
        A+=N[i]*a[:,None];B_+=np.maximum.reduce([O[np.clip(i+j,0,n-1)] for j in(-2,-1,0,1,2)])*a[:,None];W+=a
    return A/W[:,None],B_/W[:,None],W
def cand(g,N,O,th=.25,lo=21,hi=108):
    out=[]
    for e in onsets(g,N,O,th,.8):
        if not lo<=e[2]<=hi:continue
        s=int(round(e[0]/HOP));k=e[2]-21;ri=N[s+1:s+12,k].max()-N[max(0,s-7):max(1,s-1),k].mean() if s+1<len(N) else 0
        out.append((*e,float(ri)))
    return out
def pick2(ev,th=.42,wr=.8,wh=0.,leap=.003,gap=.09):
    n=len(ev);best=np.zeros(n);bk=[-1]*n;med=np.median([e[2] for e in ev]) if ev else 0
    for i,(s,e,p,nt,v,ri) in enumerate(ev):
        z=v+wr*max(0,ri)-th+wh*np.clip((p-med)/12,-1,1);b=0;k=-1
        for j in range(i-1,max(-1,i-60),-1):
            if s-ev[j][0]<gap:continue
            q=best[j]-leap*max(0,abs(p-ev[j][2])-2)
            if q>b:b=q;k=j
        best[i]=z+b;bk[i]=k
    if not n:return []
    i=int(np.argmax(best));r=[]
    while i>=0:r.append(list(ev[i]));i=bk[i]
    r=r[::-1]
    for a,b in zip(r,r[1:]):a[1]=min(a[1],b[0])
    return r
FF=lambda v:round(2*v[0]*v[1]/max(1e-9,v[0]+v[1]),3)
if __name__=='__main__':
    r=ref()
    for fold_ in(0,1):
        t,N,O,C=load('c2/ag_tuned');g,N,O=uniform(t,N,O)
        if fold_:N,O,W=fold(N,O,period2(N,O)[0]);print('repeats',W.mean())
        ev=cand(g,N,O)
        for th in(.35,.42,.5,.6,.7):
            for wr in(.4,.8,1.5):
                m=pick2(ev,th,wr);v=f1(m,r,.1);print('fold' if fold_ else 'plain',th,wr,len(m),v,FF(v),pf(m,r))
