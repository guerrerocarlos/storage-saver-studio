#!/usr/bin/env python3
"""Keep a manually edited SDR JPEG as base, add a RAW-derived HDR highlight gain map."""
import argparse
import json
import os
from pathlib import Path
import subprocess
import tempfile
import time

os.environ.setdefault("OMP_NUM_THREADS","1")
import numpy as np
import rawpy
from PIL import Image,ImageCms
from benchmark_p3_hdr_heic import copy_capture

LUMA=np.array([0.2126,0.7152,0.0722],np.float32)

def linearize(rgb):
    v=rgb.astype(np.float32)/255
    return np.where(v<=0.04045,v/12.92,((v+0.055)/1.055)**2.4)

def edge_preview(im,size):
    a=np.asarray(im.convert("L").resize(size,Image.Resampling.LANCZOS),dtype=np.float32)
    dy,dx=np.gradient(a)
    return np.hypot(dx,dy)

def alignment(raw,edited):
    size=(max(1,edited.width//8),max(1,edited.height//8))
    # Positive monotonic preview of linear RAW (not a new SDR base).
    preview=Image.fromarray(np.rint(np.sqrt(raw[::2,::2].astype(np.float32)/65535)*255).astype("u1"))
    x=edge_preview(preview,size);y=edge_preview(edited,size)
    h,w=x.shape;win=np.outer(np.hanning(h),np.hanning(w))
    f=np.fft.fft2((x-x.mean())*win);g=np.fft.fft2((y-y.mean())*win)
    r=f*g.conj();r/=np.maximum(1e-8,abs(r));c=np.fft.ifft2(r).real
    i,j=np.unravel_index(c.argmax(),c.shape)
    i=int(i if i<h/2 else i-h);j=int(j if j<w/2 else j-w)
    return dict(preview_size=size,shift_x=j,shift_y=i,phase_peak=float(c.max()),
                edge_correlation=float(np.corrcoef(x.ravel(),y.ravel())[0,1]))

def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("--source",type=Path,required=True)
    p.add_argument("--edited",type=Path,required=True)
    p.add_argument("--out",type=Path,required=True)
    p.add_argument("--codec",type=Path,required=True)
    a=p.parse_args()
    source=a.source.resolve(strict=True);edited=a.edited.resolve(strict=True)
    before=[(x.stat().st_size,x.stat().st_mtime_ns) for x in (source,edited)]
    out=a.out.resolve();out.mkdir(parents=True,exist_ok=False)
    codec=str(a.codec.resolve(strict=True))
    with Image.open(edited) as im:
        if im.format!="JPEG" or im.getexif().get(274,1)!=1:
            raise ValueError("Expected orientation-normalized sRGB JPEG")
        icc=im.info.get("icc_profile")
        if icc:
            import io
            profile=ImageCms.getProfileDescription(ImageCms.ImageCmsProfile(io.BytesIO(icc)))
            if "srgb" not in profile.lower():raise ValueError("sRGB base required")
        rgb=im.convert("RGB")
    w,h=rgb.size
    with rawpy.imread(str(source)) as r:
        s=r.sizes
        if s.flip!=0:raise ValueError("This experiment supports unrotated RAWs only")
        raw=r.postprocess(use_camera_wb=True,output_color=rawpy.ColorSpace.sRGB,
                          gamma=(1,1),no_auto_bright=True,output_bps=16,
                          highlight_mode=rawpy.HighlightMode.Blend)
    x=s.crop_left_margin-s.left_margin;y=s.crop_top_margin-s.top_margin
    raw=raw[y:y+s.crop_height,x:x+s.crop_width]
    if raw.shape!=(h,w,3):raise ValueError("RAW active crop and edited JPEG differ in size")
    align=alignment(raw,rgb)
    print("ALIGNMENT",json.dumps(align),flush=True)
    if max(abs(align["shift_x"]),abs(align["shift_y"]))>1 or align["edge_correlation"]<0.75:
        raise ValueError("Photo alignment not sufficiently verified for this experiment")
    # The manual edit is the SDR anchor. Derive brightness lift in highlights
    # from the earlier preferred 4× linear RAW rendering; leave shadows alone.
    with tempfile.TemporaryDirectory(prefix="edited-hdr-",dir=out) as td:
        td=Path(td);hdr=td/"hdr.rgba16f";rows=[]
        sample_luma=[];sample_boost=[]
        with hdr.open("xb") as f:
            for y in range(0,h,128):
                n=min(128,h-y)
                base=linearize(np.asarray(rgb.crop((0,y,w,y+n))))
                sdr_luma=base@LUMA
                scene_luma=(raw[y:y+n].astype(np.float32)/65535*4)@LUMA
                weight=np.clip((scene_luma-.65)/.35,0,1)
                weight=weight*weight*(3-2*weight)
                desired=sdr_luma+weight*np.maximum(scene_luma-sdr_luma,0)
                boost=np.clip(desired/np.maximum(sdr_luma,1e-5),1,4)
                hdr_rgb=np.clip(base*boost[:,:,None],0,4)
                rgba=np.ones((n,w,4),dtype="<f2");rgba[:,:,:3]=hdr_rgb
                rgba.tofile(f)
                sample_luma.append((hdr_rgb[::8,::8]@LUMA).ravel())
                sample_boost.append(boost[::8,::8].ravel())
        del raw
        hdr_luma=np.concatenate(sample_luma);boosts=np.concatenate(sample_boost)
        exposure=dict(sampled_peak_luma=float(hdr_luma.max()),
                      sampled_fraction_above_white=float(np.mean(hdr_luma>1)),
                      sampled_max_gain=float(boosts.max()))
        assert exposure["sampled_peak_luma"]>1
        # Original base is used as-is, no JPEG re-encode. Additional Q40
        # derivative shows what a smaller edited-base storage saver looks like.
        compact=out/"EDITED-BASE-Q40.jpg"
        rgb.save(compact,quality=40,subsampling=2,optimize=True,
                 icc_profile=icc or ImageCms.ImageCmsProfile(ImageCms.createProfile("sRGB")).tobytes())
        copy_capture(edited,compact)
        for label,base in (("ORIGINAL-EDIT",edited),("EDIT-Q40",compact)):
            target=out/f"ULTRA-HDR-{label}.jpg"
            t=time.monotonic()
            subprocess.run([codec,"-m","0","-p",str(hdr),"-i",str(base),
                            "-w",str(w),"-h",str(h),"-a","4","-t","0","-C","0","-c","0",
                            "-R","1","-s","4","-Q","85","-M","0","-D","1","-L","812",
                            "-z",str(target)],check=True,cwd=td)
            encode=time.monotonic()-t
            probe=subprocess.check_output([codec,"-m","1","-j",str(target),"-P"],text=True,cwd=td)
            assert "Ultra HDR Image: Yes" in probe
            (out/f"{label}-gainmap-probe.txt").write_text(probe)
            with Image.open(base) as a_im,Image.open(target) as b_im:
                assert a_im.size==b_im.size==(w,h)
                # Verify complete decoded SDR pixel identity.
                assert np.array_equal(np.asarray(a_im.convert("RGB")),np.asarray(b_im.convert("RGB")))
            decoded=td/"decoded.rgba16f"
            subprocess.run([codec,"-m","1","-j",str(target),"-o","0","-O","4","-z",str(decoded)],check=True,cwd=td)
            assert decoded.stat().st_size==w*h*8
            data=np.memmap(decoded,dtype="<f2",mode="r",shape=(h,w,4))
            sample=data[::8,::8,:3].astype(np.float32)
            assert np.isfinite(sample).all() and sample.max()>1
            row=dict(label=label,bytes=target.stat().st_size,base_bytes=base.stat().st_size,
                     encode_seconds=encode,sdr_pixels_identical=True,hdr_peak_rgb=float(sample.max()),file=target.name)
            rows.append(row);del data
            print(json.dumps(row),flush=True)
    assert before==[(x.stat().st_size,x.stat().st_mtime_ns) for x in (source,edited)]
    (out/"result.json").write_text(json.dumps(dict(alignment=align,exposure=exposure,results=rows),indent=2)+"\n")

if __name__=="__main__":main()
