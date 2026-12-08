#!/usr/bin/env python3
"""Compare HEIC depths/qualities against an existing 16-bit RGB PNG reference."""
import argparse
import json
import math
import subprocess
import time
from pathlib import Path

import numpy as np
import pillow_heif
from benchmark_png_precision import header, raw_command


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--source', required=True, type=Path)
    parser.add_argument('--out', required=True, type=Path)
    parser.add_argument('--qualities', nargs='+', type=int, default=(80,85,90))
    parser.add_argument('--bits', nargs='+', type=int, choices=(8,10,12), default=(8,10,12))
    args = parser.parse_args()
    if any(not 0 <= q <= 100 for q in args.qualities):
        parser.error('qualities must be between 0 and 100')
    source = args.source.resolve(strict=True)
    before = source.stat()
    w, h, depth, color = header(source)
    assert depth == 16 and color == 2
    out = args.out.resolve()
    out.mkdir(parents=True, exist_ok=False)
    rgb = np.frombuffer(subprocess.check_output(raw_command(source, 16)), dtype='>u2').reshape(h, w, 3)
    ref = rgb[::8, ::8].astype(np.float32)
    icc = Path('/System/Library/ColorSync/Profiles/sRGB Profile.icc').read_bytes()
    rows = []
    for bits in args.bits:
        pillow_heif.options.SAVE_HDR_TO_12_BIT = bits == 12
        if bits == 8:
            data = ((rgb.astype(np.uint32)+128)//257).astype('u1').tobytes()
        else:
            data = rgb.astype('<u2').tobytes()
        for quality in args.qualities:
            target = out / f'HEIC-{bits}bit-Q{quality}.heic'
            t = time.monotonic()
            image = pillow_heif.from_bytes('RGB' if bits == 8 else 'RGB;16', (w,h), data)
            image.info['icc_profile'] = icc
            image.save(target, quality=quality, chroma='420',
                       enc_params={'preset':'fast', 'x265:pools':'1', 'x265:frame-threads':'1'},
                       color_primaries=1, transfer_characteristic=13, matrix_coefficients=1,
                       full_range_flag=1)
            encode = time.monotonic()-t
            del image
            t = time.monotonic()
            decoded = pillow_heif.open_heif(target, convert_hdr_to_8bit=False)
            assert decoded.size == (w,h) and decoded.info['bit_depth'] == bits, decoded.info
            arr = np.asarray(decoded)
            # pillow-heif returns 10/12-bit RGB left-aligned in uint16.
            sample = arr[::8,::8].astype(np.float32)
            assert arr.dtype == (np.uint8 if bits == 8 else np.uint16)
            scale = 257 if bits == 8 else 1
            mse = np.mean((sample*scale-ref)**2)
            row = dict(bits=bits, quality=quality, bytes=target.stat().st_size,
                       encode_seconds=encode, decode_seconds=time.monotonic()-t,
                       psnr_db=float(10*math.log10(65535**2/mse)), file=target.name)
            rows.append(row)
            print(json.dumps(row), flush=True)
            del decoded, arr
            (out/'result.json').write_text(json.dumps(dict(width=w,height=h,results=rows),indent=2))
    after = source.stat()
    assert (before.st_size,before.st_mtime_ns)==(after.st_size,after.st_mtime_ns)


if __name__ == '__main__':
    main()
