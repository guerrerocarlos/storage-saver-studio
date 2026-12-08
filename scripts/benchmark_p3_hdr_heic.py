#!/usr/bin/env python3
"""Controlled P3 SDR HEIC / Ultra HDR comparison with shared RAW development."""
import argparse
import json
import math
import os
from pathlib import Path
import subprocess
import tempfile
import time

os.environ.setdefault("OMP_NUM_THREADS", "1")
import numpy as np
import rawpy
import pillow_heif
from PIL import Image

P3_ICC = Path("/System/Library/ColorSync/Profiles/Display P3.icc")
P3_LUMA = np.array([0.22897456, 0.69173852, 0.07928691], np.float32)


def copy_capture(source, target):
    subprocess.run([
        "exiftool", "-overwrite_original", "-TagsFromFile", str(source),
        "-DateTimeOriginal", "-SubSecTimeOriginal", "-CreateDate",
        "-SubSecTimeDigitized", "-Make", "-Model", "-LensModel", "-FocalLength",
        "-FNumber", "-ExposureTime", "-ISO", "-ExposureCompensation",
        "-GPS:all", "-Artist", "-Copyright", "-Orientation#=1", str(target)
    ], check=True, capture_output=True, timeout=120)


def srgb_encode(linear):
    return np.where(linear <= 0.0031308, 12.92*linear,
                    1.055*np.power(linear, 1/2.4)-0.055)


