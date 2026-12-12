// Shape-preserving cubic Hermite interpolation, matching CurveMath.swift.
// Both the editor and the preview/export worker evaluate the same function.
// Old sessions keep their straight segments until the first luminance edit.
export function toneCurve(points, smooth = true) {
  const last = points.length - 1;
  const h = [],
    d = [];
  for (let i = 0; i < last; i++) {
    h.push(points[i + 1][0] - points[i][0]);
    d.push((points[i + 1][1] - points[i][1]) / h[i]);
  }
  const tangent = new Array(points.length).fill(0);
  function endpoint(a, b) {
    const slope = d[a] + (h[a] / (h[a] + h[b])) * (d[a] - d[b]);
    if (slope * d[a] <= 0) return 0;
    return Math.abs(slope) > 3 * Math.abs(d[a]) ? 3 * d[a] : slope;
  }
  if (smooth && last > 1) {
    tangent[0] = endpoint(0, 1);
    tangent[last] = endpoint(last - 1, last - 2);
    for (let i = 1; i < last; i++) {
      if (d[i - 1] * d[i] <= 0) continue;
      const a = 2 * h[i] + h[i - 1],
        b = h[i] + 2 * h[i - 1];
      tangent[i] = (a + b) / (a / d[i - 1] + b / d[i]);
    }
  }
  return (x) => {
    if (x <= points[0][0]) return points[0][1];
    if (x >= points[last][0]) return points[last][1];
    let i = 0,
      end = last;
    while (end - i > 1) {
      const j = (end + i) >> 1;
      if (x < points[j][0]) end = j;
      else i = j;
    }
    const t = (x - points[i][0]) / h[i],
      y = points[i][1],
      dy = points[i + 1][1] - y;
    if (!smooth || last === 1) return y + t * dy;
    const m = tangent[i] * h[i],
      n = tangent[i + 1] * h[i];
    return y + t * (m + t * (3 * dy - 2 * m - n + t * (m + n - 2 * dy)));
  };
}
