#!/usr/bin/env python3
"""Experiment: develop one RAW as scene-linear HDR and encode gain-map JPEG."""
import argparse
import json
import os
from pathlib import Path
import subprocess
import tempfile
import time

os.environ.setdefault("OMP_NUM_THREADS", "1")
import numpy as np
import rawpy
from PIL import Image


def run():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--source", type=Path, required=True)
    p.add_argument("--out", type=Path, required=True)
    p.add_argument("--codec", type=Path, required=True, help="Google libultrahdr ultrahdr_app")
    p.add_argument("--headroom", type=float, default=4.0)
    p.add_argument("--qualities", nargs="+", type=int, default=(85, 40))
    a = p.parse_args()
    if not 1 < a.headroom <= 16 or any(not 0 <= q <= 100 for q in a.qualities):
        p.error("headroom must be >1 and <=16; quality 0–100")
    source = a.source.resolve(strict=True)
    before = source.stat()
    out = a.out.resolve()
    out.mkdir(parents=True, exist_ok=False)
    codec = str(a.codec.resolve(strict=True))
    start = time.monotonic()
    # No SDR-gamma clipping or automatic exposure normalization. The artistic
    # HDR exposure is selected explicitly, not assumed to be camera mastering.
    with rawpy.imread(str(source)) as raw:
        linear = raw.postprocess(use_camera_wb=True, output_color=rawpy.ColorSpace.sRGB,
                                 gamma=(1, 1), no_auto_bright=True, output_bps=16,
                                 highlight_mode=rawpy.HighlightMode.Blend)
    h, w, _ = linear.shape
    if w % 2 or h % 2:
        raise ValueError("reference codec requires even dimensions for this test")
    decode_seconds = time.monotonic() - start
    sample = linear[::8, ::8].astype(np.float32)*a.headroom/65535
    rows = []
    with tempfile.TemporaryDirectory(prefix="uhdr-", dir=out) as td:
        rawfile = Path(td)/"hdr-rgba-half.raw"
        rgba = np.empty((h,w,4), dtype="<f2")
        rgba[:,:,3] = 1.0
        for y in range(0,h,128):
            rgba[y:y+128,:,:3] = linear[y:y+128].astype(np.float32)*a.headroom/65535
        rgba.tofile(rawfile)
        del rgba, linear
        for q in a.qualities:
            target = out/f"ULTRA-HDR-Q{q}.jpg"
            t = time.monotonic()
            subprocess.run([codec,"-m","0","-p",str(rawfile),"-w",str(w),"-h",str(h),
                            "-a","4","-t","0","-C","0","-R","1","-q",str(q),
                            "-s","4","-Q","85","-M","1","-D","1",
                            "-L",str(round(203*a.headroom)),"-z",str(target)],
                           check=True,cwd=td)
            encode_seconds=time.monotonic()-t
            probe=subprocess.check_output([codec,"-m","1","-j",str(target),"-P"],
                                           stderr=subprocess.STDOUT,text=True,cwd=td)
            if "Ultra HDR Image: Yes" not in probe:
                raise ValueError("reference codec did not recognize Ultra HDR image")
            (out/f"Q{q}-gainmap-probe.txt").write_text(probe)
            print(probe,flush=True)
            # Legacy SDR read and full HDR read must both successfully decode.
            with Image.open(target) as im:
                im.load()
                assert im.size==(w,h) and im.format in ("JPEG","MPO")
            decoded=Path(td)/"decoded-rgba-half.raw"
            subprocess.run([codec,"-m","1","-j",str(target),"-o","0","-O","4","-z",str(decoded)],
                           check=True,cwd=td)
            assert decoded.stat().st_size==w*h*8
            hdr=np.memmap(decoded,dtype="<f2",mode="r",shape=(h,w,4))
            hdr_sample=hdr[::8,::8,:3].astype(np.float32)
            assert np.isfinite(hdr_sample).all()
            row=dict(quality=q,width=w,height=h,bytes=target.stat().st_size,
                     encode_seconds=encode_seconds,hdr_sample_peak=float(hdr_sample.max()),
                     fraction_pixels_above_sdr_white=float(np.mean(hdr_sample.max(axis=2)>1)),
                     file=target.name)
            if row["hdr_sample_peak"] <= 1:
                raise ValueError("decoded HDR sample has no measured highlights above SDR white")
            rows.append(row);print(json.dumps(row),flush=True)
            del hdr
    after=source.stat()
    assert (before.st_size,before.st_mtime_ns)==(after.st_size,after.st_mtime_ns)
    result=dict(raw_bytes=before.st_size,raw_decode_seconds=decode_seconds,
                nominal_headroom=a.headroom,source_sample_peak=float(sample.max()),results=rows)
    (out/"result.json").write_text(json.dumps(result,indent=2)+"\n")


if __name__ == "__main__":
    run()
