"""Wide-angle LCC alternatives. All inputs are log2 camera RGB, top row first."""
import os
for key in ("OMP_NUM_THREADS", "OPENBLAS_NUM_THREADS", "VECLIB_MAXIMUM_THREADS", "MKL_NUM_THREADS"):
    os.environ.setdefault(key, "1")

from functools import lru_cache
from pathlib import Path
import json
import numpy as np
from scipy.ndimage import gaussian_filter

ROOT = Path(__file__).resolve().parent
F32 = np.float32
AY, AX = np.mgrid[0:36, 0:48]
COORD = np.stack([np.ones_like(AX), (AX-23.5)/23.5, (AY-17.5)/17.5], -1)[2:-2:3,2:-2:3].reshape(-1,3).astype(F32)
PROJ = np.linalg.pinv(COORD).astype(F32)
SCALE = np.asarray([.1,.045,.045], dtype=F32)
# Plane/curvature scoring and first-difference chromaticity have separate roles.
DEFAULT = dict(mix=.25, chroma=.15, temperature=.03, strength=.85)
CONF = ROOT/"math-calibration.json"

def channels(im):
    im = np.asarray(im, dtype=F32)
    return np.stack([im[...,1], im[...,0]-im[...,1], im[...,2]-im[...,1]], axis=-1)

def features(image):
    data = channels(image)
    # The observed image and all candidate gains see the same linear smoother.
    smooth = gaussian_filter(data, sigma=([0] * (data.ndim-3) + [.9,.9,0]), mode="nearest")
    plane = smooth[...,2:-2:3,2:-2:3,:].reshape(data.shape[:-3]+(-1,3))
    curv, slopes = [], []
    for h in (3,7):
        for dy,dx in ((0,h),(h,0),(h,h),(h,-h)):
            # Exclude the filter boundary before applying a centered difference.
            m = 2
            ys = np.arange(m+abs(dy),36-m-abs(dy),3)
            xs = np.arange(m+abs(dx),48-m-abs(dx),3)
            cy,cx = np.meshgrid(ys,xs,indexing="ij")
            cy,cx = cy.ravel(),cx.ravel()
            a = smooth[...,cy-dy,cx-dx,:]
            b = smooth[...,cy+dy,cx+dx,:]
            c = smooth[...,cy,cx,:]
            curv.append((a+b-2*c, h))
            if h==3:
                slopes.append((b-a)[...,1:])
    return plane,curv,slopes

@lru_cache(maxsize=8)
def bank_features(lens):
    import bench
    pos,gain=bench.bank(lens)
    return np.asarray(pos),gain,features(gain)

def robust_loss(values,scale):
    return np.log1p(np.square(values/scale))

def plane_scores(samples):
    # Approximate robust per-channel affine regression with two IRLS iterations.
    # All three coefficients are nuisance illumination; only residuals localise.
    coeff = np.einsum("fp,kpc->kfc", PROJ,samples,optimize=False)
    residual=samples-np.einsum("pf,kfc->kpc",COORD,coeff,optimize=False)
    for _ in range(2):
        absr=np.abs(residual)
        width=np.maximum(np.median(absr,axis=1,keepdims=True),SCALE*.32)
        weights=1/(1+np.square(residual/(1.6*width)))
        n=np.einsum("kpc,pi,pj->kcij",weights,COORD,COORD,optimize=False)
        rhs=np.einsum("kpc,pi->kci",weights*samples,COORD,optimize=False)
        coeff=np.linalg.solve(n,rhs).transpose(0,2,1)
        residual=samples-np.einsum("pf,kfc->kpc",COORD,coeff,optimize=False)
    return robust_loss(residual,SCALE).mean(axis=(1,2))

