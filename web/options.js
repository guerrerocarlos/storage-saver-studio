export const isRaw = (file) =>
  /\.(cr[23]|nef|arw|dng|raf|raw|rw2|pef|orf|srw|nrw|3fr|iiq)$/i.test(
    file.name,
  );
export const development = {
  raw: true,
  whiteBalance: 0,
  autoBright: true,
  demosaic: 3,
  highlightsMode: 0,
  rawEV: 0,
  preserve: 0,
  denoise: 0,
  median: 0,
  fbdd: 0,
};
export const formats = {
  jpeg: "JPEG",
  ultra: "Ultra HDR JPEG",
  heic: "HEIC · 10-bit",
  pq: "HDR HEIC · PQ",
  webp: "WebP",
  png: "PNG",
};
export const hdrDefaults = { strength: 1, headroom: 4 };
export const isHDR = (type) => type === "ultra" || type === "pq";
export const special = (type) => isHDR(type) || type === "heic";
export function validateRaw(edit) {
  for (const [key, max] of Object.entries({
    whiteBalance: 2,
    demosaic: 3,
    highlightsMode: 9,
    preserve: 100,
    denoise: 100,
    median: 5,
    fbdd: 2,
  })) {
    const v = edit[key];
    if (!Number.isInteger(v) || v < 0 || v > max)
      throw Error("Invalid RAW setting");
  }
  if (!Number.isFinite(edit.rawEV) || Math.abs(edit.rawEV) > 2)
    throw Error("Invalid RAW exposure");
}
