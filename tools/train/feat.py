from h import *;import json,dp
from poly import poly
W=4096;HOP=512;NH=8
def spec(x):  # stereo 22050 -> power mid, side  [frames,bins]
    w=np.hanning(W);n=len(x)//HOP+1;p=np.pad(x,((W//2,W),(0,0)));ix=np.arange(n)[:,None]*HOP+np.arange(W)
    m=(p[:,0]+p[:,1])/2;s=(p[:,0]-p[:,1])/2
    return (np.abs(np.fft.rfft(m[ix]*w,axis=1))**2).astype(np.float32),(np.abs(np.fft.rfft(s[ix]*w,axis=1))**2).astype(np.float32)
def harm(P,a,b,pitch):
    f0=440*2**((pitch-69)/12);o=np.zeros(NH)
    seg=P[a:b].mean(0)
    for h in range(1,NH+1):
        c=f0*h*W/22050;lo=int(round(c*.985-.5));hi=max(int(round(c*1.015+.5)),lo+1)
        if hi>=len(seg):break
        o[h-1]=seg[lo:hi+1].max()
    return o
def events(d,wav):
    ev=dp.merge(poly(d),.7);x,_=sf.read(wav);x=resample_poly(x,1,2,axis=0).astype(np.float32);M,S=spec(x)
    H=[];C=[]
    for s,e,p,c,o in ev:
        a=int((s+.03)*22050/HOP);b=max(a+1,int(min(e,s+.5)*22050/HOP));a=min(a,len(M)-1)
        hm=harm(M,a,b,p);hs=harm(S,a,b,p);H.append(hm);C.append((hm.sum()+1e-9)/(hm.sum()+hs.sum()+2e-9))
    return ev,np.array(H),np.array(C)
def feats(ev,H,C,ref_idx=None):
    n=len(ev);S=np.array([e[0] for e in ev]);E=np.array([e[1] for e in ev]);P=np.array([e[2] for e in ev],float);c=np.array([e[3] for e in ev]);o=np.array([e[4] for e in ev])
    L=10*np.log10(H.sum(1)+1e-6);prof=np.sqrt(H/(H.sum(1,keepdims=True)+1e-9))
    top=[i for i in range(n) if not any((P>P[i])&(S<S[i]+.06)&(E>S[i]+.06))]
    idx=ref_idx if ref_idx is not None and len(ref_idx) else top
    cen=np.median(P[idx]);lc=np.median(L[idx]);pc=np.median(prof[idx],axis=0);pc/=np.linalg.norm(pc)+1e-9;cc=np.median(C[idx])
    F=[]
    for i in range(n):
        ov=(np.minimum(E,E[i])-np.maximum(S,S[i]))>.04;ov[i]=False
        dur=E[i]-S[i];up=ov&(P>P[i])&(c>.27);early=up&(S<S[i]+.1)
        cov=max([min(E[i],E[j])-max(S[i],S[j]) for j in np.where(early&(P-P[i]<=14))[0]]+[0])/dur
        g=max([c[j] for j in np.where(ov&np.isin(P[i]-P,(12,19,24,28,31)))[0]]+[0])
        same=ov&(abs(S-S[i])<.05)
        F.append([c[i],o[i],min(1,dur/.4)**.5,np.clip((P[i]-cen)/12,-2,2),abs(np.clip((P[i]-cen)/12,-2,2)),cov,min(4,up.sum())/4,g,max(0,g-c[i]),
                  np.clip((L[i]-lc)/10,-3,3),np.clip((L[i]-(L[ov].max() if ov.any() else L[i]-6))/10,-3,3),C[i],np.clip(C[i]-cc,-.12,.12),prof[i]@pc,min(5,same.sum())/5,
                  prof[i][0],prof[i][1],(P[i]-66)/12])
    return np.array(F)
def labels(ev,ref):
    y=np.zeros(len(ev));
    for s,e,p in ref:
        k=[(abs(v[0]-s),i) for i,v in enumerate(ev) if v[2]==p and abs(v[0]-s)<.08]
        if k:y[min(k)[1]]=1
    return y
def job(s):
    r=json.load(open(f'g/{s}/ref.json'))['ref'];ev,H,C=events(f'g/{s}/mix',f'g/{s}/mix.wav');return s,ev,H,C,labels(ev,r),r
if __name__=='__main__':
    from multiprocessing import Pool;import pickle
    with Pool(4) as p: D=p.map(job,range(*map(int,sys.argv[1:3])),chunksize=1)
    pickle.dump(D,open('feat2.pkl','wb'))
    print('recall ceiling',np.mean([d[4].sum()/len(d[5]) for d in D]),'events/ref',np.mean([len(d[1])/len(d[5]) for d in D]))
