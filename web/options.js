export const isRaw = (file) =>
  /\.(cr[23w]|nef|arw|dng|raf|raw|rw2|pef|orf|srw|nrw|3fr|iiq|gpr|rwl|rwz|dcr|kdc|mrw|mos|mef|erf|fff|x3f|sr2|srf|dcs|k25|ari|bay|cap|eip|mdc|ptx|pxn|r3d|sti)$/i.test(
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
  avif: "AVIF · 10-bit",
  pq: "HDR AVIF · PQ",
};
// Migrate saved web sessions and recipes without re-enabling legacy encoders.
export function outputType(type) {
  if (type === "heic") return "avif";
  return Object.hasOwn(formats, type) ? type : "jpeg";
}
export const hdrDefaults = {
  strength: 1,
  headroom: 4,
  sceneScale: 4,
  threshold: 0.65,
  transition: 0.35,
  mapScale: 4,
  mapQuality: 85,
  mapGamma: 1,
  preset: 1,
  multi: true,
};
export const jpegDefaults = { sampling: 2, optimize: true, progressive: false };
export const family = (type) =>
  type === "ultra" ? "jpeg" : type === "pq" ? "avif" : type;
export const matrix = () => Array.from({ length: 13 }, () => [0, 0, 0]);
export const hdrControls = [
  ["strength", "Highlight boost", 0, 2, 0.01],
  ["headroom", "Maximum headroom", 1.1, 8, 0.01],
  ["sceneScale", "RAW scene scale", 1, 8, 0.01],
  ["threshold", "Highlight threshold", 0.05, 2, 0.01],
  ["transition", "Transition width", 0.05, 2, 0.01],
  ["mapScale", "Gain map downsample", 1, 128, 1],
  ["mapQuality", "Gain map quality", 1, 100, 1],
  ["mapGamma", "Gain map gamma", 0.01, 10, 0.01],
];
export const isHDR = (type) => type === "ultra" || type === "pq";
export const special = (type) => isHDR(type) || type === "avif";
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
