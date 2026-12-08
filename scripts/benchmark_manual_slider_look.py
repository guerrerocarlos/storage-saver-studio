#!/usr/bin/env python3
"""Approximate documented Luminar adjustments independently using calibrated RAW tone/color and OKLab."""
import argparse,json
from pathlib import Path
import numpy as np
from PIL import Image
from benchmark_learned_raw_style import raw_crop,apply_block,encode
from refine_raw_style_chroma import to_oklab,from_oklab,metrics

SLIDERS=dict(white_balance="As Shot",profile="Luminar Default (reference only)",
             displayed_temperature=5455,displayed_tint=16,exposure_ev=-.30,
             smart_contrast=-23,highlights=-97,shadows=37,saturation=16,vibrance=26,remove_color_cast=0)

def color(rgb,params):
    lab=to_oklab(rgb)
    c=np.hypot(lab[...,1],lab[...,2])
    # Saturation affects all chromatic pixels; vibrance preferentially lifts
    # less saturated colors. Neutral pixels stay neutral. Slider response is
    # independently calibrated, not a claim about Luminar's internal math.
    sat=params["saturation_response"]*SLIDERS["saturation"]/100
    vb=params["vibrance_response"]*SLIDERS["vibrance"]/100
    gate=np.clip(c/.018,0,1)
    vibrance=np.clip(1-c/.20,0,1)
    lab[...,1:]*=(1+gate*(sat+vb*vibrance))[...,None]
    return from_oklab(lab).astype(np.float32)

def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("--base",type=Path,required=True)
    p.add_argument("--reference-raw",type=Path,required=True)
    p.add_argument("--reference-edit",type=Path,required=True)
    p.add_argument("--source",type=Path,nargs="+",required=True)
    p.add_argument("--out",type=Path,required=True)
    p.add_argument("--codec",type=Path,required=True)
    a=p.parse_args()
    preset=json.loads(a.base.read_text())
    raw=raw_crop(a.reference_raw)
    with Image.open(a.reference_edit) as im: ref=np.asarray(im.convert("RGB"))[::10,::10].astype(np.float32)/255
    pred=apply_block(raw[::10,::10].astype(np.float32)/65535,preset)
    del raw
    assert ref.shape==pred.shape
    lab=to_oklab(pred); target=to_oklab(ref)
    c=np.hypot(lab[...,1],lab[...,2]); ct=np.hypot(target[...,1],target[...,2])
    train=np.arange(c.size).reshape(c.shape)%5!=0
    m=train&(ct>.03)&(c>.012)
    # Fit response coefficients against chroma, using a modest penalty for
    # deviation from target mean chroma as well as individual pixel error.
    best=None
    for sat in np.linspace(0,2.5,26):
        for vb in np.linspace(0,2.5,26):
            est=c[m]*(1+np.clip(c[m]/.018,0,1)*(.16*sat+.26*vb*np.clip(1-c[m]/.20,0,1)))
            err=np.mean(np.abs(est-ct[m]))+.7*abs(est.mean()-ct[m].mean())
            if best is None or err<best[0]:best=(err,float(sat),float(vb))
    params=dict(saturation_response=best[1],vibrance_response=best[2])
    hold=~train
    new=color(pred,params)
    preset["slider_approximation"]=params
    preset["manual_settings"]=SLIDERS
    preset["name"]="manual-slider-look-v3-experimental"
    preset["slider_validation"]=dict(before=metrics(ref[hold],pred[hold]),after=metrics(ref[hold],new[hold]))
    a.out.mkdir(parents=True,exist_ok=False)
    (a.out/"STYLE_PRESET.json").write_text(json.dumps(preset,indent=2)+"\n")
    print(json.dumps(dict(params=params,validation=preset["slider_validation"]),indent=2),flush=True)
    for source in a.source:encode(source,preset,a.out/source.stem,str(a.codec),40,3840)
if __name__=="__main__":main()
