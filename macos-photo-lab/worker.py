"""Persistent local RAW preview/export worker. JSON-lines protocol on stdin/stdout."""
import contextlib,json,os,sys,tempfile,time,traceback,shutil
from pathlib import Path
import numpy as np
from PIL import Image
ROOT=Path(__file__).resolve().parents[1]
sys.path.insert(0,str(ROOT/'scripts'))
from benchmark_learned_raw_style import raw_crop,apply_block,encode,LUMA,ICC,detail_rgb,gainmap_options,fit_photo_dimensions,jpeg_options,heic_options
from benchmark_manual_slider_look import color
import subprocess
import pillow_heif

base=json.loads((ROOT/'profiles/manual-look-v1-experimental.json').read_text())
codec=ROOT/'.deps/build/ultrahdr_app'
heic_codec=codec.parents[1]/'benchmark_hdr_heic'
raw=None; source=None; cache=None; raw_key=None; style_key=None; full_size=None
styled_cache=None; styled_key=None
def preset(settings,advanced=None):
    p=dict(base)
    p['name']='photo-lab-custom'
    p['slider_approximation']={'saturation_response':float(settings['saturation'])/.16,
                                'vibrance_response':float(settings['vibrance'])/.26}
    p['live_light']={k:float(settings[k]) for k in ('exposure','contrast','highlights','shadows','warmth','tint')}
    p['hdr_strength']=float(settings['hdr'])
    if advanced:
        if advanced.get("baseline_profile")=="default":
            p["tone_out"]=list(base["tone_in"])
            p["color_coefficients"]=[[0.,0.,0.]]*13
            p["name"]="photo-lab-default"
        # UI values are typed and bounded; validate exact baseline edits here too.
        if advanced.get("tone_in") is not None:
            x,y=advanced["tone_in"],advanced["tone_out"]
            if len(x)!=len(y) or len(x)<2 or not all(np.isfinite(x+y)) or not all(a<b for a,b in zip(x,x[1:])) or min(x)<0 or max(x)>1 or min(y)<0 or max(y)>1:
                raise ValueError("Tone inputs must strictly increase; all input/output values must be finite and in 0–1")
            p["tone_in"],p["tone_out"]=x,y
        if advanced.get("tone_bezier") is not None:
            b=np.asarray(advanced["tone_bezier"],dtype=float)
            if b.shape!=(len(p["tone_in"])-1,4) or not np.isfinite(b).all() or np.any(b<0) or np.any(b>1) or np.any(b[:,0]>=b[:,2]):
                raise ValueError("Bezier control handles must match segments and have increasing x fractions")
            p["tone_bezier"]=b.tolist()
        if advanced.get("coefficients") is not None:
            coef=np.asarray(advanced["coefficients"],dtype=float)
            if coef.shape!=(13,3) or not np.isfinite(coef).all() or np.max(np.abs(coef))>10:
                raise ValueError("RGB coefficients must be a finite 13 × 3 matrix within ±10")
            p["color_coefficients"]=coef.tolist()
        p["tone_strength"]=float(advanced.get("tone_strength",1))
        p["color_strength"]=float(advanced.get("color_strength",1))
        p["residual_limit"]=float(advanced.get("residual_limit",.18))
        p["raw_options"]=advanced.get("raw_options",{})
        p["hdr_options"]=advanced.get("hdr_options",{})
        p["hue_adjustments"]=advanced.get("hue_adjustments",{"saturation":[0]*12,"luminance":[0]*12,"shift":[0]*12})
        p["detail_options"]=advanced.get("detail_options",{})
        p["export_options"]=advanced.get("export_options",{})
        p["output_selection"]=advanced.get("output_selection","jpeg_hdr")
    return p

def save_profile(settings,advanced,destination,name):
    p=preset(settings,advanced)
    p["name"]=str(name)
    if "reference_holdout_psnr_db" in p:
        p["source_baseline_calibration_psnr_db"]=p.pop("reference_holdout_psnr_db")
    p["photo_lab_profile_version"]=1
    path=Path(destination)
    # Swift creates a unique profile directory; do not overwrite any preset.
    with path.open("x") as f:json.dump(p,f,indent=2);f.write("\n")
    return dict(path=str(path))

def load(path,options=None):

    global raw,source,cache,raw_key,style_key,full_size,styled_cache,styled_key
    source=Path(path).resolve(strict=True)
    options=options or {}
    a=raw_crop(source,options); h,w=a.shape[:2]
    full_size=(w,h)
    scale=min(1,1440/max(h,w)); nw=max(2,2*round(w*scale/2));nh=max(2,2*round(h*scale/2))
    raw=np.stack([np.asarray(Image.fromarray(a[:,:,i].astype(np.float32)).resize((nw,nh),Image.Resampling.LANCZOS)) for i in range(3)],axis=-1)
    raw=np.clip(raw/65535,0,1).astype(np.float32)
    cache=None;styled_cache=None
    raw_key=json.dumps(options,sort_keys=True); style_key=None;styled_key=None
    return dict(width=w,height=h,preview_width=nw,preview_height=nh,original_bytes=source.stat().st_size)

