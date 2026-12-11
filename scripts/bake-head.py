# Bake a dot cloud from the MakeHuman (CC0) head: position, normal, ambient occlusion, feature weight.
import sys, numpy as np
from PIL import Image, ImageDraw
src, out, n = sys.argv[1], sys.argv[2], int(sys.argv[3])
V=[];F=[];E=[];g=None
for line in open(src):
    if line.startswith("v "): V.append([float(x) for x in line.split()[1:4]])
    elif line.startswith("g "): g=line.split()[1]
    elif line.startswith("f ") and g=="body": F.append([int(t.split("/")[0])-1 for t in line.split()[1:]])
    elif line.startswith("f ") and g in ("helper-l-eye","helper-r-eye"): E.append([int(t.split("/")[0])-1 for t in line.split()[1:]])
V=np.array(V); F=np.array(F); E=np.array(E)
print("eye faces",E.shape)
F=np.concatenate([F,E])
top=V[np.unique(F)][:,1].max(); cut=top-2.75
tris=np.concatenate([F[:,[0,1,2]],F[:,[0,2,3]]])
a,b,c=V[tris[:,0]],V[tris[:,1]],V[tris[:,2]]
fn=np.cross(b-a,c-a)
VN=np.zeros_like(V)
for k in range(3): np.add.at(VN,tris[:,k],fn)
VN/=np.linalg.norm(VN,axis=1,keepdims=True)+1e-9
# mean-curvature-ish: distance from the average of quad neighbours, along the normal
nb_sum=np.zeros_like(V); nb_cnt=np.zeros(len(V))
for q in F:
    for i in range(4):
        for j in (q[(i+1)%4],q[(i+3)%4]):
            nb_sum[q[i]]+=V[j]; nb_cnt[q[i]]+=1
lap=V-nb_sum/np.maximum(nb_cnt,1)[:,None]
curv=(lap*VN).sum(1)  # >0 bumps (brow, nose, lips), <0 hollows (sockets, corners)
keep=V[tris][:,:,1].min(axis=1)>cut
tris=tris[keep]; a,b,c=V[tris[:,0]],V[tris[:,1]],V[tris[:,2]]
area=np.linalg.norm(np.cross(b-a,c-a),axis=1)/2
tcs=curv[tris].mean(1); tcs=np.clip(tcs/np.percentile(np.abs(tcs),95),-1,1); tc=np.abs(tcs)
tn=VN[tris].mean(1)
cen=V[tris].mean(1)
def ss(e0,e1,x):
    k=np.clip((x-e0)/(e1-e0),0,1); return k*k*(3-2*k)
# brow to chin, in front of the ears, with soft edges so there's no seam
face=(np.clip(tn[:,2],0,1)**0.5)*ss(0.4,1.0,cen[:,2])*ss(top-2.55,top-2.25,cen[:,1])*(1-ss(top-1.05,top-0.35,cen[:,1]))
neck=cen[:,1]<top-2.35
w=area*(0.35+1.8*tc**0.8)*(0.45+5.0*face)*np.where(neck,0.35,1)
rng=np.random.default_rng(7)
pick=rng.choice(len(tris),int(n*1.9),p=w/w.sum())
u=rng.random((len(pick),1)); v=rng.random((len(pick),1)); m=(u+v)>1; u[m]=1-u[m]; v[m]=1-v[m]
t=tris[pick]
P=V[t[:,0]]+(V[t[:,1]]-V[t[:,0]])*u+(V[t[:,2]]-V[t[:,0]])*v
N=VN[t[:,0]]*(1-u-v)+VN[t[:,1]]*u+VN[t[:,2]]*v; N/=np.linalg.norm(N,axis=1,keepdims=True)
K=tcs[pick]; FW=face[pick]

def hits(O,D,a,b,c):
    e1=b-a; e2=c-a; res=np.zeros(len(O),bool)
    for i in range(0,len(O),192):
        o=O[i:i+192,None,:]; d=D[i:i+192,None,:]
        h=np.cross(d,e2[None]); det=(e1[None]*h).sum(-1)
        f=1/np.where(np.abs(det)<1e-12,1e-12,det); sv=o-a[None]
        uu=f*(sv*h).sum(-1); q=np.cross(sv,e1[None]); vv=f*(d*q).sum(-1); tt=f*(e2[None]*q).sum(-1)
        res[i:i+192]=((np.abs(det)>1e-12)&(uu>=0)&(vv>=0)&(uu+vv<=1)&(tt>2e-3)).any(1)
    return res
outer=~hits(P+N*1e-3,N,a,b,c)
P,N,K,FW=P[outer][:n],N[outer][:n],K[outer][:n],FW[outer][:n]
print("outer",outer.sum(),"kept",len(P))
ao=FW  # slot 7: how much this dot belongs to the face (vs skull/neck)
hy=(top+cut)/2; s=2/(top-cut)
P=(P-np.array([0,hy,P[:,2].mean()]))*s
np.concatenate([P,N,ao[:,None],K[:,None]],axis=1).astype("<f4").tofile(out)
print("x",P[:,0].min().round(2),P[:,0].max().round(2),"y",P[:,1].min().round(2),P[:,1].max().round(2),"z",P[:,2].min().round(2),P[:,2].max().round(2),"ao",ao.mean().round(2))

def shade(p,nn,ao,k):
    L=np.array([0.15,0.35,0.92]); L/=np.linalg.norm(L)
    lam=np.clip(nn@L,0,1)
    face=nn[:,2]
    rim=np.where(face>-0.15,(1-np.abs(face))**3,0)
    shape=np.clip(0.55+0.6*k,0.1,1.3)   # bumps catch light, hollows fall into shadow
    b=(0.1+0.8*lam**2)*shape+0.6*rim
    b=np.where(face<-0.15,0.05,b)        # the back of the head stays almost dark
    b*=0.5+0.5*np.clip(ao*1.5,0,1)       # skull and neck quieter than the face
    b*=np.clip((p[:,1]+1.0)/0.45,0,1)
    return np.clip(b,0,1)
def render(yaw,path,size=520):
    cy,sy=np.cos(yaw),np.sin(yaw); R=np.array([[cy,0,sy],[0,1,0],[-sy,0,cy]])
    p=P@R.T; nn=N@R.T; br=shade(p,nn,ao,K)
    img=Image.new("RGB",(size,size),"black"); d=ImageDraw.Draw(img)
    for i in np.argsort(p[:,2]):
        x=size/2+p[i,0]*size*0.36; y=size/2-p[i,1]*size*0.36; r=0.8+0.6*(p[i,2]+1)/2
        cc=int(255*br[i]); d.ellipse([x-r,y-r,x+r,y+r],fill=(cc,cc,cc))
    img.save(path)
for yaw,name in [(0,"front"),(0.5,"quarter"),(1.3,"side")]:
    render(yaw,out.replace(".bin",f"_{name}.png"))
