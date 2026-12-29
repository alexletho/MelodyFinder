from learn3 import *
def sw(d,wav):
    x,_=sf.read(wav);x=resample_poly(x,1,2,axis=0).astype(np.float32);f='c2/snd_'+d.replace('/','_');x.tofile(f)
    r=subprocess.run([B+'run.sh','band',d,f],capture_output=True,text=True);os.remove(f);L=r.stdout.strip().split('\n')
    if r.returncode: print(r.stderr[-300:])
    return [tuple(map(float,l.split())) for l in L if l[0]!='#'],L[-1]
if __name__=='__main__':
    w=pickle.load(open('w.pkl','rb'));ix=[N.index(n) for n in SETS['noabs']]
    class M:
        def __init__(s,w,b):s.w=w;s.b=b
        def predict_proba(s,X): p=1/(1+np.exp(-(X[:,ix]@s.w+s.b)));return np.stack([1-p,p],1)
    m=[M(*l) for l in w];A={d[0]:d for d in D}
    for nme,ids in(('hard',range(260,520,5)),('normal',range(0,260,5))):
        S_=[];P_=[]
        for s in ids: S_.append(f1(sw(f'g/{s}/mix',f'g/{s}/mix.wav')[0],A[s][5]));P_.append(run([A[s]],*m,leap=.05,trunc=3,bias=.6)[0])
        S_=np.array(S_);P_=np.array(P_);print(nme,'swift',S_.mean(0).round(3),'python',P_.mean(0).round(3),'songs that differ',int((abs(S_-P_).max(1)>.02).sum()))