def costs(lens,image):
    pos,gain,(p0,c0,s0)=bank_features(lens)
    p,c,s=features(image)
    global_score=plane_scores(p0+p)
    curve_score=np.zeros(len(pos))
    for (deriv0,h),(deriv,_) in zip(c0,c):
        scale=SCALE*(.22 if h==3 else .7)
        curve_score+=robust_loss(deriv0+deriv,scale).mean(axis=(1,2))
    curve_score/=len(c)
    chromatic=np.zeros(len(pos))
    for deriv0,deriv in zip(s0,s):
        chromatic+=robust_loss(deriv0+deriv,.028).mean(axis=(1,2))
    chromatic/=len(s)
    def normalized(v):
        return (v-v.min())/max(float(np.percentile(v,80)-v.min()),.0001)
    return np.stack([normalized(global_score),normalized(curve_score),normalized(chromatic)])

def posterior(score,temperature):
    if temperature<=0:
        p=np.zeros_like(score);p[np.argmin(score)]=1
        return p
    z=np.exp(-(score-score.min())/temperature)
    return z/z.sum()

def predicted(lens,scores,opts,only_final=False):
    pos,gain,_=bank_features(lens)
    p,d,c=scores
    mix,cl,temperature,strength=(opts[k] for k in ("mix","chroma","temperature","strength"))
    blend=(1-mix-cl)*d+mix*p+cl*c
    def single(score):
        idx=np.argmin(score)
        return dict(position=pos[idx],map=gain[idx],strength=1.0)
    weights=posterior(blend,temperature)
    est=dict(position=weights@pos,
             map=np.einsum("k,kijc->ijc",weights.astype(F32),gain,optimize=False)*strength,
             strength=float(strength))
    if only_final:return est
    return {"plane":single(p),"curvature":single(d),"robust":single(blend),"robust_blend":est}

def predict(lens,image):
    opts=json.loads(CONF.read_text()) if CONF.exists() else DEFAULT
    return predicted(lens,costs(lens,image),opts)

def green_rms(g):
    a=g[...,2:-2,2:-2,1]
    return a.std(axis=(-1,-2))

def tune():
    import bench
    # Precompute Gram matrices instead of storing reconstructed calibration fields.
    grids=[(m,c,t,a) for m,c in ((0,0),(.3,0),(.6,0),(0,.15),(.3,.15),(.3,.4))
                for t in (0,.01,.03,.08) for a in (.7,.85,1)]
    results={key:[] for key in grids}
    for lens in bench.LENSES:
        pos,gain,_=bank_features(lens)
        flats=gain[:,2:-2,2:-2,1].reshape(len(gain),-1)
        flats=(flats-flats.mean(axis=1,keepdims=True)).astype(np.float64)
        gram=flats@flats.T/flats.shape[1]
        for i in range(72):
            image,xy,truth,cat=bench.example(lens,"val",i)
            f=truth[2:-2,2:-2,1].reshape(-1)
            f=f-f.mean(); v=np.mean(f*f); dot=flats@f/len(f)
            p,d,c=costs(lens,image)
            for m,cl,t in {key[:3] for key in grids}:
                score=m*p+(1-m-cl)*d+cl*c
                w=posterior(score,t)
                pred2=w@gram@w
                both=w@dot
                for a in (.7,.85,1):
                    rmse=np.sqrt(max(0,v+a*a*pred2-2*a*both))
                    results[m,cl,t,a].append((rmse,np.sqrt(v)))
    def criterion(key):
        e,r=np.asarray(results[key]).T
        # A 50% attenuation reduction is primary; protect the worst 10% as tie breaker.
        return (np.mean(e<=.5*r), -np.mean(e>r+.01), -np.quantile(e/r,.9),-np.mean(e/r))
    key=max(grids,key=criterion)
    opts=dict(zip(("mix","chroma","temperature","strength"),key))
    CONF.write_text(json.dumps(opts)+"\n")
    for rank in sorted(grids,key=criterion,reverse=True)[:5]:
        print("validation",rank,criterion(rank),flush=True)
    return opts

