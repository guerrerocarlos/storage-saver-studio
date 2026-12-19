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

// LibRaw has already parsed the source. Keep only fields that describe the
// capture, never its sensor layout, maker data or embedded preview geometry.
export function rawProperties(m) {
  const tiff = {},
    tags = {},
    GPS = {};
  const text = (dict, key, value) => {
    if (typeof value === "string" && /^[\x20-\x7e]{1,512}$/.test(value.trim()))
      dict[key] = value.trim();
  };
  const fraction = (v) => {
    const scale = Math.min(1000000, Math.floor(0xffffffff / v));
    return [Math.round(v * scale), scale];
  };
  text(tiff, 271, m.camera_make);
  text(tiff, 272, m.camera_model);
  text(tiff, 270, m.desc);
  text(tiff, 315, m.artist);
  text(tiff, 305, m.software);
  text(tags, 42033, m.shootinginfo?.BodySerial);
  text(tags, 42035, m.lens?.LensMake);
  text(tags, 42036, m.lens?.Lens);
  text(tags, 42037, m.lens?.LensSerial);
  for (const [key, v] of [
    [33434, m.shutter],
    [33437, m.aperture],
    [37386, m.focal_len],
  ])
    if (v >= 0.000001 && v < 1000000) tags[key] = fraction(v);
  for (const [key, v] of [
    [34855, m.iso_speed],
    [41989, m.lens?.FocalLengthIn35mmFormat],
  ])
    if (v >= 1 && v <= 65535) tags[key] = Math.round(v);
  if (m.lens) {
    const { MinFocal, MaxFocal, MaxAp4MinFocal, MaxAp4MaxFocal } = m.lens;
    const values = [MinFocal, MaxFocal, MaxAp4MinFocal, MaxAp4MaxFocal];
    if (values.every((v) => v > 0 && v < 1000000))
      tags[42034] = values.map(fraction);
  }
  // LibRaw interprets the camera clock in local time. Restore that wall
  // time without inventing a time zone for the original photo.
  const date = new Date(m.timestamp * 1000);
  if (m.timestamp > 0 && date.getFullYear() <= 9999) {
    const two = (v) => String(v).padStart(2, "0");
    const day = [date.getFullYear(), date.getMonth() + 1, date.getDate()];
    const time = [date.getHours(), date.getMinutes(), date.getSeconds()];
    tags[36867] = day.map(two).join(":") + " " + time.map(two).join(":");
  }
  const g = m.gps_data;
  const valid = (a, max) =>
    a?.length === 3 &&
    a.every((v, i) => Number.isFinite(v) && v >= 0 && (i ? v < 60 : v <= max));
  if (
    g?.gpsparsed &&
    ["N", "S"].includes(g.latref) &&
    ["E", "W"].includes(g.longref) &&
    valid(g.latitude, 90) &&
    valid(g.longitude, 180)
  ) {
    GPS[1] = g.latref;
    GPS[2] = g.latitude.map(fraction);
    GPS[3] = g.longref;
    GPS[4] = g.longitude.map(fraction);
    if (
      (g.altref === 0 || g.altref === 1) &&
      g.altitude >= 0 &&
      g.altitude < 100000
    ) {
      GPS[5] = g.altref;
      GPS[6] = fraction(g.altitude);
    }
  }
  return { "0th": tiff, Exif: tags, GPS };
}

export async function exifBytes(file, width, height, raw) {
  if (!raw && !/\.jpe?g$/i.test(file.name)) return null;
  const src = raw ?? exif.load(await binary(file));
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
          41987, 41989, 42032, 42033, 42034, 42035, 42036, 42037,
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
export async function withMetadata(file, { blob, width, height, rawMetadata }) {
  const data = await exifBytes(file, width, height, rawMetadata);
  if (!data) return blob;
  const bytes = exif.insert(
    Array.from(data, (b) => String.fromCharCode(b)).join(""),
    await binary(blob),
  );
  return new Blob([Uint8Array.from(bytes, (v) => v.charCodeAt(0))], {
    type: blob.type,
  });
}
