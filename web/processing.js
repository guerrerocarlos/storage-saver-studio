import exif from "piexifjs";
import { binary } from "./metadata.js";
import { isHDR } from "./options.js";
import factory from "../.deps/wasm/engine.js";
import wasmBinary from "../.deps/wasm/engine.wasm";
import { compute } from "./gpu.js";
let instance;
// Wasm memory can grow on every allocation. Reacquire HEAPU8 on each read
// and copy results before freeing the request's temporary buffers.
async function run(fn) {
  instance ??= factory({
    wasmBinary,
    printErr: (msg) => {
      if (!msg.startsWith("Using preset")) console.warn(msg);
    },
  });
  const m = await instance,
    pointers = [];
  function alloc(value) {
    if (!value) return 0;
    const ptr = m._malloc(value.byteLength || value);
    if (!ptr) throw Error("Insufficient memory for the requested size");
    pointers.push(ptr);
    if (value.byteLength)
      m.HEAPU8.set(
        new Uint8Array(value.buffer, value.byteOffset, value.byteLength),
        ptr,
      );
    return ptr;
  }
  try {
    return fn(m, alloc);
  } finally {
    for (const ptr of pointers.reverse()) m._free(ptr);
  }
}
export async function creative(p, e, draft) {
  const l = e.enabled && e.light,
    c = e.enabled && e.color;
  const hues = e.enabled && e.ranges && e.sectors.some((r) => r.some(Boolean));
  const params = new Float32Array([
    l ? 2 ** e.exposure : 1,
    c ? 2 ** (e.warmth * 0.0045) : 1,
    c ? 2 ** (-e.tint * 0.0035) : 1,
    c ? 2 ** (-e.warmth * 0.0045) : 1,
    l ? e.shadows / 100 : 0,
    l ? e.highlights / 100 : 0,
    l ? 1 + e.contrast / 100 : 1,
    c ? e.saturation / 100 : 0,
    c ? e.vibrance / 100 : 0,
    l ? e.whites / 75 : 0,
    l ? e.blacks / 75 : 0,
    +hues,
    ...[0, 1, 2].flatMap((i) =>
      e.sectors.map((s) => s[i] / (i === 2 ? 1 : 100)),
    ),
  ]);
  if (!params.slice(0, 12).some((v, i) => v !== (i < 4 || i === 6 ? 1 : 0)))
    return "Neutral";
  if (draft && (await compute(p, params))) return "WebGPU";
  return run((m, alloc) => {
    const ptr = alloc(p);
    m._adjust(ptr, p.length / 4, alloc(params));
    p.set(m.HEAPU8.subarray(ptr, ptr + p.length));
    return "WebAssembly";
  });
}

// Decode a calibrated JPEG's linear rendition once per sampled geometry.
// Do not replace an unsupported embedded gain map with generated highlights.
async function sourceLight(job, s) {
  if (!/\.jpe?g$/i.test(job.file.name)) return null;
  const bytes = new Uint8Array(await job.file.arrayBuffer());
  const header = new TextDecoder("latin1").decode(
    bytes.subarray(0, 1024 * 1024),
  );
  const mapped =
    /hdrgm:|HDRGainMap|hdrgainmap|urn:iso:std:iso:ts:21496|MPF\x00/i.test(
      header,
    );
  if (!mapped) return null;
  if ((exif.load(await binary(job.file))["0th"][274] || 1) !== 1)
    throw Error("Use an upright calibrated JPEG for HDR export.");
  return run((m, alloc) => {
    const n = s.w * s.h * 4,
      light = alloc(n);
    const ok = m._sourceLight(
      alloc(bytes),
      bytes.length,
      light,
      s.w,
      s.h,
      s.width,
      s.height,
      alloc(new Float32Array([...job.edit.crop, job.edit.turn])),
    );
    if (ok !== 1)
      throw Error(
        "Cannot calibrate the embedded HDR map. Choose SDR or keep your original.",
      );
    return new Float32Array(m.HEAPU8.slice(light, light + n).buffer);
  });
}
export async function encodeSpecial(job, s, raw, styled, metadata, preview) {
  const { output } = job,
    { w, h } = s;
  const hdr = isHDR(output.type);
  if (hdr && s.light === undefined) s.light = await sourceLight(job, s);
  return run((m, alloc) => {
    const pixels = alloc(styled),
      half = hdr ? alloc(w * h * 8) : 0;
    if (hdr)
      m._expand(
        alloc(raw),
        pixels,
        alloc(s.light),
        w * h,
        output.headroom,
        output.strength,
        half,
        output.sceneScale,
        output.threshold,
        output.transition,
      );
    if (preview) return hdr ? m.HEAPU8.slice(half, half + w * h * 8) : null;
    const meta = alloc(metadata),
      len = metadata?.length || 0;
    const jpeg = output.type === "ultra";
    if (jpeg && (w < 8 || h < 8 || w % 2 || h % 2))
      throw Error("Ultra HDR requires even dimensions of at least 8 pixels.");
    const length = jpeg
      ? m._ultra(
          pixels,
          half,
          w,
          h,
          output.quality,
          output.headroom,
          meta,
          len,
          output.mapScale,
          output.mapQuality,
          output.mapGamma,
          output.preset,
          +output.multi,
        )
      : m._heic(pixels, half, w, h, output.quality, meta, len);
    if (!length) throw Error(m.UTF8ToString(m._message()) || "Encoding failed");
    const start = m._result();
    return new Blob([m.HEAPU8.subarray(start, start + length)], {
      type: jpeg ? "image/jpeg" : "image/heic",
    });
  });
}

export async function applyMatrix(pixels, matrix) {
  return run((m, alloc) => {
    const ptr = alloc(pixels);
    m._coefficients(
      ptr,
      pixels.length / 4,
      alloc(new Float32Array(matrix.flat())),
    );
    pixels.set(m.HEAPU8.subarray(ptr, ptr + pixels.byteLength));
  });
}
export async function encodeJPEG(pixels, w, h, output) {
  return run((m, alloc) => {
    const length = m._jpeg(
      alloc(pixels),
      w,
      h,
      output.quality,
      output.sampling,
      +output.optimize,
      +output.progressive,
    );
    if (!length) throw Error(m.UTF8ToString(m._message()));
    const ptr = m._result();
    return new Blob([m.HEAPU8.subarray(ptr, ptr + length)], {
      type: "image/jpeg",
    });
  });
}
