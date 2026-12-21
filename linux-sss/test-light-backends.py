#!/usr/bin/env python3
"""Render a generated Bayer DNG. Add --cuda or --metal to require and compare a real GPU."""
import argparse
import json
import math
import os
from pathlib import Path
import shutil
import struct
import subprocess
import tempfile


def chart(path, width, height, pattern=(0, 1, 1, 2), orientation=1):
    """Write a single-strip, 14-bit RGGB test chart in a 16-bit DNG."""
    entries = []

    def tag(number, kind, values):
        data = struct.pack("<" + {1: "B", 2: "B", 3: "H", 4: "I", 5: "I", 10: "i"}[kind] * len(values), *values)
        count = len(values) // (2 if kind in (5, 10) else 1)
        entries.append((number, kind, count, data))

    tag(256, 4, [width])
    tag(257, 4, [height])
    tag(258, 3, [16])
    tag(259, 3, [1])
    tag(262, 3, [32803])
    tag(271, 2, b"Studio\0")
    tag(272, 2, b"Chart\0")
    tag(273, 4, [4096])
    tag(274, 3, [orientation])
    tag(277, 3, [1])
    tag(278, 4, [height])
    tag(279, 4, [width * height * 2])
    tag(284, 3, [1])
    tag(33421, 3, [2, 2])
    tag(33422, 1, pattern)
    tag(50706, 1, [1, 4, 0, 0])
    tag(50707, 1, [1, 1, 0, 0])
    tag(50708, 2, b"Studio Chart\0")
    tag(50714, 3, [0])
    tag(50717, 4, [16383])
    tag(50721, 10, [3, 1, -1, 1, 0, 1, -1, 1, 2, 1, 0, 1, 0, 1, 0, 1, 1, 1])
    tag(50728, 5, [1, 2, 1, 1, 2, 3])
    tag(50778, 3, [21])
    header = bytearray(4096)
    struct.pack_into("<2sHIH", header, 0, b"II", 42, 8, len(entries))
    offset = 512
    for i, (number, kind, count, data) in enumerate(entries):
        if len(data) > 4:
            header[offset:offset + len(data)] = data
            data, offset = struct.pack("<I", offset), offset + len(data)
            offset += offset % 2
        struct.pack_into("<HHI4s", header, 10 + 12 * i, number, kind, count, data)
    with path.open("wb") as out:
        out.write(header)
        for y in range(height):
            row = []
            for x in range(0, 256, 2):
                r, g, b = x * 32, (y // 2 * 91) % 16384, ((x + y // 2) * 41) % 10922
                colors = (r, g, b)
                row.extend(colors[c] for c in pattern[(y % 2) * 2:][:2])
            out.write((struct.pack("<256H", *row) * ((width + 255) // 256))[:width * 2])


def recipe(edge):
    return dict(output_selection="jpeg_sdr", tone_in=[0, 1], tone_out=[0, 1],
                color_coefficients=[[0, 0, 0]] * 13, raw_options=dict(demosaic=0, auto_bright=True),
                auto_exposure=dict(raw=False, creative=True, target=0.2, highlightCeiling=1.5),
                live_light=dict(warmth=0.18, tint=-0.04, shadows=0.25, highlights=-0.4, contrast=0.1),
                slider_approximation=dict(saturation_response=0.3, vibrance_response=0.6),
                export_options=dict(long_edge=edge, jpeg_quality=90))


def check(cli, root, backend, nvjpeg):
    inputs = [root / "large.dng", root / "small.dng"]
    chart(inputs[0], 1216, 816)
    chart(inputs[1], 384, 256, (1, 2, 0, 1))

    def render(name, backend, preset, hidden=False, fail=False, encoder=None):
        config = root / "preset.json"
        config.write_text(json.dumps(preset))
        env = os.environ.copy()
        if hidden:
            env["CUDA_VISIBLE_DEVICES"] = "-1"
        options = ["--backend", backend] if backend else []
        if encoder:
            options += ["--jpeg-encoder", encoder]
        command = [cli, *options, "--preset", config, "--source", *inputs,
                   "--jobs", "2", "--threads", "1", "--out", root / name]
        run = subprocess.run(command, env=env, capture_output=True, text=True, timeout=90)
        if fail:
            assert run.returncode != 0 and any(word in run.stderr + run.stdout for word in ("CUDA", "cuda", "metal", "Metal", "nvJPEG")), run
            assert not list((root / name).rglob("*.jpg"))
            return
        assert run.returncode == 0, run.stderr + run.stdout
        reports = [json.loads(line) for line in run.stdout.splitlines()]
        assert len(reports) == 2
        for report in reports:
            sidecar = json.loads(Path(report["sidecar"]).read_text())
            assert sidecar["sss_version"] == (Path(__file__).resolve().parents[1] / "VERSION").read_text().strip()
            assert sidecar["photo_lab_sidecar_version"] == sidecar["processing_engine_version"] == 1
            receipt = sidecar["export_result"]
            assert report["engine"] == receipt["engine"]
            for key in ("gpu_raw_stages", "raw_direct", "jpeg_encoder"):
                assert report[key] == receipt[key]
            if backend == "cuda":
                assert report["cuda_raw_stages"] == receipt["gpu_raw_stages"]
            assert report["auto_exposure"]["raw_developments"] == 1
            assert Path(report["file"]).stat().st_size == receipt["selected_bytes"]
        return reports

    preset = recipe(638)
    cpu = render("reference", "cpu", preset)
    for r in cpu:
        assert r["engine"] == "sss-light-cpu" and not r["raw_direct"]
        assert r["kernel"] == "fused" and r["jpeg_encoder"] == "libjpeg-turbo"
        assert r["gpu_raw_stages"] == []
    render("required", "cuda", preset, hidden=True, fail=True)
    render("impossible", "cpu", preset, fail=True, encoder="nvjpeg")
    if backend != "metal" and "cuda_raw_stages" in cpu[0]:
        hidden = render("hidden", "auto", preset, hidden=True)
        for r in hidden:
            assert r["engine"] == "sss-light-cpu" and r["cpu_reason"]
            assert r["gpu_raw_stages"] == []
    exact = dict(preset, hue_adjustments={"saturation": [0.1]*12})
    hybrid = render("hue", None, exact)
    for report in hybrid:
        assert report["kernel"] == "exact"
        if backend:
            assert report["engine"] == "sss-light-hybrid" and report["cpu_reason"]
    if not backend:
        return
    render("strict", backend, exact, fail=True)
    gpu = render("required-gpu", backend, preset, encoder="cpu")
    automatic = render("automatic", None, preset)
    detail = dict(preset, detail_options={"sharpen": 0.4})
    smooth = dict(preset, detail_options={"smooth": 0.45})
    sharpened = render("detail", backend, detail, encoder="cpu")
    smoothed = render("smooth", backend, smooth, encoder="cpu")
    expected = ["scale", "bilinear", "highlight_blend", "camera_rgb", "rgb16_to_float"]
    for report in gpu + automatic + hybrid + sharpened + smoothed:
        assert report["gpu_raw_stages"] == expected and report["raw_direct"], report
        assert report["gpu_device"] and backend+"_upload_ms" in report["stage_ms"]
    for report in gpu + automatic + sharpened + smoothed:
        assert report["engine"] == "sss-light-"+backend and report["kernel"] == "fused"
    ahd = dict(preset, raw_options=dict(demosaic=3, auto_bright=False))
    ahd_gpu = render("ahd-gpu", None, ahd, encoder="cpu")
    for report in ahd_gpu:
        assert report["gpu_raw_stages"] == ["scale", "highlight_blend", "camera_rgb", "rgb16_to_float"]
    median = dict(preset, raw_options=dict(demosaic=0, median=2, auto_bright=True))
    filtered = render("median", backend, median, encoder="cpu")
    for report in filtered:
        assert report["gpu_raw_stages"] == expected[:2]+["median"]+expected[2:]
    advanced = dict(preset, raw_options=dict(demosaic=0, median=1, highlight_mode=3))
    recovered = render("recovery", backend, advanced, encoder="cpu")
    for report in recovered:
        assert "median" not in report["gpu_raw_stages"]
        assert "highlight_blend" not in report["gpu_raw_stages"]
    decoder = shutil.which("magick") or "convert"

    def decode(report):
        return subprocess.check_output([decoder, report["file"], "-depth", "8", "rgb:-"])

    def compare(a, b, minimum=55):
        assert (a["target_width"], a["target_height"]) == (b["target_width"], b["target_height"])
        for key in ("creative_median", "creative_peak", "creative_ev"):
            assert abs(a["auto_exposure"][key] - b["auto_exposure"][key]) < 1e-5
        left, right = decode(a), decode(b)
        assert len(left) == len(right) == a["target_width"] * a["target_height"] * 3
        mse = sum((x - y)**2 for x, y in zip(left, right)) / len(left)
        psnr = 10 * math.log10(255**2 / mse) if mse else math.inf
        print(b["gpu_device"], b["target_width"], "px,", b["jpeg_encoder"], "PSNR:", psnr)
        assert psnr >= minimum

    for refs, results in [(cpu, gpu), (render("hue-cpu", "cpu", exact), hybrid),
                          (render("detail-cpu", "cpu", detail), sharpened),
                          (render("median-cpu", "cpu", median), filtered),
                          (render("recovery-cpu", "cpu", advanced), recovered),
                          (render("smooth-cpu", "cpu", smooth), smoothed),
                          (render("ahd-cpu", "cpu", ahd), ahd_gpu)]:
        for reference, result in zip(refs, results):
            compare(reference, result)

    for a, b in zip(automatic, gpu):
        if nvjpeg:
            assert a["jpeg_encoder"] == "nvjpeg", a
        if a["jpeg_encoder"] == "nvjpeg":
            compare(b, a, 35)
        else:
            assert decode(a) == decode(b)
    progressive = dict(preset, export_options=dict(preset["export_options"], jpeg_progressive=True))
    for report in render("progressive", None, progressive):
        assert report["jpeg_encoder"] == "libjpeg-turbo"
        assert b"\xff\xc2" in Path(report["file"]).read_bytes()
    render("invalid-progressive", None, progressive, fail=True, encoder="nvjpeg")
    if automatic[0]["jpeg_encoder"] == "nvjpeg":
        for sampling, expected in enumerate(("1 1", "2 1", "2 2")):
            settings = dict(preset, export_options=dict(preset["export_options"], jpeg_subsampling=sampling,
                                                         jpeg_quality=80, jpeg_optimize=False))
            for report in render("jpeg-"+str(sampling), backend, settings, encoder="nvjpeg"):
                assert report["jpeg_encoder"] == "nvjpeg"
                tags = json.loads(subprocess.check_output(["exiftool", "-j", "-n", "-Make", "-Model",
                    "-YCbCrSubSampling", "-ProfileDescription", "-Orientation", report["file"]]))[0]
                assert tags["Make"] == "Studio" and tags["Model"] == "Chart"
                assert tags["YCbCrSubSampling"] == expected and tags["Orientation"] == 1, tags
                assert "sRGB" in tags["ProfileDescription"]

    # Exercise LibRaw's rotated bitmap path, including an unscaled frame.
    for path, size in zip(inputs, [(1216,816),(384,256)]):
        chart(path, *size, orientation=6)
    rotated = recipe(1600)
    for a,b in zip(render("rotate-cpu", "cpu", rotated), render("rotate-gpu", backend, rotated, encoder="cpu")):
        assert not b["raw_direct"] and b["target_height"] > b["target_width"]
        compare(a, b)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("cli", type=Path)
    group = parser.add_mutually_exclusive_group()
    for name in ("cuda", "metal"):
        group.add_argument("--"+name, action="store_const", const=name, dest="backend")
    parser.add_argument("--nvjpeg", action="store_true", help="require automatic nvJPEG encoding")
    args = parser.parse_args()
    if args.nvjpeg and args.backend != "cuda":
        parser.error("--nvjpeg requires --cuda")
    with tempfile.TemporaryDirectory() as work:
        check(args.cli.resolve(), Path(work), args.backend, args.nvjpeg)
    print("Light backend tests passed")
