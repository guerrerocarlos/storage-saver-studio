#!/usr/bin/env python3
"""Learn a portable tone/color preset from an aligned RAW + edited JPEG pair.

No Luminar dependency. A monotone luminance curve and regularized color
correction approximate the reference edit. Export JPEG, HEIC and Ultra HDR.
"""
import argparse
import json
import math
import os
from pathlib import Path
import subprocess
import tempfile
import time

os.environ.setdefault("OMP_NUM_THREADS","1")
import numpy as np
import rawpy
import pillow_heif
from PIL import Image,ImageCms
from benchmark_p3_hdr_heic import copy_capture
from benchmark_edited_ultra_hdr import alignment,linearize

LUMA=np.array([.2126,.7152,.0722],dtype=np.float32)
ICC=ImageCms.ImageCmsProfile(ImageCms.createProfile("sRGB")).tobytes()

def raw_crop(path, settings=None):
    with rawpy.imread(str(path)) as r:
        s=r.sizes
        opts=dict(use_camera_wb=True,output_color=rawpy.ColorSpace.sRGB,
                  gamma=(1,1),no_auto_bright=True,output_bps=16,
                  highlight_mode=rawpy.HighlightMode.Blend)
        if settings:
            wb=settings.get("wb","camera")
            opts.update(use_camera_wb=wb=="camera",use_auto_wb=wb=="auto",
                        no_auto_bright=not settings.get("auto_bright",False),
                        highlight_mode=int(settings.get("highlight_mode",2)),
                        fbdd_noise_reduction=rawpy.FBDDNoiseReductionMode(int(settings.get("fbdd",0))),
                        median_filter_passes=int(settings.get("median",0)),
                        noise_thr=float(settings.get("noise",0)) or None,
                        exp_shift=2**float(settings.get("raw_ev",0)) if settings.get("raw_ev",0) else None,
                        exp_preserve_highlights=float(settings.get("raw_preserve",0)),
                        adjust_maximum_thr=float(settings.get("raw_maximum",.75)),
                        chromatic_aberration=(float(settings.get("ca_red",1)),float(settings.get("ca_blue",1))))
            demosaic=settings.get("demosaic",-1)
            if demosaic>=0:opts["demosaic_algorithm"]=rawpy.DemosaicAlgorithm(int(demosaic))
        im=r.postprocess(**opts)
    x=s.crop_left_margin-s.left_margin;y=s.crop_top_margin-s.top_margin
    if s.flip==0 and s.crop_width and s.crop_height:
        return im[y:y+s.crop_height,x:x+s.crop_width].copy()
    # LibRaw applies camera orientation. Crop margins are unrotated;
    # retain full visible pixels for rotated inputs rather than guessing.
    return im

def gamma(x):
    x=np.clip(x,0,1)
    return np.where(x<=.0031308,12.92*x,1.055*np.power(x,1/2.4)-.055)

def tone_knots(preset):
    x=np.asarray(preset["tone_in"],dtype=np.float64)
    y=np.asarray(preset["tone_out"],dtype=np.float64)
    if "tone_bezier" not in preset:return x,y
    control=np.asarray(preset["tone_bezier"],dtype=np.float64)
    # Cubic Bezier control coordinates: x fractions of each segment,
    # absolute output luminance for y. Sample at 64 subdivisions per
    # segment; strictly ordered controls ensure invertible input mapping.
    if control.shape!=(len(x)-1,4):raise ValueError("Bezier controls must match curve segments")
    t=np.linspace(0,1,65)[:-1][None,:];u=1-t
    width=np.diff(x)[:,None]
    x0=x[:-1,None];x3=x[1:,None]
    y0=y[:-1,None];y3=y[1:,None]
    x1=x0+width*control[:,0,None];x2=x0+width*control[:,2,None]
    y1=control[:,1,None];y2=control[:,3,None]
    bx=u**3*x0+3*u*u*t*x1+3*u*t*t*x2+t**3*x3
    by=u**3*y0+3*u*u*t*y1+3*u*t*t*y2+t**3*y3
    return np.r_[bx.ravel(),x[-1]],np.r_[by.ravel(),y[-1]]

