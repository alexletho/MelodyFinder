from fo import *
def onsets(t,N,O,th=.3,nb=.8,oct_=True,rise=.0):
    n=len(t);ev=[];pk=np.zeros_like(O,bool);pk[2:-2]=(O[2:-2]>=O[1:-3])&(O[2:-2]>O[3:-1])&(O[2:-2]>=O[:-4])&(O[2:-2]>O[4:])&(O[2:-2]>=th)
    for s,k in zip(*np.where(pk)):
        v=O[s,k];a=slice(max(0,s-4),s+5)
        if any(0<=q<88 and O[a,q].max()*nb>v for q in(k-1,k+1)):continue
        pre=N[max(0,s-6):max(1,s-1),k].mean();post=N[s+1:s+9,k].max() if s+1<n else 0
        if post-pre<rise or post<.12: continue
        ev.append([s,k,float(v),float(post)])
    out=[];last={}
    for i,(s,k,v,p) in enumerate(ev):
        nx=min([q[0] for q in ev[i+1:] if q[1]==k][:1]+[n-1]);e=s+3
        while e<nx and N[e,k]>.45*p:e+=1
        out.append((float(t[s]),float(t[min(e,n-1)]),int(k+21),p,v))
    return out
def pf(ev,r,tol=.1):return [round(sum(any(e[2]==p and abs(e[0]-a)<tol for e in ev) for a,b,p in r if p==x)/max(1,sum(p==x for *_,p in r)),2) for x in(74,70,69,65,62)]
if __name__=='__main__':
    r=ref()
    for q in('c2/ag_tuned','c2/ag_tuned_f'):
        t,N,O,C=load(q)
        for th in(.2,.25,.3,.35,.4):
            for ri in(.0,.03):
                ev=onsets(t,N,O,th,.8,rise=ri);hi=[e for e in ev if e[2]>=60];print(q[-7:],th,ri,len(hi),f1(hi,r,.1),pf(hi,r),'extra',collections.Counter(nm(e[2]) for e in hi if not any(p==e[2] and abs(a-e[0])<.1 for a,b,p in r)).most_common(6))
