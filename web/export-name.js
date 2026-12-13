export function photoName({ file, output }, entries = {}) {
  const base =
    file.name.replace(/\.[^.]+$/, "").replace(/[^\p{L}\p{N} _-]/gu, "_") ||
    "Photo";
  const ext = ["jpeg", "ultra"].includes(output.type) ? "jpg" : "avif";
  let n = 1,
    name = base + "-edited." + ext;
  while (entries[name]) name = base + "-edited-" + ++n + "." + ext;

  return name;
}

export function exportTarget(jobs) {
  if (jobs.length !== 1 || jobs[0].output.sidecar)
    return {
      name: "Studio-exports.zip",
      type: "application/zip",
      extension: "zip",
    };
  const name = photoName(jobs[0]);
  return name.endsWith(".jpg")
    ? { name, type: "image/jpeg", extension: "jpg" }
    : { name, type: "image/avif", extension: "avif" };
}
