from tune import *
def loopq(s):
    k=s['k'];d=f'c2/r_{k}';u=float(open(d+'/tun').read());n,i,_=swift(d,f'/tmp/lp_r_{k}.wav',u,'','s17');return k,float(i.split('loop')[1]),[x[:3] for x in n]
if __name__=='__main__':
    R=[s for s in both() if s['P'][2]>=.4];B=bandset();w=train(R,B,1,1e-3,C);w=[x*np.r_[C,1] for x in w];pickle.dump(w,open('c2/f/w17.pkl','wb'));j=[N.index(x) for x in SEL];print(SEL)
    for x in w:print([round(float(v),3) for v in x[j]],round(float(x[-1]),3))
    A=both();A={s['k']:s for s in A}
    with ThreadPoolExecutor(4) as p:X=list(p.map(loopq,A.values()))
    pickle.dump(X,open('c2/f/loopq.pkl','wb'))
    for k,L,n in X:
        if L:s=A[k];print(s['name'][:40],round(L,2),'coverage',round(s['P'][2],2),'loop',bestF(n,s['R'],s['P'][0]),'new band line',bestF(pr(s,w,1.5,.08),s['R'],s['P'][0]),'old band line',bestF(notes(s['E'],line(s['E'])),s['R'],s['P'][0]))
