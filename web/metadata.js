import exif from "piexifjs";
export async function binary(blob) {
  return new Promise((resolve, reject) => {
    const r = new FileReader();
    r.onload = () => resolve(r.result);
    r.onerror = reject;
    r.readAsBinaryString(blob);
  });
}
// A JPEG APP1 segment is at most 64 KiB. Read a bounded prefix so
// thumbnail sorting never needs a second full image in memory.
export async function jpegTime(file) {
  if (!/\.jpe?g$/i.test(file.name) && file.type !== "image/jpeg") return;
  try {
    const data = exif.load(await binary(file.slice(0, 256 * 1024)));
    const tags = data.Exif;
    for (const [value, sub, zone] of [
      [tags[36867], tags[37521], tags[36881]],
      [tags[36868], tags[37522], tags[36882]],
      [data["0th"][306], tags[37520], tags[36880]],
    ]) {
      const match = /^(\d{4}):(\d\d):(\d\d) (\d\d:\d\d:\d\d)$/.exec(value);
      if (!match) continue;
      const [, year, month, day, clock] = match;
      const ms = String(sub ?? "")
        .slice(0, 3)
        .padEnd(3, "0");
      const offset = /^[+-]\d\d:\d\d$/.test(zone) ? zone : "";
      const t = Date.parse(
        year + "-" + month + "-" + day + "T" + clock + "." + ms + offset,
      );
      if (Number.isFinite(t)) return t;
    }
  } catch {
    // A missing or malformed EXIF block must not prevent a preview.
  }
}

export async function exifBytes(file, width, height) {
  if (!/\.jpe?g$/i.test(file.name)) return null;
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
  return Uint8Array.from(exif.dump(clean), (v) => v.charCodeAt(0));
}
export async function withMetadata(file, { blob, width, height }) {
  const data = await exifBytes(file, width, height);
  if (!data) return blob;
  const bytes = exif.insert(
    Array.from(data, (b) => String.fromCharCode(b)).join(""),
    await binary(blob),
  );
  return new Blob([Uint8Array.from(bytes, (v) => v.charCodeAt(0))], {
    type: blob.type,
  });
}
