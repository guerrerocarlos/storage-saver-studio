// OKLab coefficients and wraparound sector interpolation follow NativeImage.mm.
// The browser works on sRGB preview rasters, so results can differ by rounding.
export function colorRanges(p, linear, encode, sat, vib, sectors) {
  for (let i = 0; i < p.length; i += 4) {
    const r = linear[p[i]],
      g = linear[p[i + 1]],
      b = linear[p[i + 2]];
    let l = Math.cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b);
    let m = Math.cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b);
    let s = Math.cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b);
    let L = 0.2104542553 * l + 0.793617785 * m - 0.0040720468 * s;
    let a = 1.9779984951 * l - 2.428592205 * m + 0.4505937099 * s;
    let z = 0.0259040371 * l + 0.7827717662 * m - 0.808675766 * s;
    let c = Math.sqrt(a * a + z * z);
    if (c < 0.0001) continue;
    const factor = Math.max(
      0,
      1 + Math.min(1, c / 0.018) * (sat + vib * Math.max(0, 1 - c / 0.2)),
    );
    a *= factor;
    z *= factor;
    c *= factor;
    if (sectors) {
      let angle = Math.atan2(z, a);
      const pos = ((angle < 0 ? angle + 2 * Math.PI : angle) * 6) / Math.PI;
      const j = Math.floor(pos),
        f = pos - j,
        u = sectors[j % 12],
        v = sectors[(j + 1) % 12];
      const gate = Math.min(1, c / 0.035);
      c *= 1 + (gate * (u[0] * (1 - f) + v[0] * f)) / 100;
      L = Math.min(
        1,
        Math.max(0, L + (gate * (u[1] * (1 - f) + v[1] * f)) / 100),
      );
      angle += (gate * (u[2] * (1 - f) + v[2] * f) * Math.PI) / 180;
      a = c * Math.cos(angle);
      z = c * Math.sin(angle);
    }
    l = L + 0.3963377774 * a + 0.2158037573 * z;
    m = L - 0.1055613458 * a - 0.0638541728 * z;
    s = L - 0.0894841775 * a - 1.291485548 * z;
    l *= l * l;
    m *= m * m;
    s *= s * s;
    p[i] = encode(4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s);
    p[i + 1] = encode(-1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s);
    p[i + 2] = encode(-0.0041960863 * l - 0.7034186147 * m + 1.707614701 * s);
  }
}
