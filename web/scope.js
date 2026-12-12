// The worker owns sampling, density accumulation, labels and plot rasterization.
export function scope(image, { scope: mode, plotSize: [w, h] }) {
  if (mode === "None" || !w || !h) return;
  const canvas = new OffscreenCanvas(w * 2, h * 2),
    c = canvas.getContext("2d");
  c.scale(2, 2);
  c.fillStyle = "#090909";
  c.fillRect(0, 0, w, h);
  c.strokeStyle = "#333";
  c.fillStyle = "#aaa";
  c.font = "10px Helvetica, sans-serif";
  c.textBaseline = "middle";
  const line = (x, y, x1, y1) => {
    c.beginPath();
    c.moveTo(x, y);
    c.lineTo(x1, y1);
    c.stroke();
  };
  const scale = Math.min(1, 512 / Math.max(image.width, image.height));
  const width = Math.max(1, Math.round(image.width * scale)),
    height = Math.max(1, Math.round(image.height * scale));
  const thumb = new OffscreenCanvas(width, height).getContext("2d", {
    willReadFrequently: true,
  });
  thumb.drawImage(image, 0, 0, width, height);
  const pixels = thumb.getImageData(0, 0, width, height).data;
  const colors = ["#ff5252", "#4df273", "#5c94ff", "#ffffff"];
  const luma = (r, g, b) => 0.2126 * r + 0.7152 * g + 0.0722 * b;
  if (mode === "Histogram") {
    const bins = colors.map(() => new Uint32Array(256));
    let peak = 1;
    for (let i = 0; i < pixels.length; i += 4) {
      const y = Math.round(luma(pixels[i], pixels[i + 1], pixels[i + 2]));
      for (let j = 0; j < 4; j++)
        peak = Math.max(peak, ++bins[j][j === 3 ? y : pixels[i + j]]);
    }
    for (let i = 0; i <= 4; i++) {
      const x = 7 + ((w - 14) * i) / 4;
      line(x, 6, x, h - 16);
    }
    c.fillText("0", 6, h - 8);
    c.textAlign = "right";
    c.fillText("255", w - 6, h - 8);
    bins.forEach((b, j) => {
      c.beginPath();
      for (let i = 0; i < 256; i++)
        c.lineTo(
          7 + ((w - 14) * i) / 255,
          h - 16 - (h - 22) * Math.sqrt(b[i] / peak),
        );
      c.strokeStyle = colors[j] + "dd";
      c.lineWidth = 0.8;
      c.stroke();
      c.lineTo(w - 7, h - 16);
      c.lineTo(7, h - 16);
      c.fillStyle = colors[j] + (j === 3 ? "19" : "2b");
      c.fill();
    });
  } else {
    const vector = mode === "Vectorscope",
      parade = mode === "RGB parade",
      channels = parade ? 3 : 1;
    const n = vector ? 256 : parade ? 128 : 384,
      counts = new Uint32Array(n * channels * 256);
    const bin = (v) =>
      Math.min(255, Math.max(0, Math.round(255 * (0.5 + v / 1.3))));
    let peak = 1;
    for (let i = 0; i < pixels.length; i += 4) {
      const r = pixels[i],
        g = pixels[i + 1],
        b = pixels[i + 2],
        y = luma(r, g, b);
      if (vector) {
        const x = bin((b - y) / 255 / 1.8556),
          row = bin((y - r) / 255 / 1.5748);
        peak = Math.max(peak, ++counts[row * n + x]);
      } else {
        const x = Math.floor((((i / 4) % width) * n) / width);
        for (let j = 0; j < channels; j++) {
          const row = 255 - (parade ? pixels[i + j] : Math.round(y));
          peak = Math.max(peak, ++counts[row * n * channels + n * j + x]);
        }
      }
    }
    const bitmap = new OffscreenCanvas(n * channels, 256),
      ctx = bitmap.getContext("2d");
    const density = ctx.createImageData(bitmap.width, 256),
      rgba = density.data;
    const norm = Math.log1p(peak);
    for (let i = 0; i < counts.length; i++) {
      if (!counts[i]) continue;
      const x = i % n,
        y = Math.floor(i / bitmap.width),
        ch = Math.floor(i / n) % channels;
      const dr = 1.5748 * (0.5 - y / 255) * 1.3,
        db = 1.8556 * (x / 255 - 0.5) * 1.3;
      rgba[4 * i] = vector ? 178 + 255 * dr : parade ? [255, 77, 92][ch] : 225;
      rgba[4 * i + 1] = vector
        ? 178 - (255 * (0.2126 * dr + 0.0722 * db)) / 0.7152
        : parade
          ? [82, 242, 148][ch]
          : 235;
      rgba[4 * i + 2] = vector
        ? 178 + 255 * db
        : parade
          ? [82, 115, 255][ch]
          : 230;
      rgba[4 * i + 3] = 51 + 204 * Math.sqrt(Math.log1p(counts[i]) / norm);
    }
    ctx.putImageData(density, 0, 0);
    c.imageSmoothingEnabled = false;
    if (vector) {
      const side = Math.min(w, h) - Math.min(24, h * 0.16),
        unit = side / 1.3;
      c.translate(w / 2, h / 2);
      for (const level of [0.15, 0.3, 0.45, 0.6]) {
        c.strokeStyle = level === 0.6 ? "#444" : "#252525";
        c.beginPath();
        c.arc(0, 0, unit * level, 0, 2 * Math.PI);
        c.stroke();
      }
      c.setLineDash([3, 4]);
      line(-unit * 0.6, 0, unit * 0.6, 0);
      line(0, -unit * 0.6, 0, unit * 0.6);
      c.setLineDash([]);
      c.drawImage(bitmap, -side / 2, -side / 2, side, side);
      c.textAlign = "center";
      for (const [label, r, g, b] of [
        ["R", 1, 0, 0],
        ["Y", 1, 1, 0],
        ["G", 0, 1, 0],
        ["C", 0, 1, 1],
        ["B", 0, 0, 1],
        ["M", 1, 0, 1],
      ]) {
        const y = luma(r, g, b),
          u = (unit * (b - y)) / 1.8556,
          v = (unit * (y - r)) / 1.5748;
        c.fillStyle = c.strokeStyle =
          "rgb(" + [r, g, b].map((v) => 90 + 165 * v).join(",") + ")";
        if (side > 90) c.strokeRect(0.75 * u - 3, 0.75 * v - 3, 6, 6);
        c.fillText(label, 0.98 * u, 0.98 * v);
      }
      c.fillStyle = "#eee";
      c.fillRect(-1, -1, 2, 2);
    } else {
      c.textAlign = "right";
      for (let i = 0; i <= 4; i++) {
        const y = 9 + ((h - 24) * i) / 4;
        line(27, y, w - 7, y);
        c.fillText(100 - i * 25, 23, y);
      }
      c.drawImage(bitmap, 27, 9, w - 34, h - 24);
      if (parade)
        for (let i = 0; i < 3; i++) {
          const x = 27 + ((w - 34) * i) / 3;
          if (i) line(x, 9, x, h - 15);
          c.fillStyle = colors[i];
          c.textAlign = "center";
          c.fillText("RGB"[i], x + (w - 34) / 6, h - 7);
        }
    }
  }
  return canvas.transferToImageBitmap();
}
