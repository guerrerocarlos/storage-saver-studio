#!/usr/bin/env python3
"""Render one RAW at a chosen UHD long edge, then benchmark native PNG/JPEG."""
import argparse,os,subprocess
from pathlib import Path
os.environ.setdefault('OMP_NUM_THREADS','1')
import rawpy,numpy as np
from benchmark_png_precision import run,header
def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('--source',required=True,type=Path);p.add_argument('--out',required=True,type=Path)
    p.add_argument('--long-edge',type=int,choices=(3840,7680),required=True);a=p.parse_args()
    src=a.source.resolve(strict=True);out=a.out.resolve()
    if out.exists():raise ValueError('Choose a fresh output directory')
    before=src.stat();out.mkdir(parents=True)
    ppm=out/'.raw-render-16bit.ppm';target=out/f'REFERENCE-{a.long_edge}-LONGEDGE-16BIT.png'
    with rawpy.imread(str(src)) as raw:rgb=raw.postprocess(use_camera_wb=True,output_color=rawpy.ColorSpace.sRGB,output_bps=16)
    assert rgb.dtype==np.uint16
    h,w,_=rgb.shape
    with ppm.open('xb') as f:
        f.write(f'P6\n{w} {h}\n65535\n'.encode());rgb.astype('>u2').tofile(f)
    del rgb
    try:
        subprocess.run(['magick','-limit','thread','1','-limit','memory','768MiB','-limit','map','1GiB',str(ppm),'-set','colorspace','sRGB','-profile','/System/Library/ColorSync/Profiles/sRGB Profile.icc','-colorspace','RGB','-filter','Lanczos','-resize',f'{a.long_edge}x{a.long_edge}','-colorspace','sRGB','-depth','16','-define','png:compression-level=1','PNG48:'+str(target)],check=True)
    finally:ppm.unlink(missing_ok=True)
    size=header(target);assert max(size[:2])==a.long_edge and size[2:]==(16,2)
    assert (src.stat().st_size,src.stat().st_mtime_ns)==(before.st_size,before.st_mtime_ns)
    print('Reference',w,h,'->',size,flush=True)
    run(target,out/'variants',include_jpeg=True)
if __name__=='__main__':main()
