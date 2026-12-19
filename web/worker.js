import { photoName, exportTarget } from "./export-name.js";
import { toneCurve } from "./tone.js";
import { scope } from "./scope.js";
import {
  creative,
  encodeSpecial,
  encodeJPEG,
  applyMatrix,
} from "./processing.js";
import { isRaw, development, isHDR, special } from "./options.js";
import { exifBytes, jpegTime, rawProperties, withMetadata } from "./metadata.js";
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
async function decode(file, small, options, job) {
  if (!isRaw(file)) {
    try {
      // EXIF orientation is the default. Qt 6.4 rejects the explicit "from-image" option.
      return await createImageBitmap(file);
    } catch {
      throw Error("This browser could not decode the source image.");
    }
  }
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
    if (job?.exporting && job.output.metadata) {
      try {
        job.rawMetadata = rawProperties(decoder.metadata(true));
      } catch {
        // A readable RAW can have an unsupported metadata block.
      }
    } else if (job?.readTime) {
      try {
        const seconds = decoder.metadata(false)?.timestamp;
        if (Number.isFinite(seconds) && seconds > 0)
          job.captureTime = seconds * 1000;
      } catch {
        // Some RAW formats lack a readable metadata block.
      }
    }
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
    job.output?.box,
    raw,
    job.output?.type === "ultra",
    Boolean(job.exporting && job.output?.metadata && isRaw(file)),
  ]);
  if (cache?.key === key) return cache;
  cache?.neutral?.close();
  cache?.original.close();
  cache = null;
  const src = await decode(file, job.thumbnail, raw, job);
  try {
    const { width, height } = src;
    const [W, H] = turn % 2 ? [height, width] : [width, height];
    const [x, y, cw, ch] = crop;
    const fw = Math.max(1, Math.round(W * cw)),
      fh = Math.max(1, Math.round(H * ch));
    const box = job.thumbnail ? null : job.output?.box;
    const limit = box
      ? Math.max(fw, fh) * Math.min(box[0] / fw, box[1] / fh)
      : Infinity;
    let [w, h] = fit(fw, fh, Math.min(edge, limit));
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
      rawMetadata: job.rawMetadata,
      limit,
      neutral,
    });
  } finally {
    src.close();
  }
}
async function adjust(c, e, draft) {
  const { width: w, height: h } = c.canvas;
  const detail = e.enabled && e.detail ? e.sharpen - e.smooth : 0;
  const curves = e.curves && e.points.some(([x, y]) => x !== y);
  const pixels = c.getImageData(0, 0, w, h),
    p = pixels.data;
  const backend = await creative(p, e, draft);
  if (curves) {
    const tone = toneCurve(e.points, e.smoothCurve);
    const lut = Uint8ClampedArray.from({ length: 256 }, (_, x) => tone(x));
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
  const rgb = e.curves && e.matrix?.some((row) => row.some(Boolean));
  if (rgb) await applyMatrix(p, e.matrix);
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
  if (backend !== "Neutral" || rgb || curves || detail)
    c.putImageData(pixels, 0, 0);
  return { backend, p };
}
async function render(job, preview) {
  const { output, edit } = job,
    edge = output.edge || Infinity;
  const s = await sample(job, preview ? Math.min(1440, edge) : edge);
  const c = surface(s.w, s.h);
  c.drawImage(s.original, 0, 0);
  const raw = isHDR(output.type) ? c.getImageData(0, 0, s.w, s.h).data : null;
  const { backend, p } = await adjust(c, edit, job.draft);
  let [width, height] = fit(s.fw, s.fh, Math.min(edge, s.limit));
  if (output.type === "ultra") {
    width -= width % 2;
    height -= height % 2;
  }
  let blob, hdr;
  const draft = preview && job.draft;
  if (special(output.type)) {
    if (!preview || (job.encoded && !draft)) {
      const metadata =
        !preview && output.metadata
          ? await exifBytes(job.file, width, height, s.rawMetadata)
          : null;
      blob = await encodeSpecial(job, s, raw, p, metadata, false);
    } else if (isHDR(output.type))
      hdr = await encodeSpecial(job, s, raw, p, null, true);
  } else if (output.type !== "jpeg") {
    throw Error("Choose JPEG or AVIF.");
  } else if (!draft) {
    blob = await encodeJPEG(p, s.w, s.h, output);
  }
  if (!preview) return { blob, width, height, rawMetadata: s.rawMetadata };
  let shown,
    codecUnavailable = false;
  if (job.encoded && blob) {
    try {
      shown = await createImageBitmap(blob);
    } catch {
      codecUnavailable = true;
    }
  }
  shown ??= c.canvas.transferToImageBitmap();
  const original = await createImageBitmap(s.neutral || s.original);
  const plot = scope(job.eye ? original : shown, job);
  let thumb;
  if (!draft) {
    const mini = surface(...fit(s.w, s.h, 220));
    mini.drawImage(shown, 0, 0, mini.canvas.width, mini.canvas.height);
    thumb = await mini.canvas.convertToBlob({ type: "image/jpeg" });
  }
  return {
    shown,
    backend,
    hdr,
    original,
    plot,
    thumb,
    width,
    height,
    sw: s.width,
    sh: s.height,
    codecUnavailable,
    estimate: blob
      ? Math.round((blob.size * width * height) / (s.w * s.h))
      : null,
  };
}
async function save(jobs) {
  let completed=0;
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
    const name = photoName(job, entries);
    postMessage({progress:++completed});
    if (jobs.length === 1 && !output.sidecar) return { blob, name };
    entries[name] = new Uint8Array(await blob.arrayBuffer());
    if (output.sidecar)
      entries[name + ".json"] = strToU8(
        JSON.stringify({ studio_web: 1, edit: job.edit, output }, null, 2),
      );
  }
  return {
    name: exportTarget(jobs).name,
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
    } else {
      result = await render(job, true);
      if (job.originalThumb && result.original) {
        const mini = surface(
          ...fit(result.original.width, result.original.height, 220),
        );
        mini.drawImage(
          result.original,
          0,
          0,
          mini.canvas.width,
          mini.canvas.height,
        );
        result.originalThumb = await mini.canvas.convertToBlob({
          type: "image/jpeg",
        });
      }
    }
    if (job.readTime)
      result.captureTime =
        job.captureTime ?? (await jpegTime(job.file)) ?? job.file.lastModified;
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
