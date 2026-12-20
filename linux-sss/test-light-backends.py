#!/usr/bin/env python3
"""Render a generated Bayer DNG. Add --cuda to require and compare a real GPU."""
import argparse
import json
import math
import os
from pathlib import Path
import shutil
import struct
import subprocess
import tempfile


def chart(path, width, height, pattern=(0, 1, 1, 2)):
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
    tag(274, 3, [1])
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


def check(cli, root, cuda):
    inputs = [root / "large.dng", root / "small.dng"]
    chart(inputs[0], 1216, 816)
    chart(inputs[1], 384, 256, (1, 2, 0, 1))

    def render(name, backend, preset, hidden=False, fail=False):
        config = root / "preset.json"
        config.write_text(json.dumps(preset))
        env = os.environ.copy()
        if hidden:
            env["CUDA_VISIBLE_DEVICES"] = "-1"
        options = ["--backend", backend] if backend else []
        command = [cli, *options, "--preset", config, "--source", *inputs,
                   "--jobs", "2", "--threads", "1", "--out", root / name]
        run = subprocess.run(command, env=env, capture_output=True, text=True, timeout=90)
        if fail:
            assert run.returncode != 0 and "CUDA" in run.stderr + run.stdout, run
            assert not list((root / name).rglob("*.jpg"))
            return
        assert run.returncode == 0, run.stderr + run.stdout
        reports = [json.loads(line) for line in run.stdout.splitlines()]
        assert len(reports) == 2
        for report in reports:
            receipt = json.loads(Path(report["sidecar"]).read_text())["export_result"]
            assert report["engine"] == receipt["engine"]
            assert report["cuda_raw_stages"] == receipt["cuda_raw_stages"]
            assert report["auto_exposure"]["raw_developments"] == 1
            assert Path(report["file"]).stat().st_size == receipt["selected_bytes"]
        return reports

    preset = recipe(638)
    cpu = render("reference", "cpu", preset)
    hidden = render("hidden", "auto", preset, hidden=True)
    render("required", "cuda", preset, hidden=True, fail=True)
    for a, b in zip(cpu, hidden):
        assert a["engine"] == b["engine"] == "sss-light-cpu" and b["cpu_reason"]
        assert a["kernel"] == b["kernel"] == "fused"
        assert a["cuda_raw_stages"] == b["cuda_raw_stages"] == []
    exact = dict(preset, detail_options={"sharpen": 0.2})
    hybrid = render("detail", None, exact)
    for report in hybrid:
        assert report["kernel"] == "exact"
        if cuda:
            assert report["engine"] == "sss-light-hybrid" and report["cpu_reason"]
    if not cuda:
        return
    render("strict", "cuda", exact, fail=True)
    gpu = render("required-gpu", "cuda", preset)
    automatic = render("automatic", None, preset)
    expected = ["scale", "bilinear", "camera_rgb", "rgb16_to_float"]
    for report in gpu + automatic + hybrid:
        assert report["cuda_raw_stages"] == expected, report
        assert report["cuda_device"] and "cuda_upload_ms" in report["stage_ms"]
    for report in gpu + automatic:
        assert report["engine"] == "sss-light-cuda" and report["kernel"] == "fused"
    ahd = dict(preset, raw_options=dict(demosaic=3, auto_bright=False))
    ahd_gpu = render("ahd-gpu", None, ahd)
    for report in ahd_gpu:
        assert report["cuda_raw_stages"] == ["scale", "camera_rgb", "rgb16_to_float"]
    decoder = shutil.which("magick") or "convert"

    def decode(report):
        return subprocess.check_output([decoder, report["file"], "-depth", "8", "rgb:-"])

    def compare(a, b):
        assert (a["target_width"], a["target_height"]) == (b["target_width"], b["target_height"])
        for key in ("creative_median", "creative_peak", "creative_ev"):
            assert abs(a["auto_exposure"][key] - b["auto_exposure"][key]) < 1e-5
        left, right = decode(a), decode(b)
        assert len(left) == len(right) == a["target_width"] * a["target_height"] * 3
        mse = sum((x - y)**2 for x, y in zip(left, right)) / len(left)
        psnr = 10 * math.log10(255**2 / mse) if mse else math.inf
        print(b["cuda_device"], b["target_width"], "px, CPU vs CUDA JPEG PSNR:", psnr)
        assert psnr >= 55

    for a, b in zip(automatic, gpu):
        assert decode(a) == decode(b)
    for refs, results in [(cpu, gpu), (render("detail-cpu", "cpu", exact), hybrid),
                          (render("ahd-cpu", "cpu", ahd), ahd_gpu)]:
        for reference, result in zip(refs, results):
            compare(reference, result)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("cli", type=Path)
    parser.add_argument("--cuda", action="store_true")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as work:
        check(args.cli.resolve(), Path(work), args.cuda)
    print("Light backend tests passed")
