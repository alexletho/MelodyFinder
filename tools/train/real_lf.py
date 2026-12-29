from lr6 import *
y=[lab(s[2],s[1]) for s in S];X=[F2X(i)[:,[1,4,5,6,7,8]] for i in range(25)];m=fit(X,y,range(1,25));sc,lr=m[0],m[1];w=lr.coef_[0]/sc.scale_;b=lr.intercept_[0]-(w*sc.mean_).sum();w=w.round(3);b=round(b,3);print(w.tolist(),b)
pickle.dump((w,b),open('c2/f/wl17.pkl','wb'));o=[]
for i in range(25):
    st=step_of(S[i][2],S[i][3],S[i][4]);r=refine(S[i][2],np.clip(X[i]@w+b,-8,8),st,.5,3);o.append(f1(r,S[i][1],.1))
    if i==0:print(o[0],pf(r,S[0][1]))
print(np.mean(o[1:],0))
