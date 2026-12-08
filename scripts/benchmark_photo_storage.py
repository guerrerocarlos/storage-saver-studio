#!/usr/bin/env python3
"""Bounded, local RAW/JPEG quality/size benchmark; originals never modified."""
import argparse,collections,json,os,random,shutil,statistics,struct,subprocess,time,io,math
from pathlib import Path
# Keep the photo benchmark conservative while GoPro Player is busy.
os.environ.setdefault("OMP_NUM_THREADS","1")
os.environ.setdefault("OPENBLAS_NUM_THREADS","1")
import numpy as np
import rawpy
from PIL import Image,ImageOps,ImageCms
import pillow_heif
pillow_heif.register_heif_opener()
RAW={'.cr3','.cr2','.dng','.raw','.nef','.arw','.raf','.rw2','.orf','.pef'}
JPEG={'.jpg','.jpeg'}
HEIF={'.heic','.heif'}
ICC=ImageCms.ImageCmsProfile(ImageCms.createProfile('sRGB')).tobytes()

def ignored(parts):
    return any(x.startswith(('.',',')) or x.lstrip('_;:!').casefold()=='trash' for x in parts)
def sig(p):
    s=p.stat();return s.st_dev,s.st_ino,s.st_size,s.st_mtime_ns
def quantile_pick(items,n):
    items=sorted(items,key=lambda p:(p.stat().st_size,str(p)))
    if len(items)<=n:return items
    return [items[round(i*(len(items)-1)/(n-1))] for i in range(n)] if n>1 else [items[len(items)//2]]
def choose(root):
    files=[p for p in root.rglob('*') if p.is_file() and not p.is_symlink() and p.suffix.lower() in RAW|JPEG|HEIF and not ignored(p.relative_to(root).parts)]
    buckets={
        'raw-eos-r':[p for p in files if p.suffix.lower() in RAW and 'canon_eos_r' in p.parent.name.lower()],
        'raw-m50':[p for p in files if p.suffix.lower() in RAW and 'canon_eos_m50' in p.parent.name.lower()],
        'raw-cr2':[p for p in files if p.suffix.lower()=='.cr2'],
        'jpeg-camera':[p for p in files if p.suffix.lower() in JPEG and 'canon' in p.parent.name.lower()],
        'jpeg-other':[p for p in files if p.suffix.lower() in JPEG and 'canon' not in p.parent.name.lower() and '_3d' not in p.parent.name.lower()],
        'heic':[p for p in files if p.suffix.lower() in HEIF]}
    wanted={'raw-eos-r':8,'raw-m50':2,'raw-cr2':2,'jpeg-camera':8,'jpeg-other':8,'heic':4}
    seen=set();result=[]
    for k,items in buckets.items():
        for p in quantile_pick(items,wanted[k]):
            if p not in seen:result.append((k,p));seen.add(p)
    return result
def fit(im):
    w,h=im.size;im.thumbnail((7680,4320) if w>=h else (4320,7680),Image.Resampling.LANCZOS)
    return im
def psnr(ref,actual):
    # Sample every fourth pixel; deterministic comparison to the same decoded reference.
    a=np.asarray(ref)[::4,::4].astype(np.float32);b=np.asarray(actual)[::4,::4].astype(np.float32)
    mse=float(np.mean((a-b)**2))
    return 99.0 if mse==0 else 10*math.log10(255**2/mse)
def png_header(p):
    with p.open('rb') as f:h=f.read(29)
    assert h[:8]==b'\x89PNG\r\n\x1a\n' and h[12:16]==b'IHDR'
    return struct.unpack('>IIBB',h[16:26])
def raw_rgb(p):
    with rawpy.imread(str(p)) as raw:
        rgb=raw.postprocess(use_camera_wb=True,output_color=rawpy.ColorSpace.sRGB,output_bps=16)
    assert rgb.dtype==np.uint16 and rgb.ndim==3 and rgb.shape[2]==3
    return rgb
def make_frames(rgb,folder):
    h,w,_=rgb.shape
    ppm=folder/'raw-render-16bit.ppm'
    with ppm.open('xb') as f:
        f.write(f'P6\n{w} {h}\n65535\n'.encode());rgb.astype('>u2').tofile(f)
    p16=folder/'PHOTO-8K-16bit.png';p8=folder/'PHOTO-8K-8bit.png'
    t=time.monotonic()
    try:
        subprocess.run(['magick','-limit','thread','1','-limit','memory','768MiB','-limit','map','1GiB',str(ppm),'-set','colorspace','sRGB','-profile','/System/Library/ColorSync/Profiles/sRGB Profile.icc','-colorspace','RGB','-filter','Lanczos','-resize','7680x4320','-colorspace','sRGB','-background','black','-gravity','center','-extent','7680x4320','-depth','16','-define','png:compression-level=2','PNG48:'+str(p16)],check=True,timeout=300)
        seconds=time.monotonic()-t
        assert png_header(p16)==(7680,4320,16,2)
        t=time.monotonic()
        subprocess.run(['magick','-limit','thread','1',str(p16),'-depth','8','-define','png:compression-level=2','PNG24:'+str(p8)],check=True,timeout=300)
        assert png_header(p8)==(7680,4320,8,2)
        return {'png16_bytes':p16.stat().st_size,'png16_seconds':seconds,'png8_bytes':p8.stat().st_size,'png8_from16_seconds':time.monotonic()-t}
    finally:
        # Only delete the generated temporary render after it is no longer needed.
        ppm.unlink(missing_ok=True)
def benchmark(kind,p,folder):
    a=sig(p);folder.mkdir(exist_ok=False);start=time.monotonic();frames={};multi=1;icc=ICC
    if p.suffix.lower() in RAW:
        t=time.monotonic();rgb=raw_rgb(p);decode=time.monotonic()-t
        h,w,_=rgb.shape;original=(w,h)
        rgb8=((rgb.astype(np.uint32)+128)//257).astype(np.uint8)
        ref=fit(Image.fromarray(rgb8,'RGB'));del rgb8
        frames=make_frames(rgb,folder);del rgb
        exif=None
    else:
        t=time.monotonic()
        with Image.open(p) as im:
            multi=getattr(im,'n_frames',1);original=im.size
            x=ImageOps.exif_transpose(im);exif=x.getexif().tobytes()
            profile=x.info.get('icc_profile')
            if profile:
                try:x=ImageCms.profileToProfile(x,ImageCms.ImageCmsProfile(io.BytesIO(profile)),ImageCms.createProfile('sRGB'),outputMode='RGB')
                except Exception:x=x.convert('RGB')
            else:x=x.convert('RGB')
            ref=fit(x)
        decode=time.monotonic()-t
    result={'kind':kind,'source':str(p),'original_bytes':a[2],'original_dimensions':original,'output_dimensions':ref.size,'frames':multi,'decode_seconds':decode,'variants':{},**frames}
    for quality in (90,85,80):
        target=folder/f'Q{quality}.jpg';opts={'quality':quality,'subsampling':2,'optimize':True,'icc_profile':icc}
        if exif:opts['exif']=exif
        t=time.monotonic();ref.save(target,format='JPEG',**opts)
        if p.suffix.lower() in RAW:
            subprocess.run(['exiftool','-overwrite_original','-TagsFromFile',str(p),'-DateTimeOriginal','-SubSecTimeOriginal','-CreateDate','-Make','-Model','-LensModel','-FocalLength','-FNumber','-ExposureTime','-ISO','-ExposureCompensation','-GPS:all','-Orientation#=1',str(target)],check=True,capture_output=True,timeout=60)
        seconds=time.monotonic()-t
        with Image.open(target) as out:
            out.load();assert out.size==ref.size and out.format in ('JPEG','MPO')
            metric=psnr(ref,out.convert('RGB'))
        result['variants'][str(quality)]={'bytes':target.stat().st_size,'seconds':seconds,'psnr_db':round(metric,2)}
    assert sig(p)==a,'Original changed during benchmark'
    result['seconds']=time.monotonic()-start
    return result
def main():
    a=argparse.ArgumentParser(description=__doc__);a.add_argument('--source',type=Path,required=True);a.add_argument('--out',type=Path,required=True);args=a.parse_args()
    root=args.source.resolve(strict=True);out=args.out.resolve()
    if out.is_relative_to(root):raise ValueError('Benchmark output cannot be inside MASTER')
    if out.exists():raise ValueError('Benchmark output exists; choose a new directory')
    out.mkdir(parents=True)
    if shutil.disk_usage(out).free<10_000_000_000:raise ValueError('Need 10 GB reserve for small benchmark')
    selected=choose(root);print('Planning',len(selected),'samples',flush=True)
    results=[];errors=[];t=time.monotonic()
    with (out/'receipts.jsonl').open('x') as f:
        for i,(kind,p) in enumerate(selected,1):
            try:
                r=benchmark(kind,p,out/f'{i:02d}-{kind}')
                results.append(r);f.write(json.dumps(r)+'\n');f.flush()
                print('VERIFIED',i,'/',len(selected),kind,'MB',[round(v['bytes']/1e6,2) for v in r['variants'].values()],'elapsed',round(time.monotonic()-t,1),flush=True)
            except Exception as e:
                errors.append({'kind':kind,'source':str(p),'error':repr(e)});print('ERROR',i,kind,type(e).__name__,flush=True)
    summary={}
    for kind in sorted({r['kind'] for r in results}):
        group=[r for r in results if r['kind']==kind]
        summary[kind]={'count':len(group),'original_mean_bytes':statistics.mean(r['original_bytes'] for r in group),'mean_decode_seconds':statistics.mean(r['decode_seconds'] for r in group),
            'q':{str(q):{'mean_bytes':statistics.mean(r['variants'][str(q)]['bytes'] for r in group),'mean_psnr_db':statistics.mean(r['variants'][str(q)]['psnr_db'] for r in group),'mean_encode_seconds':statistics.mean(r['variants'][str(q)]['seconds'] for r in group)} for q in (90,85,80)}}
        png=[r for r in group if 'png16_bytes' in r]
        if png:summary[kind].update(png16_mean_bytes=statistics.mean(r['png16_bytes'] for r in png),png8_mean_bytes=statistics.mean(r['png8_bytes'] for r in png),png16_mean_seconds=statistics.mean(r['png16_seconds'] for r in png))
    report={'samples':len(selected),'verified':len(results),'errors':errors,'summary':summary,'seconds':time.monotonic()-t}
    (out/'result.json').write_text(json.dumps(report,indent=2));print('COMPLETE',len(results),'/',len(selected),'seconds',round(report['seconds'],1),flush=True)
if __name__=='__main__':main()
