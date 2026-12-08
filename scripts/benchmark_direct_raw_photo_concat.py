#!/usr/bin/env python3
"""Benchmark one full RAW-to-8K slideshow segment without a PNG intermediate."""
import argparse
import json
import os
from pathlib import Path
import subprocess
import time

os.environ.setdefault("OMP_NUM_THREADS", "1")
import numpy as np
import rawpy


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", required=True, type=Path)
    parser.add_argument("--out", required=True, type=Path)
    args = parser.parse_args()
    source = args.source.resolve(strict=True)
    out = args.out.resolve()
    before = source.stat()
    out.mkdir(parents=True, exist_ok=False)
    start = time.monotonic()
    with rawpy.imread(str(source)) as raw:
        pixels = raw.postprocess(use_camera_wb=True,
                                 output_color=rawpy.ColorSpace.sRGB, output_bps=16)
    pixels = np.ascontiguousarray(pixels, dtype="<u2")
    height, width, _ = pixels.shape
    decode_seconds = time.monotonic() - start
    filters = (
        "scale=7680:4320:force_original_aspect_ratio=decrease:"
        "force_divisible_by=2:flags=lanczos:in_range=pc:out_range=pc:"
        "out_color_matrix=bt709,format=yuv444p12le,"
        "colorspace=ispace=bt709:itrc=srgb:iprimaries=bt709:irange=pc:"
        "all=bt709:range=tv:format=yuv420p10:dither=fsb,"
        "pad=7680:4320:(ow-iw)/2:(oh-ih)/2:color=black,"
        "format=p010le,setsar=1,fps=1"
    )
    temporary = out / "DIRECT_RAW_8K_10BIT_1FPS_RAW.mp4"
    target = out / "DIRECT_RAW_8K_10BIT_1FPS.mp4"
    start = time.monotonic()
    subprocess.run([
        "ffmpeg", "-nostdin", "-v", "error", "-n", "-f", "rawvideo",
        "-pixel_format", "rgb48le", "-video_size", f"{width}x{height}",
        "-framerate", "1/10", "-i", "pipe:0", "-vf", filters,
        "-c:v", "hevc_videotoolbox", "-allow_sw", "0", "-profile:v", "main10",
        "-tag:v", "hvc1", "-q:v", "80", "-g", "10", "-color_primaries",
        "bt709", "-color_trc", "bt709", "-colorspace", "bt709",
        "-color_range", "tv", "-an", "-t", "10", "-movflags", "+faststart",
        str(temporary)
    ], input=pixels.tobytes(), check=True)
    encode_seconds = time.monotonic() - start
    subprocess.run([
        "ffmpeg", "-v", "error", "-n", "-i", str(temporary), "-map", "0:v:0",
        "-c", "copy", "-bsf:v",
        "hevc_metadata=colour_primaries=1:transfer_characteristics=1:"
        "matrix_coefficients=1:video_full_range_flag=0",
        "-movflags", "+faststart", str(target)
    ], check=True)
    stream = json.loads(subprocess.check_output([
        "ffprobe", "-v", "error", "-select_streams", "v:0", "-show_streams",
        "-of", "json", str(target)
    ]))["streams"][0]
    assert (stream["width"], stream["height"], stream["profile"],
            stream["pix_fmt"], int(stream["nb_frames"]),
            stream["avg_frame_rate"]) == (7680, 4320, "Main 10", "yuv420p10le", 10, "1/1")
    after = source.stat()
    assert (before.st_size, before.st_mtime_ns) == (after.st_size, after.st_mtime_ns)
    result = dict(output=str(target), width=7680, height=4320,
                  profile=stream["profile"], pixel_format=stream["pix_fmt"],
                  frames=10, duration=float(stream["duration"]),
                  bytes=target.stat().st_size, raw_decode_seconds=decode_seconds,
                  encode_seconds=encode_seconds, intermediate_png_bytes=0)
    (out / "result.json").write_text(json.dumps(result, indent=2) + "\n")
    print(json.dumps(result, indent=2))


if __name__ == "__main__":
    main()
