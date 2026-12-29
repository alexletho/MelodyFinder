from fo6 import *
from tta import tta
def tun(C):
    b=C[:,1:-1].argmax(1)+1;i=np.arange(len(C));c=C[i,b];l=C[i,b-1];h=C[i,b+1];cv=l-2*c+h;s=np.where(cv<0,np.clip(.5*(l-h)/np.where(cv<0,cv,1),-.5,.5),0);a=2*np.pi*(b+s)/3;w=c*(c>.3)
    o=np.arctan2((w*np.sin(a)).sum(),(w*np.cos(a)).sum())/(2*np.pi)-1/3;return o+1 if o<-.5 else o
def careful(d,y):
    t,N,O,C=analyze(y);u=tun(C);k=2**(u/12) if abs(u)>.15 else 1
    z=np.interp(np.arange(int(len(y)*k))/k,np.arange(len(y)),y).astype(np.float32) if k!=1 else y
    t,N,O,C=tta(z,(-1,1));save(d,[(t/k).astype(np.float32),N,O,C]);return u
def prep_(s):
    d=f'c2/lp_{s}'
    if os.path.exists(d+'/contour'):return
    x=sum(sf.read(f'dm/h4/loop{s}/{k}.wav')[0] for k in('other','vocals'));sf.write(f'/tmp/lp_{s}.wav',x,44100,subtype='FLOAT')
    return s,round(float(careful(d,resample_poly(x.mean(1),1,2).astype(np.float32))),2)
if __name__=='__main__':
    import time
    for s in range(24):
        while not os.path.exists(f'dm/h4/loop{s}/done'):time.sleep(2)
    with Pool(4) as p:print(p.map(prep_,range(24),chunksize=1))
