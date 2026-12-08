#!/usr/bin/env python3
"""Compare lossless PNG compression levels at native RGB precision."""
import argparse,hashlib,json,math,os,shutil,struct,subprocess,time
from pathlib import Path
os.environ.setdefault('OMP_NUM_THREADS','1')
import numpy as np
LEVELS=(0,1,3,6,9)
PRECISIONS=(8,16)
ICC='/System/Library/ColorSync/Profiles/sRGB Profile.icc'
def header(p):
    with p.open('rb') as f:h=f.read(29)
    if h[:8]!=b'\x89PNG\r\n\x1a\n' or h[12:16]!=b'IHDR':raise ValueError('Not a PNG')
    return struct.unpack('>IIBB',h[16:26])
def raw_command(path,depth):
    return ['magick','-limit','thread','1',str(path),'-depth',str(depth),'-endian','MSB','rgb:-']
def decoded_hash(path,depth):
    proc=subprocess.Popen(raw_command(path,depth),stdout=subprocess.PIPE)
    h=hashlib.sha256()
    with proc.stdout as f:
        while b:=f.read(1024*1024):h.update(b)
    if proc.wait()!=0:raise RuntimeError('PNG decode failed')
    return h.hexdigest()
def quantized_ppm(raw,out,width,height,bits):
    actual=8 if bits==8 else 16;maximum=(1<<bits)-1;storage=(1<<actual)-1
    digest=hashlib.sha256()
    with out.open('xb') as f:
        f.write(f'P6\n{width} {height}\n{storage}\n'.encode())
        for y in range(0,height,48):
            a=np.asarray(raw[y:y+48],dtype=np.uint32)
            q=(a*maximum+32767)//65535
            v=(q*storage+maximum//2)//maximum
            b=v.astype('u1' if actual==8 else '>u2').tobytes()
            f.write(b);digest.update(b)
    # Quantization quality independent of zlib compression, measured on a fixed sample.
    sample=np.asarray(raw[::8,::8],dtype=np.uint32)
    q=(sample*maximum+32767)//65535
    v=(q*65535+maximum//2)//maximum
    mse=float(np.mean((sample.astype(np.float64)-v.astype(np.float64))**2))
    psnr=None if mse==0 else 10*math.log10(65535**2/mse)
    return actual,digest.hexdigest(),psnr
def benchmark_jpeg(reference,out):
    from PIL import Image
    with Image.open(reference) as image:
        assert max(image.size) in (3840,7680)
        ref=image.convert('RGB')
        icc=image.info.get('icc_profile')
    rows=[];label='8K' if max(ref.size)==7680 else '4K'
    for quality in (90,85,80):
        target=out/f'PHOTO-{label}-JPEG-Q{quality}.jpg'
        if target.exists():raise ValueError(f'Output exists: {target}')
        opts={'quality':quality,'subsampling':2,'optimize':True}
        if icc:opts['icc_profile']=icc
        t=time.monotonic()
        with target.open('xb') as f:ref.save(f,format='JPEG',**opts)
        encode=time.monotonic()-t
        t=time.monotonic()
        with Image.open(target) as im:
            im.load();assert im.size==ref.size and im.format=='JPEG'
            decode=time.monotonic()-t
            a=np.asarray(ref)[::4,::4].astype(np.float32)
            b=np.asarray(im.convert('RGB'))[::4,::4].astype(np.float32)
            mse=float(np.mean((a-b)**2))
        rows.append({'format':'JPEG','quality':quality,'bits':8,'bytes':target.stat().st_size,'encode_seconds':encode,'decode_seconds':decode,'psnr_db':None if mse==0 else 10*math.log10(255**2/mse),'file':target.name})
    return rows
def run(source,out,precisions=PRECISIONS,include_jpeg=False):
    w,h,depth,color=header(source)
    assert max(w,h) in (3840,7680) and depth==16 and color==2
    label='8K' if max(w,h)==7680 else '4K'
    if out.exists():raise ValueError('Output exists; choose a new benchmark directory')
    out.mkdir(parents=True)
    if shutil.disk_usage(out).free<12_000_000_000:raise ValueError('Insufficient free space for benchmark')
    source_stat=source.stat();rawfile=out/'.source-rgb16.raw'
    with rawfile.open('xb') as f:subprocess.run(raw_command(source,16),stdout=f,check=True)
    assert rawfile.stat().st_size==w*h*6
    raw=np.memmap(rawfile,mode='r',dtype='>u2',shape=(h,w,3))
    rows=[];start=time.monotonic()
    try:
        for bits in precisions:
            ppm=out/f'.reference-{bits}.ppm'
            actual,digest,psnr=quantized_ppm(raw,ppm,w,h,bits)
            try:
                for level in LEVELS:
                    target=out/f'PHOTO-{label}-{bits}bit-L{level}.png';fmt='PNG24:' if actual==8 else 'PNG48:'
                    t=time.monotonic()
                    subprocess.run(['magick','-limit','thread','1','-limit','memory','768MiB','-limit','map','1GiB',str(ppm),'-set','colorspace','sRGB','-profile',ICC,'-depth',str(actual),'-define','png:compression-filter=5','-define','png:compression-level='+str(level),fmt+str(target)],check=True,timeout=600)
                    encode=time.monotonic()-t
                    assert header(target)==(w,h,actual,2)
                    t=time.monotonic();actual_hash=decoded_hash(target,actual);decode=time.monotonic()-t
                    if actual_hash!=digest:raise RuntimeError(f'Pixel hash mismatch at {bits} bits, level {level}')
                    row={'effective_bits':bits,'stored_bits':actual,'level':level,'bytes':target.stat().st_size,'encode_seconds':encode,'decode_seconds':decode,'pixel_hash_verified':True,'quantization_psnr_db':psnr,'file':target.name}
                    rows.append(row);print('VERIFIED',bits,'bits, L'+str(level),round(row['bytes']/1e6,2),'MB',round(encode,2),'s',flush=True)
                    (out/'result.json').write_text(json.dumps({'results':rows,'complete':False,'source_bytes':source_stat.st_size},indent=2))
            finally:ppm.unlink(missing_ok=True)
        assert (source.stat().st_size,source.stat().st_mtime_ns)==(source_stat.st_size,source_stat.st_mtime_ns)
        (out/'result.json').write_text(json.dumps({'results':rows,'complete':True,'source_bytes':source_stat.st_size,'elapsed_seconds':time.monotonic()-start},indent=2))
        if include_jpeg:
            ref=out/f'PHOTO-{label}-8bit-L1.png'
            if not ref.exists():raise ValueError('--jpeg requires 8-bit PNG reference')
            jpeg=benchmark_jpeg(ref,out)
            (out/'jpeg-results.json').write_text(json.dumps(jpeg,indent=2))
        print('COMPLETE',len(rows),'PNG variants',flush=True)
    finally:
        del raw
        rawfile.unlink(missing_ok=True)
if __name__=='__main__':
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('--source',type=Path,required=True);p.add_argument('--out',type=Path,required=True);p.add_argument('--bits',type=int,nargs='+',choices=PRECISIONS,default=PRECISIONS);p.add_argument('--jpeg',action='store_true',help='also compare JPEG Q90/Q85/Q80 on same 8K canvas');a=p.parse_args()
    run(a.source.resolve(strict=True),a.out.resolve(),a.bits,a.jpeg)
