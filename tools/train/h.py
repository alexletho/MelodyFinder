import numpy as np, onnxruntime as ort, soundfile as sf, subprocess, os, sys, glob
from scipy.signal import resample_poly
B='/home/user/w/'
S=ort.InferenceSession(B+'dl/bp/basic_pitch/saved_models/icassp_2022/nmp.onnx')
def analyze(x):
    st=-15*256;T=[];C=[];N=[];O=[]
    while st+15*256<len(x):
        w=np.zeros(43844,np.float32);a=max(0,-st);b=min(43844,len(x)-st);w[a:b]=x[st+a:st+b]
        n,o,c=S.run(['StatefulPartitionedCall:1','StatefulPartitionedCall:2','StatefulPartitionedCall:0'],{'serving_default_input_2:0':w[None,:,None]})
        for j in range(15,157):
            t=(st+j*256)/22050
            if T and t<T[-1]+.006: continue
            if t>len(x)/22050: break
            T.append(t);C.append(c[0,j]);N.append(n[0,j]);O.append(o[0,j])
        st+=43844-7680
    return [np.array(v,np.float32) for v in(T,N,O,C)]
def save(d,m):
    os.makedirs(d,exist_ok=True)
    for k,v in zip(('times','note','onset','contour'),m): v.tofile(f'{d}/{k}')
def track(d,*a):
    r=subprocess.run([B+'run.sh','track',d,*a],capture_output=True,text=True)
    if r.returncode: raise Exception(r.stderr[-800:])
    L=r.stdout.strip().split('\n');return [tuple(map(float,l.split())) for l in L if l[0]!='#'],L[-1]
def f1(est,ref,tol=.08):
    used=set();hit=0
    for s,e,p,*_ in ref:
        for i,q in enumerate(est):
            if i not in used and q[2]==p and abs(q[0]-s)<tol: used.add(i);hit+=1;break
    return round(hit/max(1,len(est)),2),round(hit/max(1,len(ref)),2)
NN=['C','C#','D','D#','E','F','F#','G','G#','A','A#','B']
nm=lambda p:NN[int(p)%12]+str(int(p)//12-1)