def tone_rgb(a,preset):
    y=a@LUMA
    x,curve=tone_knots(preset)
    target=np.interp(y,x,curve).astype(np.float32)
    strength=preset.get("tone_strength",1.)
    if strength!=1:target=np.maximum(0,y+(target-y)*strength)
    gain=np.divide(target,y,out=np.zeros_like(y),where=y>1e-7)
    return gamma(a*gain[...,None])

def color_features(rgb):
    # Neutral components and chroma interactions approximate color/vibrance
    # adjustments. Keep the correction conservative outside calibration data.
    l=rgb@LUMA;r,g,b=np.moveaxis(rgb,-1,0)
    cr=r-l;cg=g-l;cb=b-l
    return np.stack([np.ones_like(l),l,l*l,cr,cg,cb,cr*l,cg*l,cb*l,
                     cr*cr,cg*cg,cb*cb,cr*cb],axis=-1)

def live_light(rgb,params):
    """Optional portable adjustments relative to the learned baseline.
    Values are user-controlled offsets, not Luminar slider units.
    """
    lin=np.where(rgb<=.04045,rgb/12.92,((rgb+.055)/1.055)**2.4)
    lin*=2**params["exposure"]
    lin*=np.array([2**(params["warmth"]*.45),2**(-params["tint"]*.35),2**(-params["warmth"]*.45)],np.float32)
    lum=lin@LUMA
    x=np.clip(lum,0,1)
    shadow=(1-x)**3;highlight=x*x
    target=lum*2**(params["shadows"]*shadow+params["highlights"]*highlight)
    target=.18*np.maximum(target/.18,1e-7)**(1+params["contrast"])
    gain=np.divide(target,lum,out=np.zeros_like(lum),where=lum>1e-7)
    return gamma(lin*gain[...,None])

def hdr_pixels(a,styled,strength=1., options=None):
    lin=np.where(styled<=.04045,styled/12.92,((styled+.055)/1.055)**2.4)
    o=options or {}; cap=o.get("headroom",4.)
    lum=lin@LUMA;scene=(a*o.get("scene_scale",4.))@LUMA
    weight=np.clip((scene-o.get("threshold",.65))/o.get("transition",.35),0,1)
    weight=weight*weight*(3-2*weight)
    target=lum+strength*weight*np.maximum(scene-lum,0)
    boost=np.clip(target/np.maximum(lum,1e-5),1,cap)
    rgba=np.ones((*lin.shape[:2],4),dtype="<f2")
    rgba[:,:,:3]=np.clip(lin*boost[:,:,None],0,cap)
    return rgba,float(rgba[:,:,:3].max())

def apply_block(a,preset):
    b=tone_rgb(a,preset)
    residual=color_features(b)@np.asarray(preset["color_coefficients"],dtype=np.float32)
    limit=preset.get("residual_limit",.18)
    result=np.clip(b+np.clip(residual*preset.get("color_strength",1.),-limit,limit),0,1)
    if "chroma_refinement" in preset:
        from refine_raw_style_chroma import correct
        result=correct(result,preset["chroma_refinement"])
    if "live_light" in preset:
        result=live_light(result,preset["live_light"])
    if "slider_approximation" in preset:
        from benchmark_manual_slider_look import color
        result=color(result,preset["slider_approximation"])
    if "hue_adjustments" in preset:
        result=adjust_hues(result,preset["hue_adjustments"])
    return result

