import { creative, encodeSpecial } from "./processing.js";
import { isRaw, development, isHDR, special } from "./options.js";
import { exifBytes, withMetadata } from "./metadata.js";
import init from "libraw-wasm-nothread/dist/libraw.js";
import wasm from "libraw-wasm-nothread/dist/libraw.wasm";

import { zipSync, strToU8 } from "fflate";

let engine, cache;
function surface(w, h) {
  const ctx = new OffscreenCanvas(w, h).getContext("2d", {
    willReadFrequently: true,
  });
  if (!ctx) throw Error("Not enough memory for this image");
  return ctx;
}
async function decode(file, small, options) {
  if (!isRaw(file))
    return createImageBitmap(file, { imageOrientation: "from-image" });
  engine ??= await init({
    instantiateWasm(imports, ready) {
      ready(new WebAssembly.Instance(new WebAssembly.Module(wasm), imports));
    },
  });
  const decoder = new engine.LibRaw();
  try {
    decoder.open(new Uint8Array(await file.arrayBuffer()), {
      halfSize: small,
      useCameraWb: options.whiteBalance === 0,
      useAutoWb: options.whiteBalance === 1,
      userQual: options.demosaic,
      highlight: options.highlightsMode,
      noAutoBright: !options.autoBright,
      expCorrec: options.rawEV !== 0,
      expShift: 2 ** options.rawEV,
      expPreser: options.preserve / 100,
      threshold: options.denoise,
      medPasses: options.median,
      fbddNoiserd: options.fbdd,
      outputColor: 1,
      outputBps: 8,
      gamm: [1 / 2.4, 12.92],
    });
    const raw = decoder.imageData();
    if (!raw || raw.colors !== 3 || raw.bits !== 8)
      throw Error("Unsupported RAW format");
    const { width, height, data } = raw;
    const rgba = new ImageData(width, height);
    for (let i = 0, j = 0; i < rgba.data.length; i += 4, j += 3) {
      rgba.data[i] = data[j];
      rgba.data[i + 1] = data[j + 1];
      rgba.data[i + 2] = data[j + 2];
      rgba.data[i + 3] = 255;
    }
    return createImageBitmap(rgba);
  } finally {
    decoder.delete();
  }
}
function fit(w, h, edge) {
  const scale = Math.min(1, edge / Math.max(w, h));
  return [
    Math.max(1, Math.round(w * scale)),
    Math.max(1, Math.round(h * scale)),
  ];
}
async function sample(job, edge) {
  const {
    file,
    id,
    edit: { crop, turn },
  } = job;
  const raw = { ...development };
  if (isRaw(file) && job.edit.enabled && job.edit.raw)
    for (const k in raw) raw[k] = job.edit[k];
  const key = JSON.stringify([
    id,
    crop,
    turn,
    edge,
    raw,
    job.output?.type === "ultra",
  ]);
  if (cache?.key === key) return cache;
  cache?.neutral?.close();
  cache?.original.close();
  cache = null;
  const src = await decode(file, job.thumbnail, raw);
  try {
    const { width, height } = src;
    const [W, H] = turn % 2 ? [height, width] : [width, height];
    const [x, y, cw, ch] = crop;
    const fw = Math.max(1, Math.round(W * cw)),
      fh = Math.max(1, Math.round(H * ch));
    let [w, h] = fit(fw, fh, edge);
    if (job.output?.type === "ultra" && !job.thumbnail) {
      w -= w % 2;
      h -= h % 2;
      if (w < 8 || h < 8) throw Error("Image too small for Ultra HDR");
    }
    if (w * h > 64000000 || Math.max(w, h) > 16384)
      throw Error("Image too large. Choose a smaller output size.");
    const c = surface(w, h);
    c.fillStyle = "white";
    c.fillRect(0, 0, w, h);
    c.imageSmoothingQuality = "high";
    c.scale(w / (W * cw), h / (H * ch));
    c.translate(W * (0.5 - x), H * (0.5 - y));
    c.rotate((turn * Math.PI) / 2);
    c.drawImage(src, -width / 2, -height / 2);
    const original = c.canvas.transferToImageBitmap();
    let neutral;
    if (
      !job.jobs &&
      !job.thumbnail &&
      !job.exporting &&
      JSON.stringify(raw) !== JSON.stringify(development)
    ) {
      src.close();
      const base = await decode(file, false, development);
      try {
        c.drawImage(base, -width / 2, -height / 2);
        neutral = c.canvas.transferToImageBitmap();
      } finally {
        base.close();
      }
    }
    return (cache = {
      key,
      width,
      height,
      fw,
      fh,
      w,
      h,
      original,
      neutral,
    });
  } finally {
    src.close();
  }
}
function toneTable(points) {
  let j = 1;
  return Uint8ClampedArray.from({ length: 256 }, (_, x) => {
    while (x > points[j][0]) j++;
    let [a, b] = points[j - 1],
      [c, d] = points[j];
    return b + ((x - a) * (d - b)) / (c - a);
  });
}
async function adjust(c, e, draft) {
  const { width: w, height: h } = c.canvas;
  const detail = e.enabled && e.detail ? e.sharpen - e.smooth : 0;
  const curves = e.curves && e.points.some(([x, y]) => x !== y);
  const pixels = c.getImageData(0, 0, w, h),
    p = pixels.data;
  const backend = await creative(p, e, draft);
  if (curves) {
    const lut = toneTable(e.points);
    for (let i = 0; i < p.length; i += 4) {
      const l = Math.round(
          0.2126 * p[i] + 0.7152 * p[i + 1] + 0.0722 * p[i + 2],
        ),
        delta = lut[l] - l;
      p[i] += delta;
      p[i + 1] += delta;
      p[i + 2] += delta;
    }
  }
  if (detail) {
    const src = p.slice(),
      stride = w * 4;
    for (let y = 1; y < h - 1; y++)
      for (let x = 1; x < w - 1; x++)
        for (let n = 0; n < 3; n++) {
          const i = y * stride + x * 4 + n;
          p[i] +=
            (detail / 100) *
            (src[i] -
              (src[i - 4] + src[i + 4] + src[i - stride] + src[i + stride]) /
                4);
        }
  }
  if (backend !== "Neutral" || curves || detail) c.putImageData(pixels, 0, 0);
  return { backend, p };
}
function scope(canvas, mode) {
  if (mode === "None") return;
  const c = surface(600, 192);
  c.fillStyle = "#101113";
  c.fillRect(0, 0, 600, 192);
  c.strokeStyle = "#303133";
  c.lineWidth = 1;
  for (let x = 0; x <= 600; x += mode === "RGB parade" ? 100 : 150)
    c.strokeRect(x, 0, 0, 192);
  for (let y = 48; y < 192; y += 48) c.strokeRect(0, y, 600, 0);
  const thumb = surface(400, 240);
  thumb.drawImage(canvas, 0, 0, 400, 240);
  const p = thumb.getImageData(0, 0, 400, 240).data;
  const colors = ["#f16e68", "#6bd794", "#679fee"];
  if (mode === "Histogram") {
    const bins = colors.map(() => new Uint32Array(256));
    for (let i = 0; i < p.length; i += 4)
      for (let j = 0; j < 3; j++) bins[j][p[i + j]]++;
    const peak = Math.max(1, ...bins.map((b) => Math.max(...b.slice(2, 254))));
    c.globalCompositeOperation = "screen";
    bins.forEach((b, j) => {
      c.beginPath();
      c.moveTo(0, 192);
      for (let x = 0; x < 256; x++)
        c.lineTo(
          (x * 600) / 255,
          192 -
            180 *
              Math.sqrt(
                (b[Math.max(0, x - 1)] + 2 * b[x] + b[Math.min(255, x + 1)]) /
                  (4 * peak),
              ),
        );
      c.lineTo(600, 192);
      c.strokeStyle = colors[j];
      c.lineWidth = 1.7;
      c.stroke();
      c.fillStyle = colors[j] + "91";
      c.fill();
    });
  } else {
    if (mode === "Vectorscope") {
      c.beginPath();
      c.arc(300, 96, 94, 0, 2 * Math.PI);
      c.stroke();
    }
    c.globalAlpha = 0.1;
    for (let i = 0; i < p.length; i += 4) {
      const r = p[i],
        g = p[i + 1],
        b = p[i + 2],
        l = 0.2126 * r + 0.7152 * g + 0.0722 * b,
        x = (i / 4) % 400;
      if (mode === "RGB parade") {
        for (let j = 0; j < 3; j++) {
          c.fillStyle = colors[j];
          c.fillRect(x / 2 + j * 200, 190 - p[i + j] * 0.74, 2, 2);
        }
      } else {
        c.fillStyle = "#eee";
        if (mode === "Vectorscope")
          c.fillRect(300 + (b - l) * 0.39, 96 - (r - l) * 0.46, 2, 2);
        else c.fillRect(x * 1.5, 190 - l * 0.74, 2, 2);
      }
    }
  }
  return c.canvas.transferToImageBitmap();
}
async function render(job, preview) {
  const { output, edit } = job,
    edge = output.edge || Infinity;
  const s = await sample(job, preview ? Math.min(1440, edge) : edge);
  const c = surface(s.w, s.h);
  c.drawImage(s.original, 0, 0);
  const raw = isHDR(output.type) ? c.getImageData(0, 0, s.w, s.h).data : null;
  const { backend, p } = await adjust(c, edit, job.draft);
  let [width, height] = fit(s.fw, s.fh, edge);
  if (output.type === "ultra") {
    width -= width % 2;
    height -= height % 2;
  }
  if (special(output.type)) {
    const metadata =
      !preview && output.metadata
        ? await exifBytes(job.file, width, height)
        : null;
    const result = await encodeSpecial(job, s, raw, p, metadata, preview);
    if (!preview) return { blob: result, width, height };
    const shown = c.canvas.transferToImageBitmap(),
      original = await createImageBitmap(s.neutral || s.original);
    const mini = surface(...fit(s.w, s.h, 220));
    mini.drawImage(shown, 0, 0, mini.canvas.width, mini.canvas.height);
    return {
      shown,
      original,
      backend,
      hdr: result,
      plot: scope(job.eye ? original : shown, job.scope),
      width,
      height,
      sw: s.width,
      sh: s.height,
      thumb: job.draft
        ? null
        : await mini.canvas.convertToBlob({ type: "image/jpeg" }),
    };
  }
  if (preview && job.draft) {
    const shown = c.canvas.transferToImageBitmap(),
      original = await createImageBitmap(s.neutral || s.original);
    return {
      shown,
      backend,
      original,
      plot: scope(job.eye ? original : shown, job.scope),
      width,
      height,
      sw: s.width,
      sh: s.height,
    };
  }
  const type = "image/" + output.type;
  const blob = await c.canvas.convertToBlob({
    type,
    quality: output.quality / 100,
  });
  if (blob.type !== type)
    throw Error("This browser cannot encode " + output.type);
  if (!preview) return { blob, width, height };
  const shown = job.encoded
    ? await createImageBitmap(blob)
    : c.canvas.transferToImageBitmap();
  const original = await createImageBitmap(s.neutral || s.original);
  const plot = scope(job.eye ? original : shown, job.scope);
  const mini = surface(...fit(s.w, s.h, 220));
  mini.drawImage(shown, 0, 0, mini.canvas.width, mini.canvas.height);
  return {
    shown,
    backend,
    original,
    plot,
    width,
    height,
    sw: s.width,
    sh: s.height,
    estimate: Math.round((blob.size * width * height) / (s.w * s.h)),
    thumb: await mini.canvas.convertToBlob({ type: "image/jpeg" }),
  };
}
async function save(jobs) {
  const entries = Object.create(null);
  for (const job of jobs) {
    const { file, output } = job;
    const result = await render({ ...job, exporting: true }, false);
    let blob = result.blob;
    if (output.metadata && output.type === "jpeg") {
      try {
        blob = await withMetadata(file, result);
      } catch {
        throw Error(
          "Could not copy EXIF. Disable metadata in Output to retry.",
        );
      }
    }
    const base =
      file.name.replace(/\.[^.]+$/, "").replace(/[^\p{L}\p{N} _-]/gu, "_") ||
      "Photo";
    const ext = ["jpeg", "ultra"].includes(output.type)
      ? "jpg"
      : output.type === "pq"
        ? "heic"
        : output.type;
    let n = 1,
      name = base + "-edited." + ext;
    while (entries[name]) name = base + "-edited-" + ++n + "." + ext;
    if (jobs.length === 1 && !output.sidecar) return { blob, name };
    entries[name] = new Uint8Array(await blob.arrayBuffer());
    if (output.sidecar)
      entries[name + ".json"] = strToU8(
        JSON.stringify({ studio_web: 1, edit: job.edit, output }, null, 2),
      );
  }
  return {
    name: "Studio-exports.zip",
    blob: new Blob([zipSync(entries, { level: 0 })], {
      type: "application/zip",
    }),
  };
}
self.onmessage = async ({ data: job }) => {
  try {
    let result;
    if (job.reference) {
      const s = await sample(job, 1440);
      result = { original: s.original };
    } else if (job.jobs) result = await save(job.jobs);
    else if (job.thumbnail) {
      const s = await sample(job, 220);
      const c = surface(s.w, s.h);
      c.drawImage(s.original, 0, 0);
      result = { thumb: await c.canvas.convertToBlob({ type: "image/jpeg" }) };
    } else result = await render(job, true);
    postMessage(
      result,
      [result.shown, result.original, result.plot, result.hdr?.buffer].filter(
        Boolean,
      ),
    );
  } catch (err) {
    postMessage({ error: err.message || "Cannot decode this file" });
  }
};