def psnr(reference, decoded):
    mse = float(np.mean((reference-decoded)**2))
    return None if mse == 0 else 10*math.log10(65535**2/mse)


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--source", type=Path, required=True)
    p.add_argument("--out", type=Path, required=True)
    p.add_argument("--codec", type=Path, required=True)
    a = p.parse_args()
    source = a.source.resolve(strict=True)
    before = source.stat()
    out = a.out.resolve()
    out.mkdir(parents=True, exist_ok=False)
    codec = str(a.codec.resolve(strict=True))
    icc = P3_ICC.read_bytes()
    t = time.monotonic()
    with rawpy.imread(str(source)) as raw:
        linear = raw.postprocess(use_camera_wb=True, output_color=rawpy.ColorSpace.P3D65,
                                 gamma=(1,1), no_auto_bright=True, output_bps=16,
                                 highlight_mode=rawpy.HighlightMode.Blend)
    h,w,_ = linear.shape
    assert w%2==0 and h%2==0 and linear.dtype==np.uint16
    # No measured neutral/white card in this scene: use explicitly declared
    # 95th percentile luminance as an experimental diffuse-white proxy.
    sample=linear[::8,::8].astype(np.float32)/65535
    luma=sample@P3_LUMA
    white=float(np.percentile(luma,95))
    if white <= 0: raise ValueError("invalid white proxy")
    scale=1/white
    hdr_sample=np.clip(sample*scale,0,4)
    luma_sample=hdr_sample@P3_LUMA
    exposure=dict(white_proxy_linear=white,exposure_scale=scale,
                  luminance_p50=float(np.percentile(luma_sample,50)),
                  luminance_p95=float(np.percentile(luma_sample,95)),
                  luminance_p99=float(np.percentile(luma_sample,99)),
                  max_rgb=float(hdr_sample.max()),
                  fraction_above_white=float(np.mean(luma_sample>1)),
                  fraction_clipped_to_headroom=float(np.mean((sample*scale).max(axis=2)>4)))
    print("HDR INPUT",json.dumps(exposure),flush=True)
    assert hdr_sample.max()>1
    sdr16=np.empty((h,w,3),dtype="<u2")
    with tempfile.TemporaryDirectory(prefix="p3-hdr-",dir=out) as td:
        td=Path(td); hdr_path=td/"hdr.rgba16f"; sdr_path=td/"sdr.rgba8"
        with hdr_path.open("xb") as hdr_f,sdr_path.open("xb") as sdr_f:
            for y in range(0,h,128):
                block=np.clip(linear[y:y+128].astype(np.float32)*scale/65535,0,4)
                luminance=block@P3_LUMA
                # Smooth shoulder above 0.65; keep lower luminance linear.
                knee=0.65
                shoulder=np.where(luminance<=knee,luminance,
                    knee+(1-knee)*(-np.expm1(-np.maximum(luminance-knee,0)/(1-knee))))
                norm=np.divide(shoulder,luminance,out=np.ones_like(luminance),where=luminance>0)
                display=np.clip(block*norm[:,:,None],0,1)
                encoded=np.clip(srgb_encode(display),0,1)
                sdr16[y:y+128]=np.rint(encoded*65535).astype("<u2")
                rgba=np.ones((*block.shape[:2],4),dtype="<f2")
                rgba[:,:,:3]=block
                rgba.tofile(hdr_f)
                rgba8=np.full((*block.shape[:2],4),255,dtype="u1")
                rgba8[:,:,:3]=np.rint(encoded*255).astype("u1")
                rgba8.tofile(sdr_f)
        del linear
        # Verify the actual serialized HDR buffer before compression.
        raw=np.memmap(hdr_path,dtype="<f2",mode="r",shape=(h,w,4))
        probe=raw[::8,::8,:3].astype(np.float32)
        assert np.isfinite(probe).all() and 1<float(probe.max())<=4
        exposure["buffer_sample_peak"]=float(probe.max())
        del raw
        development=time.monotonic()-t
        ref=sdr16[::8,::8].astype(np.float32)
        base=out/"P3-SDR-BASE-Q85.jpg"
        rgb8=((sdr16.astype(np.uint32)+128)//257).astype(np.uint8)
        Image.fromarray(rgb8).save(base,quality=85,subsampling=2,optimize=True,icc_profile=icc)
        del rgb8
        copy_capture(source,base)
        target=out/"P3-ULTRA-HDR-Q85.jpg"
        t=time.monotonic()
        subprocess.run([codec,"-m","0","-p",str(hdr_path),"-y",str(sdr_path),
                        "-i",str(base),"-w",str(w),"-h",str(h),"-a","4","-b","3",
                        "-t","0","-C","1","-c","1","-R","1","-q","85",
                        "-s","4","-Q","85","-M","0","-D","1","-L","812",
                        "-z",str(target)],check=True,cwd=td)
        elapsed=time.monotonic()-t
        hdr_probe=subprocess.check_output([codec,"-m","1","-j",str(target),"-P"],text=True,stderr=subprocess.STDOUT,cwd=td)
        assert "Ultra HDR Image: Yes" in hdr_probe
        (out/"gainmap-probe.txt").write_text(hdr_probe)
        with Image.open(target) as im:
            assert im.size==(w,h)
            sdr_psnr=psnr(ref,np.asarray(im.convert("RGB"))[::8,::8].astype(np.float32)*257)
        hdr_dec=td/"decoded.rgba16f"
        subprocess.run([codec,"-m","1","-j",str(target),"-o","0","-O","4","-z",str(hdr_dec)],check=True,cwd=td)
        assert hdr_dec.stat().st_size==w*h*8
        hdr=np.memmap(hdr_dec,dtype="<f2",mode="r",shape=(h,w,4))
        decoded=hdr[::8,::8,:3].astype(np.float32)
        assert np.isfinite(decoded).all() and decoded.max()>1
        rows=[dict(format="Ultra HDR JPEG Q85",bytes=target.stat().st_size,encode_seconds=elapsed,
                   sdr_psnr=sdr_psnr,hdr_decoded_peak=float(decoded.max()),
                   file=target.name)]
        del hdr
        data=sdr16.tobytes();del sdr16
        pillow_heif.options.SAVE_HDR_TO_12_BIT=False
        for q in (60,70):
            t=time.monotonic()
            heic=out/f"P3-HEIC-10bit-Q{q}-medium.heic"
            image=pillow_heif.from_bytes("RGB;16",(w,h),data)
            image.info["icc_profile"]=icc
            image.save(heic,quality=q,chroma="420",
                       enc_params={"preset":"medium","x265:pools":"1","x265:frame-threads":"1"},
                       color_primaries=12,transfer_characteristic=13,matrix_coefficients=1,
                       full_range_flag=1)
            elapsed=time.monotonic()-t
            del image
            copy_capture(source,heic)
            d=pillow_heif.open_heif(heic,convert_hdr_to_8bit=False)
            assert d.size==(w,h) and d.info["bit_depth"]==10
            a=np.asarray(d)[::8,::8].astype(np.float32)
            rows.append(dict(format=f"HEIC 10-bit Q{q} medium",bytes=heic.stat().st_size,
                             encode_seconds=elapsed,sdr_psnr=psnr(ref,a),file=heic.name))
            del d
            print(rows[-1],flush=True)
    after=source.stat()
    assert (before.st_mtime_ns,before.st_size)==(after.st_mtime_ns,after.st_size)
    result=dict(width=w,height=h,development_seconds=development,exposure=exposure,
                results=rows,base_bytes=base.stat().st_size)
    (out/"result.json").write_text(json.dumps(result,indent=2)+"\n")
    print(json.dumps(result,indent=2),flush=True)


if __name__=="__main__":
    main()