def adjust_hues(rgb,p):
    from refine_raw_style_chroma import to_oklab,from_oklab
    sat=np.asarray(p["saturation"],np.float32); light=np.asarray(p["luminance"],np.float32)
    shift=np.asarray(p["shift"],np.float32)
    if not (np.any(sat) or np.any(light) or np.any(shift)):return rgb
    lab=to_oklab(rgb); c=np.hypot(lab[...,1],lab[...,2])
    angle=np.arctan2(lab[...,2],lab[...,1])
    pos=np.mod(angle,2*np.pi)*len(sat)/(2*np.pi)
    n=np.floor(pos).astype(np.int32)%len(sat);f=pos-np.floor(pos);n2=(n+1)%len(sat)
    gate=np.clip(c/.035,0,1)
    def interpolate(values):return values[n]*(1-f)+values[n2]*f
    c*=np.maximum(0,1+gate*interpolate(sat))
    lab[...,0]=np.clip(lab[...,0]+gate*interpolate(light),0,1)
    angle+=gate*interpolate(shift)*np.pi/180
    lab[...,1]=c*np.cos(angle);lab[...,2]=c*np.sin(angle)
    return from_oklab(lab).astype(np.float32)

def detail_rgb(rgb,p):
    strength=p.get("sharpen",0.)
    smoothing=p.get("smooth",0.)
    if not (strength or smoothing): return rgb
    pad=np.pad(rgb,((1,1),(1,1),(0,0)),mode="edge")
    blurred=(pad[:-2,1:-1]+pad[2:,1:-1]+pad[1:-1,:-2]+pad[1:-1,2:]+rgb*4)/8
    return np.clip(rgb+(strength-smoothing)*(rgb-blurred),0,1)

HEIC_PRESETS=("ultrafast","superfast","veryfast","faster","fast","medium","slow","slower","veryslow","placebo")
HEIC_TUNES=("psnr","ssim","grain","fastdecode")

def jpeg_options(options):
    return {"subsampling":int(options.get("jpeg_subsampling",2)),
            "optimize":bool(options.get("jpeg_optimize",True)),
            "progressive":bool(options.get("jpeg_progressive",False))}

def heic_options(options):
    preset=options.get("heic_preset","fast")
    tune=options.get("heic_tune","ssim")
    if preset not in HEIC_PRESETS or tune not in HEIC_TUNES:raise ValueError("Invalid x265 preset or tune")
    params={"preset":preset,"tune":tune,"x265:pools":"1","x265:frame-threads":"1"}
    if options.get("heic_tu_depth") is not None:
        depth=int(options["heic_tu_depth"])
        if not 1<=depth<=4:raise ValueError("TU intra depth must be 1–4")
        params["tu-intra-depth"]=str(depth)
    if options.get("heic_complexity") is not None:
        complexity=int(options["heic_complexity"])
        if not 0<=complexity<=100:raise ValueError("Complexity must be 0–100")
        params["complexity"]=str(complexity)
    if options.get("heic_lossless",False):params["lossless"]="true"
    chroma=options.get("heic_chroma","420")
    if chroma not in ("420","422","444"):raise ValueError("Invalid HEIC chroma")
    return {"enc_params":params,"chroma":chroma,
            "color_primaries":1,"transfer_characteristic":13,"matrix_coefficients":1,"full_range_flag":1}

def gainmap_options(preset):
    o=preset.get("hdr_options",{})
    args=["-s",str(int(o.get("map_scale",4))),"-Q",str(int(o.get("map_quality",85))),
          "-G",str(o.get("map_gamma",1.)),"-M",str(int(o.get("multi_channel",0))),
          "-D",str(int(o.get("encoder_preset",1))),"-L",str(o.get("display_nits",812))]
    limits=[o.get("min_content_boost"),o.get("max_content_boost")]
    if any(v is not None and (not math.isfinite(v) or v<=0) for v in limits) or (all(v is not None for v in limits) and limits[0]>limits[1]):
        raise ValueError("Content boost recommendations must be positive and min ≤ max")
    for flag,value in zip(("-k","-K"),limits):
        if value is not None:args.extend([flag,str(value)])
    return args

