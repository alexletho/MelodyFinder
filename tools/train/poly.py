from h import *
def load(d):
    f=lambda k,w:np.fromfile(f'{d}/{k}',np.float32).reshape(-1,w)
    return f('times',1)[:,0],f('note',88),f('onset',88),f('contour',264)
def poly(d,on=.5,fr=.3,mn=6,tol=11):
    T,N,O,C=load(d);O=O.copy();n=len(T)
    dd=np.minimum(np.diff(N,axis=0,prepend=np.zeros((1,88))),N-np.vstack([np.zeros((2,88)),N[:-2]]));dd[dd<0]=0;dd[:2]=0
    O=np.maximum(O,dd*O.max()/dd.max());R=N.copy();ev=[]
    pk=np.zeros_like(O,bool);pk[1:-1]=(O[1:-1]>O[:-2])&(O[1:-1]>O[2:])&(O[1:-1]>=on)
    for s,k in list(zip(*np.where(pk)))[::-1]:
        i=s+1;g=0
        while i<n-1 and g<tol:
            g=g+1 if R[i,k]<fr else 0;i+=1
        i-=g
        if i-s<=mn: continue
        R[s:i,max(0,k-1):k+2]=0;ev.append((T[s],T[i],k+21,float(N[s:i,k].mean()),float(O[s,k])))
    return sorted(ev)
if __name__=='__main__':
    import t1
    for d,n in (('c/ode_violin_1','ode'),('c/ode_piano_1','ode')):
        ref=t1.mel(t1.songs[n][0],t1.songs[n][1])[0]
        for e in poly(d):
            if e[0]<5: print('*' if any(abs(e[0]-a)<.08 and p==e[2] for a,b,p in ref) else ' ',*(round(float(v),2) for v in e),nm(e[2]))
        print()
