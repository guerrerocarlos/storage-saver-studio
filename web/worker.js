import { colorRanges } from "./color.js";
import init from "libraw-wasm-nothread/dist/libraw.js";
import wasm from "libraw-wasm-nothread/dist/libraw.wasm";
import exif from "piexifjs";
import { zipSync, strToU8 } from "fflate";

let engine, cache;
function surface(w, h) {
  const ctx = new OffscreenCanvas(w, h).getContext("2d", {
    willReadFrequently: true,
  });
  if (!ctx) throw Error("Not enough memory for this image");
  return ctx;
}
async function decode(file, small = false) {
  if (
    !/\.(cr[23]|nef|arw|dng|raf|raw|rw2|pef|orf|srw|nrw|3fr|iiq)$/i.test(
      file.name,
    )
  )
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
      useCameraWb: true,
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
  const key = JSON.stringify([id, crop, turn, edge]);
  if (cache?.key === key) return cache;
  cache?.original.close();
  cache = null;
  const src = await decode(file, job.thumbnail);
  try {
    const { width, height } = src;
    const [W, H] = turn % 2 ? [height, width] : [width, height];
    const [x, y, cw, ch] = crop;
    const fw = Math.max(1, Math.round(W * cw)),
      fh = Math.max(1, Math.round(H * ch));
    const [w, h] = fit(fw, fh, edge);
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
    return (cache = {
      key,
      width,
      height,
      fw,
      fh,
      w,
      h,
      original: c.canvas.transferToImageBitmap(),
    });
  } finally {
    src.close();
  }
}
const linear = Float32Array.from({ length: 256 }, (_, i) =>
  i <= 10 ? i / 3294.6 : ((i / 255 + 0.055) / 1.055) ** 2.4,
);
const gamma = Uint8ClampedArray.from(
  { length: 16385 },
  (_, i) =>
    255 *
    (i < 52 ? (12.92 * i) / 16384 : 1.055 * (i / 16384) ** (1 / 2.4) - 0.055),
);
const encode = (v) =>
  gamma[Math.max(0, Math.min(16384, Math.round(v * 16384)))];
function toneTable(points) {
  let j = 1;
  return Uint8ClampedArray.from({ length: 256 }, (_, x) => {
    while (x > points[j][0]) j++;
    let [a, b] = points[j - 1],
      [c, d] = points[j];
    return b + ((x - a) * (d - b)) / (c - a);
  });
}
function adjust(c, e) {
  const { width: w, height: h } = c.canvas;
  const light = e.enabled && e.light,
    color = e.enabled && e.color;
  const detail = e.enabled && e.detail ? e.sharpen - e.smooth : 0;
  const curves = e.curves && e.points.some(([x, y]) => x !== y);
  const exposure = light ? 2 ** e.exposure : 1,
    contrast = light ? 1 + e.contrast / 100 : 1;
  const warmth = color ? e.warmth / 250 : 0,
    tint = color ? e.tint / 250 : 0;
  const sat = color ? e.saturation / 100 : 0,
    vib = color ? e.vibrance / 100 : 0;
  const sectors =
    e.enabled && e.ranges && e.sectors.some((row) => row.some(Boolean))
      ? e.sectors
      : null;
  const basic =
    exposure !== 1 ||
    contrast !== 1 ||
    warmth ||
    tint ||
    (light && (e.highlights || e.shadows || e.whites || e.blacks));
  if (!basic && !curves && !detail && !sat && !vib && !sectors) return;
  const pixels = c.getImageData(0, 0, w, h),
    p = pixels.data;
  if (basic) {
    // Map luminance to a linear gain once per bin, keeping neutrals neutral.
    const gains = Float32Array.from({ length: 4097 }, (_, i) => {
      const y = Math.max(i / 4096, 0.0001),
        s = Math.sqrt(y);
      const ev = light
        ? (e.shadows * (1 - s) ** 3 +
            e.highlights * s ** 3 +
            e.whites * y ** 4 +
            e.blacks * (1 - s) ** 8) /
          75
        : 0;
      return exposure * 2 ** ev * (y / 0.18) ** (contrast - 1);
    });
    for (let i = 0; i < p.length; i += 4) {
      let r = linear[p[i]] * (1 + warmth),
        g = linear[p[i + 1]] * (1 - tint),
        b = linear[p[i + 2]] * (1 - warmth);
      const y = 0.2126 * r + 0.7152 * g + 0.0722 * b;
      const k = gains[Math.min(4096, Math.round(y * 4096))];
      p[i] = encode(k * r);
      p[i + 1] = encode(k * g);
      p[i + 2] = encode(k * b);
    }
  }
  if (sat || vib || sectors) colorRanges(p, linear, encode, sat, vib, sectors);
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
  c.putImageData(pixels, 0, 0);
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
  adjust(c, edit);
  const [width, height] = fit(s.fw, s.fh, edge);
  if (preview && job.draft) {
    const shown = c.canvas.transferToImageBitmap(),
      original = await createImageBitmap(s.original);
    return {
      shown,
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
  const original = await createImageBitmap(s.original);
  const plot = scope(job.eye ? original : shown, job.scope);
  const mini = surface(...fit(s.w, s.h, 220));
  mini.drawImage(shown, 0, 0, mini.canvas.width, mini.canvas.height);
  return {
    shown,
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
async function binary(blob) {
  return new Promise((resolve, reject) => {
    const r = new FileReader();
    r.onload = () => resolve(r.result);
    r.onerror = reject;
    r.readAsBinaryString(blob);
  });
}
async function withMetadata(file, { blob, width, height }) {
  if (!/\.jpe?g$/i.test(file.name)) return blob;
  const src = exif.load(await binary(file));
  const pick = (dict, keys) =>
    Object.fromEntries(
      keys.filter((k) => dict[k] != null).map((k) => [k, dict[k]]),
    );
  const clean = {
    "0th": {
      ...pick(src["0th"], [270, 271, 272, 305, 306, 315, 33432]),
      274: 1,
    },
    Exif: {
      ...pick(
        src.Exif,
        [
          33434, 33437, 34850, 34855, 36867, 36868, 37377, 37378, 37379, 37380,
          37381, 37383, 37384, 37385, 37386, 37510, 37520, 37521, 37522, 41986,
          41987, 41989, 42032, 42033, 42035, 42036, 42037,
        ],
      ),
      40962: width,
      40963: height,
      40961: 1,
    },
    GPS: src.GPS,
  };
  const bytes = exif.insert(exif.dump(clean), await binary(blob));
  return new Blob([Uint8Array.from(bytes, (v) => v.charCodeAt(0))], {
    type: blob.type,
  });
}
async function save(jobs) {
  const entries = Object.create(null);
  for (const job of jobs) {
    const { file, output } = job;
    const result = await render(job, false);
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
    const ext = output.type === "jpeg" ? "jpg" : output.type;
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
      [result.shown, result.original, result.plot].filter(Boolean),
    );
  } catch (err) {
    postMessage({ error: err.message || "Cannot decode this file" });
  }
};
