from fo2 import *
HOP=.01
def uniform(t,N,O):
    g=np.arange(0,t[-1],HOP);i=np.clip(np.searchsorted(t,g),1,len(t)-1);w=((g-t[i-1])/(t[i]-t[i-1])).clip(0,1)[:,None]
    return g,(N[i-1]*(1-w)+N[i]*w).astype(np.float32),np.maximum(O[i-1],O[i])
def period2(N,O,lo=1.,hi=20.):
    X=np.maximum(N-.1,0)+np.maximum(O-.15,0);X=X-X.mean(0);n=len(X);F=np.fft.rfft(X,2*n,axis=0);p=np.fft.irfft(np.abs(F)**2,axis=0)[:n].sum(1)
    e=(X**2).sum(1);c=np.concatenate([[0],np.cumsum(e)]);k=np.arange(n);ac=p/np.sqrt((c[n-k]*(c[n]-c[k])).clip(1e-9))
    h=min(int(hi/HOP),n//2);w=10;P=[i for i in range(int(lo/HOP),h) if ac[i]==ac[max(0,i-w):i+w+1].max()]
    b=max(P,key=lambda i:ac[i]);c_=min(i for i in P if ac[i]>=.92*ac[b]);L=float(c_)
    for m in(2,3,4,6,8,12,16,24):
        q=L*m
        if q+w>=n*.8:break
        a=int(round(q));z=np.arange(a-m//2-2,a+m//2+3);j=z[np.argmax(ac[z])];L=j/m
    return L*HOP,float(ac[c_]),[(round(i*HOP,2),round(float(ac[i]),2)) for i in sorted(P,key=lambda i:-ac[i])[:5]]
if __name__=='__main__':
    def one(d):t,N,O,C=load(d);g,n,o=uniform(t,N,O);return d,period2(n,o)
    with Pool(4) as p:
        for d,r in p.imap(one,['c2/ag_tuned','c2/ttaa_rimp','c2/ttaa_260']+[f'c2/ttaa_{s}' for s in range(270,520,30)]):print(d,round(r[0],4),round(r[1],2),r[2])
