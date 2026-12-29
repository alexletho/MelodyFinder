"""loop-based electronic tracks: arpeggio or riff that repeats, bass, maybe pad, drums, echo, detuned."""
from gen import *
def mk(seed):
    r=random.Random(seed+9000);bpm=r.uniform(95,140);b=60/bpm;key=r.randrange(12);mn=[0,2,3,5,7,8,10];base=60+key-(12 if key>6 else 0)+r.choice([0,0,12]);step=r.choice([.5,.5,.25,.25,.5])
    bars=r.choice([1,2,2,4]);prog=[r.choice([0,3,5,6,2]) for _ in range(4)];S=int(4/step);deg=lambda d:mn[d%7]+12*(d//7)
    cells=[r.choice([[0,2,4,2],[4,2,0,1],[0,2,4,7],[7,4,2,4],[0,4,2,4],[4,3,1,0],[0,1,2,4]]) for _ in range(2)];kind=r.choice(['arp','arp','riff'])
    pat=[]
    for k in range(bars):
        for i in range(S):
            if kind=='arp':d=prog[(k*4//max(1,bars))%4 if bars>1 else 0]+cells[k%2][i%4]
            else:
                if r.random()<.35:continue
                d=r.choice([0,1,2,3,4,4,5,7])
            pat.append((k*4+i*step,step*r.choice([.5,.9,.9,1.6]),base+deg(d)))
    T0=.05;L=bars*4;n=max(3,int(24/(L*b)));ref=[(T0+(k*L+s)*b,T0+(k*L+s+d)*b,p) for k in range(n) for s,d,p in pat];T=T0+n*L*b+1.
    ref=[z for z in ref];vel={i:r.randint(55,112) for i in range(len(pat))}
    def notes(R,prog_,ch=0,v=None):return synth([(s,ch,q,(v or vel[i%len(pat)])) for i,(s,e,q) in enumerate(R)]+[(e,ch,q,0) for s,e,q in R],{ch:prog_},T)
    lead=notes(ref,r.choice([0,4,5,80,81,87,88,90,98,99,102,11,46,62,63]))
    m=lead.copy()
    for g,dl in((r.uniform(.15,.45),.75*b),(r.uniform(.05,.2),1.5*b)) if r.random()<.7 else ():
        d=int(dl*SR);m[d:]+=g*lead[:-d]
    ir=np.random.RandomState(seed).randn(int(1.2*SR),2)*np.exp(-np.arange(int(1.2*SR))/SR/r.uniform(.15,.4))[:,None];ir/=np.sqrt((ir**2).sum(0));m+=r.uniform(.05,.3)*fftconvolve(m,ir,axes=0)[:len(m)]
    rms=lambda x:np.sqrt((x**2).mean()+1e-12);m/=rms(m);mix=m
    bs=[];c=[]
    for k in range(int(n*L/4)):
        root=36+key+deg(prog[k%4])-(12 if key>6 else 0);t0=T0+k*4*b
        bs+=[(t0+j*b,t0+(j+.8)*b,root) for j in range(4)] if seed%2 else [(t0,t0+3.9*b,root)]
        c+=[(t0,t0+3.95*b,root+24+x) for x in(0,deg((prog[k%4]+2))-deg(prog[k%4]),7)]
    x=notes(bs,r.choice([38,39,87]),2,95);mix=mix+x/rms(x)*r.uniform(.5,1.4)
    if r.random()<.6:x=notes(c,r.choice([89,90,94,95,50]),1,70);mix=mix+x/rms(x)*r.uniform(.2,.6)
    if r.random()<.75:
        ev=[(T0+j*b/2,9,q,v) for j in range(int(n*L*2)) for q,v in(((36,110),) if j%2==0 else ((42,70),))+(((39,90),) if j%4==2 else ())];x=synth(ev,{9:0},T);mix=mix+x/rms(x)*r.uniform(.4,1.1)
    k=2**(r.choice([0,0,.1,-.25,.37])/12);n_=int(len(mix)/k);q=np.arange(n_)*k;mix=np.stack([np.interp(q,np.arange(len(mix)),mix[:,j]) for j in(0,1)],1)
    ref=[(s/k,e/k,p) for s,e,p in ref]
    mix=mix/np.abs(mix).max()*.9;os.makedirs('wav',exist_ok=True);sf.write(f'wav/loop{seed}.wav',mix,SR);json.dump(dict(ref=ref,loop=L*b/k,step=step*b/k,kind=kind),open(f'wav/loop{seed}.json','w'));return seed,round(bpm),kind,bars,step,len(ref),round(len(mix)/SR)
if __name__=='__main__':
    with Pool(4) as p:print(*p.map(mk,range(24)),sep='\n')
