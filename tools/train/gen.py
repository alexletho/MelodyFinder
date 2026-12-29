"""Random but musical band arrangements with a known melody. mix = lead + band, stereo, with room."""
from h import *;import tinysoundfont as tsf,pretty_midi,random,json
from scipy.signal import fftconvolve
from multiprocessing import Pool
sfp=os.path.dirname(pretty_midi.__file__)+'/TimGM6mb.sf2'
SR=44100
LEADS=[0,4,11,22,24,26,27,40,42,56,60,64,65,66,68,71,73,75,80,81,82,85,105]
MAJ=[[0,5,7,0],[0,7,9,5],[9,5,0,7],[0,9,5,7],[0,4,5,7],[2,7,0,0]];
def synth(ev,progs,T):
    sy=tsf.Synth(samplerate=SR);i=sy.sfload(sfp)
    for c,p in progs.items(): sy.program_select(c,i,128 if c==9 else 0,p,c==9)
    out=[];now=0
    for t,c,p,v in sorted(ev,key=lambda e:(e[0],e[3]>0))+[(T,0,0,0)]:
        n=int(t*SR)-now
        if n>0: out.append(np.frombuffer(bytes(sy.generate(n)),np.float32).reshape(-1,2).copy());now+=n
        (sy.noteon(c,int(p),int(v)) if v else sy.noteoff(c,int(p)))
    return np.concatenate(out)