def main():
    import bench
    opts=tune()
    print("frozen options",opts,flush=True)
    saved={}
    for lens in bench.LENSES:
        per={}
        for i in range(96):
            image,xy,gain,cat=bench.example(lens,"test",i)
            for key,res in predicted(lens,costs(lens,image),opts).items():
                per.setdefault(key,[]).append(res["position"])
                if key=="robust_blend":per.setdefault(key+"_maps",[]).append(res["map"])
        for key,val in per.items():
            saved.setdefault(key,[]).append(val)
    np.savez_compressed(ROOT/"math-results.npz",**{k:np.asarray(v,dtype=F32) for k,v in saved.items()})

if __name__=="__main__": main()

# This fallback is a separate validation-calibrated decision. It does not alter
# the primary predictor above. Construct the convex hull using exposure-centered
# log2 green gains on the same image pixels over which accuracy is assessed.
HULL_CONF = ROOT/"hull-calibration.json"

@lru_cache(maxsize=8)
def hull_gram(lens):
    _,gain,_=bank_features(lens)
    flat=gain[:,2:-2,2:-2,1].reshape(len(gain),-1).astype(np.float64)
    flat-=flat.mean(axis=1,keepdims=True)
    return flat@flat.T/flat.shape[1]

def hull_score(lens,image):
    features=costs(lens,image)
    opts=json.loads(CONF.read_text())
    p,d,c=features
    return (1-opts["mix"]-opts["chroma"])*d+opts["mix"]*p+opts["chroma"]*c

def calibrate_hull():
    import bench
    conf={}
    for lens in bench.LENSES:
        pos,_,_=bank_features(lens)
        # Do not calibrate on val used to choose primary-score parameters.
        # A reserved range of the train seed stream is disjoint from val/test.
        # Items share generated scenes across lenses; rank cutoffs are lens-specific.
        deficits=[]
        for i in range(5000,5072):
            obs,truth,_,_=bench.example(lens,"train",i)
            s=hull_score(lens,obs)
            nearest=np.argmin(np.linalg.norm(pos-truth,axis=1))
            deficits.append(s[nearest]-s.min())
        k=int(np.ceil(.90*(len(deficits)+1)))
        conf[lens]=float(np.sort(deficits)[k-1])
    HULL_CONF.write_text(json.dumps(conf)+"\n")
    return conf

def safe_hull(lens,observed=None,score=None):
    if score is None:score=hull_score(lens,observed)
    q=json.loads(HULL_CONF.read_text())[lens]
    keep=np.flatnonzero(score<=score.min()+q+1e-10)
    gram=hull_gram(lens)[np.ix_(keep,keep)]
    # Approximate the nearest point to zero on the convex hull of the centered
    # templates. Frank–Wolfe's linear minimizer is the least-aligned candidate.
    best=int(np.argmin(gram.diagonal()))
    w=np.zeros(len(keep));w[best]=1
    product=gram[:,best].copy()
    for _ in range(96):
        n2=w@product
        j=np.argmin(product)
        gap=n2-product[j]
        if gap<=1e-6*max(n2,.001):break
        denominator=gram[j,j]-2*product[j]+n2
        step=min(1.,max(0.,gap/max(denominator,1e-15)))
        w*=1-step;w[j]+=step
        product=(1-step)*product+step*gram[:,j]
    # Exact discretized guarantee despite limited optimizer iterations:
    # dot(g_j,h) >= ||h||^2 after shrinking if necessary.
    n2=w@product
    strength=float(np.clip(product.min()/max(n2,1e-18),0,1))
    pos,gain,_=bank_features(lens)
    field=np.einsum("k,kijc->ijc",w.astype(F32),gain[keep],optimize=False)*strength
    margin=float((strength*product).min()-strength**2*n2)
    return dict(position=w@pos[keep],map=field,strength=strength,candidates=keep,margin=margin)
