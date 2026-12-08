#!/usr/bin/env python3
"""Refine learned color with bounded hue-dependent OKLab chroma correction."""
import argparse,json,math
from pathlib import Path
import numpy as np
from PIL import Image
from benchmark_learned_raw_style import raw_crop,apply_block

M1=np.array([[.4122214708,.5363325363,.0514459929],[.2119034982,.6806995451,.1073969566],[.0883024619,.2817188376,.6299787005]],np.float32)
M2=np.array([[.2104542553,.7936177850,-.0040720468],[1.9779984951,-2.4285922050,.4505937099],[.0259040371,.7827717662,-.8086757660]],np.float32)
IM1=np.linalg.inv(M1).astype(np.float32);IM2=np.linalg.inv(M2).astype(np.float32)
def to_oklab(rgb):
    x=np.where(rgb<=.04045,rgb/12.92,((rgb+.055)/1.055)**2.4)
    return np.cbrt(x@M1.T)@M2.T
def from_oklab(lab):
    x=((lab@IM2.T)**3)@IM1.T
    x=np.clip(x,0,1)
    return np.where(x<=.0031308,12.92*x,1.055*x**(1/2.4)-.055)
def correct(rgb,params):
    lab=to_oklab(rgb)
    c=np.hypot(lab[...,1],lab[...,2])
    h=np.mod(np.arctan2(lab[...,2],lab[...,1]),2*np.pi)
    gains=np.asarray(params["hue_gains"],dtype=np.float32)
    idx=h*len(gains)/(2*np.pi)
    a=np.floor(idx).astype(np.int32)%len(gains);b=(a+1)%len(gains);f=idx-np.floor(idx)
    gain=gains[a]*(1-f)+gains[b]*f
    # leave neutrals alone; avoid amplifying nearly-grey sensor noise
    weight=np.clip((c-.012)/.035,0,1)
    gain=1+(gain-1)*weight
    lab[...,1:]*=gain[...,None]
    return from_oklab(lab).astype(np.float32)
def metrics(ref,pred):
    a=to_oklab(ref);b=to_oklab(pred)
    ac=np.hypot(a[...,1],a[...,2]);bc=np.hypot(b[...,1],b[...,2])
    mask=ac>.03
    return dict(psnr_db=float(-10*np.log10(np.mean((ref-pred)**2))),
      mean_reference_chroma=float(ac[mask].mean()),mean_candidate_chroma=float(bc[mask].mean()),
      chroma_ratio=float(bc[mask].mean()/ac[mask].mean()),
      mean_absolute_chroma_error=float(np.mean(np.abs(ac[mask]-bc[mask]))),
      chromatic_pixels=int(mask.sum()))
def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('--preset',type=Path,required=True)
    p.add_argument('--reference-raw',type=Path,required=True)
    p.add_argument('--reference-edit',type=Path,required=True)
    p.add_argument('--out',type=Path,required=True)
    a=p.parse_args()
    preset=json.loads(a.preset.read_text())
    raw=raw_crop(a.reference_raw)
    with Image.open(a.reference_edit) as im:ref=np.asarray(im.convert('RGB'))[::6,::6].astype(np.float32)/255
    pred=apply_block(raw[::6,::6].astype(np.float32)/65535,preset)
    assert ref.shape==pred.shape
    x=to_oklab(pred);y=to_oklab(ref)
    c=np.hypot(x[...,1],x[...,2]);target=np.hypot(y[...,1],y[...,2])
    h=np.mod(np.arctan2(x[...,2],x[...,1]),2*np.pi)
    train=np.arange(c.size).reshape(c.shape)%5!=0
    # Learn robust median gain by hue, weighting reliable chromatic regions.
    # Enforce conservative bounds; the neutral gate applies during inference.
    centers=np.linspace(0,2*np.pi,12,endpoint=False)
    gains=[]
    for center in centers:
        delta=np.abs(np.angle(np.exp(1j*(h-center))))
        mask=train & (delta<np.pi/8) & (c>.025) & (target>.025)
        ratio=target[mask]/np.maximum(c[mask],1e-6)
        gain=float(np.median(ratio)) if len(ratio)>100 else 1.
        gains.append(float(np.clip(gain,.85,1.55)))
    # Circular smoothing across neighboring hue sectors.
    gains=np.array(gains);gains=.6*gains+.2*np.roll(gains,1)+.2*np.roll(gains,-1)
    refinement=dict(hue_gains=gains.tolist(),space='OKLab',neutral_gate=[.012,.047],bounds=[.85,1.55])
    revised=correct(pred,refinement)
    hold=~train
    result=dict(before=metrics(ref[hold],pred[hold]),after=metrics(ref[hold],revised[hold]),hue_gains=refinement['hue_gains'])
    preset['name']='manual-look-v2-chroma-experimental'
    preset['chroma_refinement']=refinement
    preset['chroma_validation']=result
    with a.out.open('x') as f:json.dump(preset,f,indent=2);f.write('\n')
    print(json.dumps(result,indent=2))
if __name__=='__main__':main()