def preview(settings,td,advanced=None):
    from benchmark_learned_raw_style import live_light,hdr_pixels
    global cache,style_key,styled_cache,styled_key
    p=preset(settings,advanced)
    start=time.monotonic()
    options=p.get("raw_options",{})
    if json.dumps(options,sort_keys=True)!=raw_key:load(source,options)
    baseline={k:v for k,v in p.items() if k not in ("live_light","slider_approximation","hue_adjustments","detail_options","hdr_strength","hdr_options","export_options","output_selection","raw_options")}
    key=json.dumps(baseline,sort_keys=True)
    if style_key!=key:
        cache=apply_block(raw,baseline);style_key=key;styled_key=None
    edit_key=json.dumps({k:p.get(k) for k in ("live_light","slider_approximation","hue_adjustments","detail_options")},sort_keys=True)
    if styled_key!=edit_key:
        styled=color(live_light(cache,p['live_light']),p['slider_approximation'])
        if "hue_adjustments" in p:
            from benchmark_learned_raw_style import adjust_hues
            styled=adjust_hues(styled,p["hue_adjustments"])
        styled_cache=detail_rgb(styled,p.get("detail_options",{}));styled_key=edit_key
    styled=styled_cache
    ex=p.get("export_options",{})
    h,w=styled.shape[:2]
    fw,fh=full_size;tw,th=fit_photo_dimensions(fw,fh,int(ex.get("long_edge",3840)),ex)
    preview_raw=raw
    if tw<w or th<h:
        pw,ph=fit_photo_dimensions(w,h,options={"target_width":tw,"target_height":th})
        def shrink(image):
            return np.clip(np.stack([np.asarray(Image.fromarray(image[:,:,i].astype(np.float32)).resize((pw,ph),Image.Resampling.LANCZOS)) for i in range(3)],axis=-1),0,1).astype(np.float32)
        styled=shrink(styled);preview_raw=shrink(raw);h,w=styled.shape[:2]
    rgb=np.rint(styled*255).astype('u1')
    q=int(ex.get("jpeg_quality",40));hq=int(ex.get("heic_quality",40))
    selected=p.get("output_selection","jpeg_hdr")
    if selected not in {"jpeg_sdr","jpeg_hdr","heic_sdr","heic_adaptive","heic_pq"}:raise ValueError("Invalid output format")
    factor=tw*th/(w*h)
    import base64
    encode_start=time.monotonic()
    with tempfile.TemporaryDirectory(prefix="preview-",dir=td) as folder:
        folder=Path(folder);basejpg=folder/"base.jpg"
        chosen=None;fallback=False
        # The visible proxy is the actual selected codec and output quality.
        if selected=="heic_sdr":
            depth=int(ex.get("heic_bit_depth",10))
            if depth not in (8,10):raise ValueError("HEIC SDR bit depth must be 8 or 10")
            p16=np.rint(styled*65535).astype("<u2") if depth==10 else rgb
            pillow_heif.options.SAVE_HDR_TO_12_BIT=False
            image=pillow_heif.from_bytes("RGB;16" if depth==10 else "RGB",(w,h),p16.tobytes())
            image.info["icc_profile"]=ICC
            chosen=folder/"preview.heic"
            image.save(chosen,quality=hq,**heic_options(ex))
        else:
            Image.fromarray(rgb).save(basejpg,quality=q,**jpeg_options(ex),icc_profile=ICC)
            chosen=basejpg
            if selected!="jpeg_sdr":
                rgba=np.full((h,w,4),255,dtype="u1");rgba[:,:,:3]=rgb
                rgba.tofile(folder/"sdr.rgba8")
                hdr,peak=hdr_pixels(preview_raw,styled,p["hdr_strength"],p.get("hdr_options"))
                hdr.tofile(folder/"hdr.rgba16f")
                uhdr=folder/"preview.jpg"
                args=[str(codec),"-m","0","-p",str(folder/"hdr.rgba16f"),"-y",str(folder/"sdr.rgba8"),"-i",str(basejpg),
                    "-w",str(w),"-h",str(h),"-a","4","-b","3","-t","0","-C","0","-c","0","-R","1",*gainmap_options(p),"-z",str(uhdr)]
                subprocess.run(args,check=True,stdout=subprocess.DEVNULL,stderr=subprocess.PIPE,timeout=30)
                chosen=uhdr
                if selected.startswith("heic_"):
                    if peak>1.0:
                        rr=subprocess.run([str(heic_codec),str(uhdr),str(folder/"heic"),"--variant="+("adaptive" if selected=="heic_adaptive" else "pq"),str(hq)],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,timeout=30)
                        if rr.returncode==0:
                            chosen=folder/"heic"/(f"ADAPTIVE-HDR-Q{hq}.heic" if selected=="heic_adaptive" else f"PQ-HDR-10bit-Q{hq}.heic")
                        else:chosen=basejpg;fallback=True
                    else:chosen=basejpg;fallback=True
        image_bytes=chosen.read_bytes()
        encode_ms=round((time.monotonic()-encode_start)*1000)
        return dict(image=base64.b64encode(image_bytes).decode(),ms=round((time.monotonic()-start)*1000),encode_ms=encode_ms,
            sizes={} if fallback else {selected:round(len(image_bytes)*factor)},preview_format=selected if not fallback else "jpeg_sdr_fallback",
            original_bytes=source.stat().st_size,target_width=tw,target_height=th,proxy_bytes=len(image_bytes))

