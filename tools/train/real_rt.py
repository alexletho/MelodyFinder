from rl import *
import numpy as np
from numba import njit
W1=np.array([3.601,2.183,3.078,.384,-2.311,-1.061,-1.46,.165,-8.377,1.268,2.329,23.37,2.953,.788,-6.448]);W2=np.array([.899,3.149,2.952,.251,-3.182,-1.401,-1.881,-.247,-7.814,1.818,1.783,27.989,10.7,.982,-12.032])
def dump(a):
    k,d,w,u=a;f=f'c2/f/du_{k}.npy'
    if os.path.exists(f):return np.load(f)
    x,_=sf.read(w);x=resample_poly(x,1,2,axis=0).astype(np.float32);t=f'c2/f/dd_{k}';x.tofile(t)
    r=subprocess.run(['docker','exec','-e','DUMP=1','-e',f'TUNING={u}','swl','/w/sd/.build/release/melodycheck','band','/w/eval/'+d,'/w/eval/'+t],capture_output=True,text=True);os.remove(t)
    E=np.array([list(map(float,l.split())) for l in r.stdout.strip().split('\n')]);np.save(f,E);return E
# columns: 0 start 1 end 2 pitch 3 strength 4 onset 5 loud 6 middle 7 covered 8 above 9 parent 10 louder 11 together 12 top 13.. colour
def feats(E,idx):
    h=np.median(E[idx,2]);L=np.median(E[idx,5]);M=np.median(E[idx,6]);c=np.median(E[idx,13:],0);c=c/(np.sqrt((c**2).sum())+1e-9)
    up=np.clip((E[:,2]-h)/12,-2,2)
    return np.stack([E[:,3],E[:,4],np.sqrt(np.minimum(1,(E[:,1]-E[:,0])/.4)),up,abs(up),E[:,7],E[:,8],E[:,9],np.maximum(0,E[:,9]-E[:,3]),np.clip((E[:,5]-L)/10,-3,3),E[:,10],np.clip(E[:,6]-M,-.12,.12),E[:,13:]@c,E[:,11]],1)
@njit(cache=True)
def chain_(s,e,p,z,bias,leap):
    n=len(s);best=np.zeros(n);bk=np.full(n,-1)
    for i in range(n):
        b=0.
        for j in range(i-1,max(-1,i-61),-1):
            if s[i]-s[j]<.06:continue
            v=best[j]-leap*max(0,abs(p[i]-p[j])-2)*(1. if s[i]-e[j]<1 else .3)
            if e[j]-s[i]>.08:v-=3*(min(e[j],e[i])-s[i])
            if v>b:b=v;bk[i]=j
        best[i]=z[i]+bias+b
    i=int(np.argmax(best));r=[]
    if best[i]<=0:return np.zeros(0,np.int64)
    while i>=0:r.append(i);i=bk[i]
    return np.array(r[::-1])
def chain(E,z,bias=.6,leap=.05):return chain_(E[:,0],E[:,1],E[:,2],np.clip(z,-9.2,9.2),bias,leap)
def line(E,w1=W1,w2=W2,bias=.6,leap=.05,n=2,F=feats):
    l=chain(E,F(E,np.flatnonzero(E[:,12]))@w1[:-1]+w1[-1],bias,leap)
    for _ in range(n):
        if len(l):l=chain(E,F(E,l)@w2[:-1]+w2[-1],bias,leap)
    return l
def notes(E,l):
    r=[list(E[i,:3]) for i in l]
    for a,b in zip(r,r[1:]):a[1]=min(a[1],b[0])
    return [tuple(x) for x in r if x[1]-x[0]>=.05]
def locate(E,R):
    """shift and octave at which the reference has the clearest notes in the sound"""
    ref=np.array(R['ref']);best=(-1,)
    for o in(-24,-12,0,12,24):
        for d in np.arange(-.2,.201,.02):
            s=0
            for a,b,p in ref:
                q=E[(E[:,2]==p+o)&(abs(E[:,0]-a-d)<.06)];s+=q[:,3].max() if len(q) else 0
            s=s/len(ref)-.02*(o!=0)
            if s>best[0]:best=(s,round(d,2),o)
    return best
def score(N,R,loc,tol=.1):
    s,d,o=loc;r=[(a+d,b+d,p+o) for a,b,p in R['ref']];m=[e for e in N if R['first']+d-.1<=e[0]<R['last']+d-.05];return f1(m,r,tol)
def real(T=TR,dirp='r_'):
    K=[k for k in T if os.path.exists(f'c2/{dirp}{k}/tun')]
    A=[(k,f'c2/{dirp}{k}',f'/tmp/lp_{dirp}{k}.wav',float(open(f'c2/{dirp}{k}/tun').read())) for k in K]
    with ThreadPoolExecutor(4) as p:D=list(p.map(dump,A))
    return {k:E for k,E in zip(K,D)}
if __name__=='__main__':
    D=real();fs=[]
    for k,E in D.items():
        R=TR[k];l=locate(E,R);n=notes(E,line(E));v=score(n,R,l);best=max((FF(score(n,R,(0,d,o))),d,o) for o in(-24,-12,0,12,24) for d in np.arange(-.2,.21,.04));fs.append((FF(v),best[0],l[0]));print(f"{R['name']:40} F {FF(v):.2f} {v} at {l[0]:.2f} {l[1:]}  best place {best[0]:.2f} {best[1]:.2f} {best[2]}",len(E))
    print(np.mean(fs,0))