def calibrate(raw_path,edited_path):
    raw=raw_crop(raw_path)
    with Image.open(edited_path) as i:
        edit=i.convert("RGB")
    h,w,_=raw.shape
    if edit.size!=(w,h):raise ValueError("reference pair requires identical crop")
    align=alignment(raw,edit)
    if max(abs(align["shift_x"]),abs(align["shift_y"]))>1 or align["edge_correlation"]<.75:
        raise ValueError("RAW/JPEG alignment check failed")
    a=raw[::6,::6].astype(np.float32)/65535
    b=np.asarray(edit)[::6,::6].astype(np.float32)/255
    y=(a@LUMA).ravel()
    linear_b=np.where(b<=.04045,b/12.92,((b+.055)/1.055)**2.4)
    z=(linear_b@LUMA).ravel()
    # Piecewise tone curve, robust conditional medians. Monotonicity
    # prevents reverse contrast; constant extrapolation avoids overexposure.
    edges=np.unique(np.r_[0,np.geomspace(.0001,1,65)])
    xs=[0.];ys=[0.]
    for lo,hi in zip(edges[:-1],edges[1:]):
        mask=(y>=lo)&(y<hi)
        if mask.sum()>=32:
            xs.append(float(np.median(y[mask])));ys.append(float(np.median(z[mask])))
    xs.append(1.);ys.append(max(ys[-1],.98))
    ys=np.maximum.accumulate(np.clip(ys,0,1)).tolist()
    preset=dict(tone_in=xs,tone_out=ys,alignment=align)
    base=tone_rgb(a,preset)
    X=color_features(base).reshape(-1,13).astype(np.float64)
    Y=(b-base).reshape(-1,3).astype(np.float64)
    # Fitting/holdout split; robust ridge fit to suppress JPEG noise and
    # local effects from calibration. No spatial coordinates used.
    train=np.arange(len(X))%5!=0
    A=X[train];B=Y[train];weights=np.ones(len(A))
    reg=np.diag([50,100,150,25,25,25,100,100,100,200,200,200,200])
    for _ in range(3):
        coef=np.linalg.solve(A.T@(weights[:,None]*A)+reg,A.T@(weights[:,None]*B))
        err=np.linalg.norm(A@coef-B,axis=1)
        weights=np.minimum(1,.055/np.maximum(err,1e-6))
    preset["color_coefficients"]=coef.tolist()
    pred=apply_block(a,preset)
    mse=float(np.mean((pred.reshape(-1,3)[~train]-b.reshape(-1,3)[~train])**2))
    preset["reference_holdout_psnr_db"]=-10*math.log10(mse)
    return preset