def render_selected(source,preset,out):
    # Keep only the selected derivative in a new output folder. All other
    # encoder intermediates live in a private temporary subdirectory.
    started=time.monotonic()
    source=Path(source);out=Path(out)
    ex=preset.get("export_options",{})
    q=int(ex.get("jpeg_quality",40));hq=int(ex.get("heic_quality",40));edge=int(ex.get("long_edge",3840))
    selected=preset.get("output_selection","jpeg_hdr")
    if selected not in {"jpeg_sdr","jpeg_hdr","heic_sdr","heic_adaptive","heic_pq"}:raise ValueError("Invalid output format")
    out.mkdir(parents=True,exist_ok=False)
    with tempfile.TemporaryDirectory(prefix="encoder-",dir=out) as tmp:
        tmp=Path(tmp);render=tmp/"render"
        with contextlib.redirect_stdout(sys.stderr):
            encode(source,preset,render,str(codec),q,edge,selected=selected)
            jpg=render/f"STYLED-ULTRA-HDR-Q{q}.jpg"
            if selected.startswith("heic_") and selected!="heic_sdr":
                subprocess.run([str(heic_codec),str(jpg),str(tmp/"heic"),"--variant="+("adaptive" if selected=="heic_adaptive" else "pq"),str(hq)],check=True,stdout=sys.stderr,stderr=sys.stderr)
            choices={"jpeg_sdr":render/f"STYLED-JPEG-Q{q}.jpg","jpeg_hdr":jpg,
                     "heic_sdr":render/f"STYLED-HEIC-{int(ex.get('heic_bit_depth',10))}bit-Q{hq}.heic",
                     "heic_adaptive":tmp/"heic"/f"ADAPTIVE-HDR-Q{hq}.heic",
                     "heic_pq":tmp/"heic"/f"PQ-HDR-10bit-Q{hq}.heic"}
            choice=choices[selected];final=out/choice.name
            shutil.move(choice,final)
            result=json.loads((render/"result.json").read_text())
            if selected in ("heic_adaptive","heic_pq"):
                apple=json.loads((tmp/"heic"/"result.json").read_text())
                result["apple_heic"]=apple["results"][0]
            result["selected_format"]=selected;result["selected_file"]=final.name;result["selected_bytes"]=final.stat().st_size
    (out/"PHOTO_LAB_PRESET.json").write_text(json.dumps(preset,indent=2)+"\n")
    result["export_ms"]=round((time.monotonic()-started)*1000)
    (out/"result.json").write_text(json.dumps(result,indent=2)+"\n")
    return dict(folder=str(out),file=str(final),sizes={selected:final.stat().st_size},export_ms=result["export_ms"],development_ms=round(result["development_seconds"]*1000),
                original_bytes=source.stat().st_size,target_width=result["width"],target_height=result["height"])

def export(settings,destination,advanced=None,path=None):
    selected_source=Path(path).resolve(strict=True) if path else source
    if selected_source is None:raise ValueError("Open a RAW photo first")
    p=preset(settings,advanced);parent=Path(destination).resolve(strict=True)
    name=time.strftime("%Y%m%d-%H%M%S")+"-"+selected_source.stem+"-PhotoLab"
    out=parent/name;idx=1
    while out.exists():out=parent/(name+"-"+str(idx));idx+=1
    return render_selected(selected_source,p,out)

def main():
    if os.environ.get("SS_PHOTO_LAB_WORKER_ROLE")=="background":
        try:os.nice(5)
        except OSError:pass
    with tempfile.TemporaryDirectory(prefix='ss-photo-lab-') as tmp:
        td=Path(tmp)
        for line in sys.stdin:
            try:
                q=json.loads(line); op=q['op']
                if op=='load':r=load(q['path'],q.get('advanced',{}).get('raw_options'))
                elif op=='preview':
                    if raw is None:raise ValueError('Open a RAW photo first')
                    r=preview(q['settings'],td,q.get('advanced'))
                elif op=='export':r=export(q['settings'],q['destination'],q.get('advanced'),q.get('path'))
                elif op=='save_profile':r=save_profile(q['settings'],q.get('advanced'),q['destination'],q['name'])
                else:raise ValueError('Unknown operation')
                print(json.dumps({'ok':True,**r}),flush=True)
            except Exception as e:
                traceback.print_exc(file=sys.stderr)
                print(json.dumps({'ok':False,'error':str(e)}),flush=True)
if __name__=='__main__':main()