def make(seed):
    r=random.Random(seed);nr=np.random.RandomState(seed);bpm=r.uniform(72,150);b=60/bpm;key=r.randrange(12);sc=[0,2,4,5,7,9,11]
    prog=r.choice(MAJ);bars=max(6,int(22/(4*b)));T0=.4;H=lambda s:r.gauss(0,s)
    chords=[prog[k%4] for k in range(bars)]
    def tri(root): 
        d=sc.index(root);return [sc[(d+k)%7]+(12 if d+k>=7 else 0) for k in(0,2,4)]
    # melody: rhythm cells, chord tones on strong beats, steps between, rests, repeated notes
    lead=r.choice(LEADS);base=60+key if key<7 else 48+key
    oc=r.choice([0,0,12,12,-12] if lead not in(73,75,56) else [0,12])
    if lead in(42,66,60,26): oc=0
    ref=[];p=None;t=0
    cells=[[1,1,1,1],[2,1,1],[1.5,.5,1,1],[.5,.5,1,2],[.5]*4+[1,1],[1,.5,.5,2],[3,-1],[-1,1,1,1],[.5]*8,[1.5,.5,2],[.75,.25,1,2]]
    pat=[r.choice(cells) for _ in range(4)]
    for k in range(bars):
        ch=set(x%12 for x in tri(chords[k]));pos=0
        for d in(pat[k%4] if r.random()<.8 else r.choice(cells)):
            if d>0:
                opts=[q for q in range(-3,15) if q%12 in sc]
                if p is None: p=r.choice([4,7,0])
                w=[(.2 if q==p else 1)*np.exp(-abs(q-p)/2.6)*(3 if pos%2==0 and q%12 in ch else 1) for q in opts]
                p=r.choices(opts,w)[0];ref.append((T0+(k*4+pos)*b+H(.008),d*b*r.uniform(.75,.98),base+oc+p))
            pos+=abs(d)
    T=T0+bars*4*b+1.2;ref=[(max(.05,s),max(.05,s)+d,q) for s,d,q in ref]
    vib=[]
    L=synth([(s,0,q,r.randint(88,112)) for s,e,q in ref]+[(e,0,q,0) for s,e,q in ref],{0:lead},T)
    # band
    st=[];K=(48+key if key<8 else 36+key)+r.choice([0,0,0,12,-5+5])
    def part(pr,f): st.append((pr,f))
    parts=[]
    style=r.choice(['strum','arp','pad','comp','pad+arp','strum+pad'])
    for sty in style.split('+'):
        ev=[];pr=r.choice({'strum':[24,25,27,0],'arp':[0,24,46,25,5],'pad':[48,49,50,89,90,16,19],'comp':[0,4,5,27,16]}[sty])
        for k in range(bars):
            c=[K+x for x in tri(chords[k])];hi=r.random()<.35;v=r.randint(55,85)
            c=c+[c[0]+12]+([c[1]+12] if hi else []);t0=T0+k*4*b
            if sty=='pad': 
                for x in c: ev+=[(t0+H(.01)+.01,1,x,v),(t0+3.95*b,1,x,0)]
            elif sty=='arp':
                for j in range(8): x=c[[0,1,2,3,2,1,2,1][j]];ev+=[(t0+j*b/2+H(.006)+.01,1,x,v),(t0+(j+.95)*b/2,1,x,0)]
            else:
                for j,on in enumerate([1,0,1,1,0,1,1,0] if sty=='strum' else [1,0,0,1,0,0,1,0]):
                    if on:
                        for m,x in enumerate(c): ev+=[(t0+j*b/2+.01+m*.007,1,x,v),(t0+(j+.9)*b/2,1,x,0)]
        parts.append(synth([(max(0,a),*z) for a,*z in ev],{1:pr},T))
    ev=[];bp=r.choice([32,33,34,38,39])
    for k in range(bars):
        x=K-12+tri(chords[k])[0];x=x-12 if x>50 else x
        for j in range(8 if r.random()<.4 else 4):
            step=4*b/ (8 if False else 4);
            if j<4: y=x+(7 if j==2 and r.random()<.4 else 0);ev+=[(T0+k*4*b+j*step,2,y,90),(T0+k*4*b+(j+.9)*step,2,y,0)]
    parts.append(synth(ev,{2:bp},T))
    if r.random()<.8:
        ev=[]
        for k in range(bars):
            for j in range(8):
                q=T0+k*4*b+j*b/2;ev+=[(q,9,42 if j%4!=3 else 46,r.randint(45,75))]
                if j in(0,4) or r.random()<.12: ev+=[(q,9,36,95)]
                if j in(2,6): ev+=[(q,9,38,90)]
        parts.append(synth(ev,{9:0},T))
    def rms(x): return np.sqrt((x**2).mean()+1e-12)
    n=min(len(L),*map(len,parts))
    def pan(x,a): m=x.mean(1);return np.stack([m*np.cos((a+1)*np.pi/4),m*np.sin((a+1)*np.pi/4)],1)*1.414
    band=0;wide=r.choice([0,0,.4,1,1]);blev=r.uniform(.6,1.8)
    for i,x in enumerate(parts):
        a=(r.uniform(-.7,.7) if i<len(parts)-2 or len(parts)<2 else 0)*wide
        band=band+pan(x[:n],a)/rms(x)*r.uniform(.6,1.4)*(blev if i==len(parts)-2 else 1)
    lead_db=r.uniform(-4,5);L=pan(L[:n],r.uniform(-.1,.1));L=L/rms(L)*rms(band)*10**(lead_db/20)*.75
    ir=nr.randn(int(SR*.9),2)*np.exp(-np.arange(int(SR*.9))/SR/r.uniform(.12,.3))[:,None];ir/=np.sqrt((ir**2).sum(0))
    wet=r.uniform(.05,.3);room=lambda x:x+wet*np.stack([fftconvolve(x[:,c],ir[:,c])[:n] for c in(0,1)],1)
    L,band=room(L),room(band);g=.8/np.abs(L+band).max()
    return (L+band)*g,L*g,band*g,ref,dict(lead=lead,style=style,db=lead_db,bpm=bpm,key=key,oc=oc)
def job(s):
    mix,L,band,ref,info=make(s);d=f'g/{s}';os.makedirs(d,exist_ok=True)
    sf.write(d+'/mix.wav',mix,SR,subtype='PCM_16');sf.write(d+'/lead.wav',L,SR,subtype='PCM_16');json.dump(dict(ref=ref,**info),open(d+'/ref.json','w'))
    for n,x in(('mix',mix),('lead',L)): save(f'{d}/{n}',analyze(resample_poly(x.mean(1),1,2).astype(np.float32)))
if __name__=='__main__':
    with Pool(4) as p: p.map(job,range(int(sys.argv[1]),int(sys.argv[2])),chunksize=1)