def fit_photo_dimensions(w,h,long_edge=3840,options=None):
    options=options or {}
    box_w=int(options.get("target_width",long_edge))
    box_h=int(options.get("target_height",long_edge))
    if min(box_w,box_h)<2:raise ValueError("Output dimensions must be at least two pixels")
    scale=min(1.,box_w/w,box_h/h)
    # Even dimensions required by codec; respect target box and no upscale.
    def even(v,cap):return max(2,min(2*round(v/2),cap//2*2))
    return even(w*scale,min(w,box_w)),even(h*scale,min(h,box_h))

def encode(source,preset,out,codec,jpeg_quality=40,long_edge=3840,selected=None):
    out.mkdir(parents=True,exist_ok=False)
    # Standalone benchmark still exports every format; Photo Lab requests only its selected path.
    need_hdr=selected is None or selected in ("jpeg_hdr","heic_adaptive","heic_pq")
    need_jpeg=need_hdr or selected=="jpeg_sdr"
    need_heic=selected is None or selected=="heic_sdr"
    before=source.stat()
    t=time.monotonic()
    raw=raw_crop(source,preset.get("raw_options"));h,w,_=raw.shape
    nw,nh=fit_photo_dimensions(w,h,long_edge,preset.get("export_options"))
    if (nw,nh)!=(w,h):
        ppm=f"P6\n{w} {h}\n65535\n".encode()+raw.astype(">u2").tobytes()
        pixels=subprocess.check_output(["magick","-limit","thread","1","ppm:-",
            "-filter","Lanczos","-resize",f"{nw}x{nh}!","-depth","16","-endian","MSB","rgb:-"],
            input=ppm,timeout=300)
        raw=np.frombuffer(pixels,dtype=">u2").reshape(nh,nw,3)
        del ppm,pixels
        h,w=nh,nw
    if w%2 or h%2:raise ValueError("reference codec requires even image dimensions")
    sdr16=np.empty((h,w,3),dtype="<u2")
    with tempfile.TemporaryDirectory(prefix="hdr-",dir=out) as td:
        td=Path(td);hdr=td/"hdr.rgba16f";sdr=td/"sdr.rgba8";peak=0.
        with hdr.open("xb") as hf,sdr.open("xb") as sf:
            for y in range(0,h,128):
                end=min(h,y+128);lo=max(0,y-1);hi=min(h,end+1)
                extended=raw[lo:hi].astype(np.float32)/65535
                a=extended[y-lo:end-lo]
                styled=detail_rgb(apply_block(extended,preset),preset.get("detail_options",{}))[y-lo:end-lo]
                sdr16[y:y+128]=np.rint(styled*65535).astype("<u2")
                # Preserve the learned SDR hue and tone while selectively
                # adding RAW-derived highlight brightness, as in edited test.
                if need_hdr:
                    rgba,block_peak=hdr_pixels(a,styled,preset.get("hdr_strength",1.),preset.get("hdr_options"))
                    peak=max(peak,block_peak)
                    rgba.tofile(hf)
                    rgba8=np.full((*styled.shape[:2],4),255,dtype="u1")
                    rgba8[:,:,:3]=np.rint(styled*255).astype("u1")
                    rgba8.tofile(sf)
        del raw
        development=time.monotonic()-t
        reference=sdr16[::8,::8].astype(np.float32)
        rows=[]
        options=preset.get("export_options",{})
        heic_quality=int(options.get("heic_quality",40))
        if need_jpeg:
            jpg=out/f"STYLED-JPEG-Q{jpeg_quality}.jpg"
            t=time.monotonic()
            rgb8=((sdr16.astype(np.uint32)+128)//257).astype("u1")
            Image.fromarray(rgb8).save(jpg,quality=jpeg_quality,**jpeg_options(options),icc_profile=ICC)
            del rgb8
            copy_capture(source,jpg)
            rows.append(dict(format=f"JPEG Q{jpeg_quality}",bytes=jpg.stat().st_size,seconds=time.monotonic()-t,file=jpg.name))
            if not need_hdr:
                with Image.open(jpg) as image:
                    mse=np.mean((reference-np.asarray(image.convert("RGB"))[::8,::8].astype(np.float32)*257)**2)
                    rows[0]["sdr_psnr"]=10*math.log10(65535**2/max(float(mse),1e-12))
        if need_heic:
            depth=int(options.get("heic_bit_depth",10))
            if depth not in (8,10):raise ValueError("HEIC SDR bit depth must be 8 or 10")
            heic=out/f"STYLED-HEIC-{depth}bit-Q{heic_quality}.heic"
            t=time.monotonic()
            pillow_heif.options.SAVE_HDR_TO_12_BIT=False
            image=pillow_heif.from_bytes("RGB;16" if depth==10 else "RGB",(w,h),sdr16.tobytes() if depth==10 else ((sdr16.astype(np.uint32)+128)//257).astype("u1").tobytes())
            image.info["icc_profile"]=ICC
            image.save(heic,quality=heic_quality,**heic_options(options))
            del image,sdr16
            copy_capture(source,heic)
            d=pillow_heif.open_heif(heic,convert_hdr_to_8bit=False)
            assert d.info["bit_depth"]==depth and d.size==(w,h)
            arr=np.asarray(d)[::8,::8].astype(np.float32)
            if depth==8:arr*=257
            mse=np.mean((reference-arr)**2)
            rows.append(dict(format=f"HEIC {depth}-bit Q{heic_quality}",bytes=heic.stat().st_size,
                             seconds=time.monotonic()-t,sdr_psnr=10*math.log10(65535**2/max(float(mse),1e-12)),file=heic.name))
            del d,arr
        if need_hdr:
            output=out/f"STYLED-ULTRA-HDR-Q{jpeg_quality}.jpg"
            t=time.monotonic()
            subprocess.run([codec,"-m","0","-p",str(hdr),"-y",str(sdr),"-i",str(jpg),
                            "-w",str(w),"-h",str(h),"-a","4","-b","3","-t","0",
                            "-C","0","-c","0","-R","1",*gainmap_options(preset),"-z",str(output)],check=True,cwd=td)
            elapsed=time.monotonic()-t
            probe=subprocess.check_output([codec,"-m","1","-j",str(output),"-P"],text=True,cwd=td)
            assert "Ultra HDR Image: Yes" in probe
            (out/"gainmap-probe.txt").write_text(probe)
            with Image.open(jpg) as j, Image.open(output) as u:
                assert j.size==u.size==(w,h)
                a=np.asarray(j.convert("RGB"));b=np.asarray(u.convert("RGB"))
                assert np.array_equal(a,b)
                mse=np.mean((reference-a[::8,::8].astype(np.float32)*257)**2)
                rows[0]["sdr_psnr"]=10*math.log10(65535**2/max(float(mse),1e-12))
            decoded=td/"decoded.raw"
            subprocess.run([codec,"-m","1","-j",str(output),"-o","0","-O","4","-z",str(decoded)],check=True,cwd=td)
            assert decoded.stat().st_size==w*h*8
            arr=np.memmap(decoded,dtype="<f2",mode="r",shape=(h,w,4))
            sample=arr[::8,::8,:3].astype(np.float32)
            assert np.isfinite(sample).all()
            del arr
            rows.append(dict(format=f"Ultra HDR JPEG Q{jpeg_quality}",bytes=output.stat().st_size,seconds=elapsed,
                             decoded_peak_rgb=float(sample.max()),sdr_psnr=rows[0]["sdr_psnr"],file=output.name))
    after=source.stat()
    assert (before.st_size,before.st_mtime_ns)==(after.st_size,after.st_mtime_ns)
    result=dict(source=source.name,width=w,height=h,raw_bytes=before.st_size,
                development_seconds=development,hdr_input_peak=peak,results=rows)
    (out/"result.json").write_text(json.dumps(result,indent=2)+"\n")
    print(json.dumps(result),flush=True)

def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("--reference-raw",type=Path)
    p.add_argument("--reference-edit",type=Path)
    p.add_argument("--preset",type=Path,help="load previously fitted STYLE_PRESET.json")
    p.add_argument("--source",type=Path,nargs="+",required=True)
    p.add_argument("--out",type=Path,required=True)
    p.add_argument("--codec",type=Path,required=True)
    p.add_argument("--jpeg-quality",type=int,help="override preset JPEG quality (otherwise Q40)")
    p.add_argument("--long-edge",type=int,choices=(1920,3840,7680,20000),help="override preset size cap (otherwise 3840); 20000 = native for normal camera RAWs")
    a=p.parse_args()
    if a.jpeg_quality is not None and not 0<=a.jpeg_quality<=100:p.error("JPEG quality must be 0–100")
    if a.preset and (a.reference_raw or a.reference_edit):
        p.error("use either --preset or --reference-raw and --reference-edit")
    if not a.preset and not (a.reference_raw and a.reference_edit):
        p.error("provide a saved preset or both calibration inputs")
    out=a.out.resolve();out.mkdir(parents=True,exist_ok=False)
    preset=json.loads(a.preset.read_text()) if a.preset else calibrate(a.reference_raw.resolve(strict=True),a.reference_edit.resolve(strict=True))
    opts=dict(preset.get("export_options",{}))
    if a.long_edge is not None:
        opts.pop("target_width",None);opts.pop("target_height",None)
        opts["long_edge"]=a.long_edge
    if a.jpeg_quality is not None:opts["jpeg_quality"]=a.jpeg_quality
    quality=int(opts.get("jpeg_quality",40));edge=int(opts.get("long_edge",3840))
    preset["export_options"]=opts
    (out/"STYLE_PRESET.json").write_text(json.dumps(preset,indent=2)+"\n")
    print("Calibration holdout PSNR",preset.get("reference_holdout_psnr_db","not applicable"),flush=True)
    for source in a.source:
        encode(source.resolve(strict=True),preset,out/source.stem,str(a.codec.resolve(strict=True)),quality,edge)

if __name__=="__main__":main()
