"""Common frozen sensor geometry, linear log2 RGB simulation and blind split definitions."""
from pathlib import Path
from functools import lru_cache
import json
import numpy as np
from scipy.ndimage import gaussian_filter,zoom,map_coordinates

D=Path(__file__).resolve().parent
LENSES=['43xl-2i','43xl-iiic','60xl-2i']
TYPES=['flat','tiles','directional','horizon','materials','curved','texture','mixed']
yy,xx=np.mgrid[:36,:48]
U=(xx+.5)/48-.5; V=.5-(yy+.5)/36
@lru_cache(None)
def atlas(lens):
    prefix=D/(lens+'-1')
    x,y,w,h=json.loads(prefix.with_suffix('.json').read_text())
    a=np.fromfile(prefix.with_suffix('.f32'),np.float32).reshape(h,w,3)
    return a,x,y
def field(lens,xy):
    a,x,y=atlas(lens)
    q=np.array([2*(32.9*V+xy[1]-y),2*(43.8*U+xy[0]-x)])
    return np.stack([map_coordinates(a[:,:,c],q,order=1,mode='constant',cval=np.nan,prefilter=False) for c in range(3)],axis=-1)
@lru_cache(None)
def bank(lens):
    if lens=='43xl-iiic':
        xs=[-18.08,*range(-16,17,4),18.16];ys=[-18.35,*range(-16,25,4),24.81]
    else:
        xs=[-25,*range(-24,25,4),25];ys=[-25,*range(-24,45,4),45]
    pos=[];g=[]
    for y in ys:
        for x in xs:
            z=field(lens,(x,y))
            if np.isfinite(z).all():
                pos.append((x,y));g.append(z)
    return np.array(pos),np.stack(g)
def scene(rng,k):
    u,v=U,V
    z=np.zeros_like(u);ch=np.zeros((36,48,3))
    ang=rng.uniform(0,2*np.pi); aa,bb=np.cos(ang),np.sin(ang)
    q=aa*u+bb*v;t=-bb*u+aa*v
    amp=rng.uniform(.55,2.55)
    if k==1:
        z=(np.floor((q+.9)*rng.uniform(3,12))+np.floor((t+.9)*rng.uniform(3,12)))%2*rng.uniform(.35,1.7)
    if k in (2,7):
        z+=amp*q
        ch+=q[:,:,None]*rng.normal(0,.12,(1,1,3))
    if k in (3,7):
        edge= v>rng.uniform(-.27,.26)+rng.uniform(-.5,.5)*u+rng.uniform(.015,.12)*np.cos(u*rng.uniform(6,15)+rng.uniform(-3,3))
        z+=edge*rng.uniform(.45,2.1)+v*amp*.5
        ch+=edge[:,:,None]*rng.uniform(-.65,.65,3)
    if k in (4,7):
        for _ in range(rng.integers(3,8)):
            a,b=rng.uniform(-.65,.65,2)
            mask=((u-a)/rng.uniform(.1,.5))**2+((v-b)/rng.uniform(.1,.5))**2<1
            z+=mask*rng.uniform(-1.25,1.25)
            ch+=mask[:,:,None]*rng.uniform(-.65,.65,3)
    if k==5:
        # Non-optical soft shadows / highlights with off-center illumination.
        ax,ay=rng.uniform(-.95,.95,2);spread=rng.uniform(.18,.60)
        z+=rng.choice([-1,1])*amp*np.exp(-((u-ax)**2+(v-ay)**2)/(2*spread**2))+q*rng.uniform(-.7,.7)
        ch+=z[:,:,None]*rng.uniform(-.15,.15,3)
    if k in (6,7):
        for sigma,weight in [(1.2,.20),(3.4,.30),(8.,.42)]:
            noise=gaussian_filter(rng.normal(size=u.shape),sigma,mode='reflect')
            z+=weight*noise/max(noise.std(),.001)
        ch+=np.sin((q*rng.uniform(4,14)+rng.random())*np.pi)[:,:,None]*rng.uniform(-.18,.18,3)
    z-=np.mean(z)
    return (z[:,:,None]+ch+rng.uniform(-.45,.45,3)-2.7).astype(np.float32)
def example(lens,split,i):
    # Independent parametric seeds. For paired lens comparisons the underlying scene
    # at a given index is shared, and shifts are sampled per lens with separate seeds.
    salt={'train':73,'val':1543,'test':9973}[split]
    k=i%8
    clean=scene(np.random.default_rng([salt,i,95]),k)
    rng=np.random.default_rng([salt,i,LENSES.index(lens),1179])
    for _ in range(500):
        tx=rng.uniform(-18,18) if lens=='43xl-iiic' else rng.uniform(-25,25)
        ty=rng.uniform(-18,24.8) if lens=='43xl-iiic' else rng.uniform(-25,45)
        xy=np.array([tx,ty])
        z=field(lens,xy)
        if np.isfinite(z).all() and np.quantile(z[:,:,1],.98)<5.5:break
    else:raise ValueError('No supported position')
    # Small linear read/shot perturbation in camera RGB without spatial priors.
    signal=np.exp2(clean-z)
    noisy=signal+rng.normal(size=signal.shape)*np.sqrt(4.e-9+signal*3.e-7)
    y=np.log2(np.maximum(noisy,2**-15)).astype(np.float32)
    return y,xy,z,TYPES[k]
