import { matrix as neutralMatrix } from "./options.js";

let rgb = false,
  log = false,
  channel = -1,
  range = 0.5,
  observer;
const names = ["Red", "Green", "Blue"];
const terms = [
  "1",
  "L",
  "L²",
  "R−L",
  "G−L",
  "B−L",
  "RL",
  "GL",
  "BL",
  "R²",
  "G²",
  "B²",
  "RB",
];
const clamp = (v, a = 0, b = 1) => Math.min(b, Math.max(a, v));
const scale = (x) => (log ? Math.log1p(x * 10000) / Math.log1p(10000) : x);
const unscale = (x) => (log ? Math.expm1(x * Math.log1p(10000)) / 10000 : x);
const fmt = (n) => Number(n.toFixed(4));
export function curveEditor(
  area,
  edit,
  { patch, update, remember, drag, slider, toggle, element, panel },
) {
  const points = structuredClone(edit.points),
    matrix = structuredClone(edit.matrix);
  let influence = edit.influence;
  const heading = element(area, "div", "heading");
  function segments(parent, items, value, select) {
    const bar = element(parent, "div", "segments");
    for (const [key, label] of items) {
      const b = element(bar, "button", key === value ? "active" : "", label);
      b.setAttribute("aria-pressed", key === value);
      b.onclick = () => {
        select(key);
        panel();
      };
    }
  }
  toggle(heading, "Enable Curves", edit.curves, (v) => update({ curves: v }));
  segments(
    heading,
    [
      [false, "Luminance"],
      [true, "RGB"],
    ],
    rgb,
    (v) => (rgb = v),
  );
  const reset = element(heading, "button", "", "Reset All");
  reset.style.marginLeft = "auto";
  reset.onclick = () =>
    update({
      points: [
        [0, 0],
        [255, 255],
      ],
      matrix: neutralMatrix(),
    });
  const options = element(area, "div", "");
  options.id = "curveOptions";
  const row = element(options, "div", "row");
  if (rgb) {
    segments(
      row,
      [[-1, "All"], ...names.map((n, i) => [i, n])],
      channel,
      (v) => (channel = v),
    );
    const picker = element(row, "select", "");
    picker.setAttribute("aria-label", "RGB range");
    for (const n of [0.1, 0.25, 0.5, 1, 2, 5, 10])
      picker.add(new Option("±" + n, n, false, n === range));
    picker.onchange = () => {
      range = +picker.value;
      paint();
    };
  } else {
    element(row, "small", "", "OUTPUT LUMINANCE");
    segments(
      row,
      [
        [true, "Shadow detail"],
        [false, "Linear"],
      ],
      log,
      (v) => (log = v),
    );
    slider(options, "influence", influence, 0, 1, 0.01, (v) => {
      influence = v;
      patch({ influence: v });
    });
  }
  const box = element(area, "div", "");
  box.id = "curveBox";
  const canvas = element(box, "canvas", "");
  canvas.id = "curve";
  canvas.tabIndex = 0;
  canvas.setAttribute(
    "aria-label",
    rgb ? "RGB coefficient graph" : "Luminance curve",
  );
  const info = element(area, "div", "");
  info.id = "curveReadout";
  const text = element(info, "span", "");
  const resetPoint = element(info, "button", "", "Reset point");
  resetPoint.id = "pointReset";
  element(
    area,
    "p",
    "curveHint",
    rgb
      ? "Hover + ↑↓ · Shift for coarse steps"
      : "Click to add · Drag to move · Double-click to remove · ↑↓",
  );
  let dragStart = null,
    chosen = null,
    tracking = false,
    w,
    h;
  const left = 38,
    top = 8;
  const c = canvas.getContext("2d");
  function anchors() {
    if (!rgb)
      return points.map(([x, y], i) => ({
        i,
        x: scale(x / 255) * w,
        y: (1 - y / 255) * h,
      }));
    return matrix.flatMap((row, i) =>
      row
        .map((n, ch) => ({
          i,
          ch,
          x: (w * i) / 12,
          y: ((1 - n / range) * h) / 2,
        }))
        .filter((a) => channel === -1 || a.ch === channel),
    );
  }
  function paint() {
    const rect = canvas.getBoundingClientRect(),
      d = devicePixelRatio;
    w = rect.width - left - 10;
    h = rect.height - top - 36;
    if (w <= 0 || h <= 0) return;
    canvas.width = Math.round(rect.width * d);
    canvas.height = Math.round(rect.height * d);
    c.scale(d, d);
    c.translate(left, top);
    c.fillStyle = "#090909";
    c.fillRect(0, 0, w, h);
    c.font = "10px -apple-system, sans-serif";
    c.fillStyle = "#aaa";
    c.strokeStyle = "#333";
    for (let i = 0; i < 5; i++) {
      const u = i / 4;
      c.beginPath();
      c.moveTo(w * u, 0);
      c.lineTo(w * u, h);
      c.moveTo(0, u * h);
      c.lineTo(w, u * h);
      c.stroke();
      c.textAlign = "right";
      c.fillText((rgb ? range * (1 - 2 * u) : 1 - u).toFixed(2), -5, u * h + 3);
      c.textAlign = i === 0 ? "left" : i === 4 ? "right" : "center";
      c.fillText(rgb ? terms[i * 3] : fmt(unscale(u)), w * u, h + 14);
    }
    c.textAlign = "center";
    c.fillText(rgb ? "REGRESSION FEATURE" : "INPUT LUMINANCE", w / 2, h + 30);
    c.save();
    c.beginPath();
    c.rect(-7, -7, w + 14, h + 14);
    c.clip();
    if (!rgb) {
      c.setLineDash([4, 4]);
      c.strokeStyle = "#666";
      c.beginPath();
      for (let i = 0; i <= 100; i++)
        c.lineTo(w * scale(i / 100), h * (1 - i / 100));
      c.stroke();
    }
    const all = anchors();
    for (const ch of rgb ? [0, 1, 2] : [undefined]) {
      const dots = all.filter((a) => a.ch === ch);
      c.strokeStyle = c.fillStyle = rgb ? ["#eee", "#aaa", "#777"][ch] : "#bbb";
      c.setLineDash(ch === 1 ? [6, 3] : ch === 2 ? [2, 3] : []);
      c.lineWidth = 1.8;
      c.beginPath();
      for (const a of dots) c.lineTo(a.x, a.y);
      c.stroke();
      c.setLineDash([]);
      for (const a of dots) {
        const selected = chosen?.i === a.i && chosen.ch === a.ch;
        c.beginPath();
        c.arc(a.x, a.y, selected ? 5 : 3.5, 0, Math.PI * 2);
        c.fill();
        if (selected) {
          c.strokeStyle = "white";
          c.stroke();
        }
      }
    }
    c.restore();
    resetPoint.hidden = !chosen;
    text.textContent = !chosen
      ? "Hover any point to inspect its value."
      : rgb
        ? names[chosen.ch] +
          " · " +
          terms[chosen.i] +
          " · " +
          fmt(matrix[chosen.i][chosen.ch])
        : "Point " +
          (chosen.i + 1) +
          " · In " +
          fmt(points[chosen.i][0] / 255) +
          " → Out " +
          fmt(points[chosen.i][1] / 255);
  }
  function coords(e) {
    const r = canvas.getBoundingClientRect();
    const x = e.clientX - r.left - left,
      y = e.clientY - r.top - top;
    const dist = (a) => Math.hypot(a.x - x, a.y - y);
    const near = anchors().reduce((a, b) => (dist(a) < dist(b) ? a : b));
    return {
      x,
      y,
      near,
      hit: dist(near) <= 7,
      // Keep sub-code positions on the logarithmic shadow axis.
      input: 255 * clamp(unscale(clamp(x / w))),
    };
  }
  function commit() {
    patch(
      rgb
        ? { matrix: structuredClone(matrix) }
        : { points: structuredClone(points) },
    );
    paint();
  }
  function move(input, y) {
    const { i, ch } = chosen;
    if (rgb) matrix[i][ch] = clamp(y, -10, 10);
    else {
      if (i > 0 && i < points.length - 1)
        points[i][0] = clamp(
          input,
          points[i - 1][0] + 1e-8,
          points[i + 1][0] - 1e-8,
        );
      const base = dragStart ?? points;
      const value = clamp(Math.round(y), 0, 255),
        delta = value - base[i][1];
      points[i][1] = value;
      const radius = Math.ceil(influence * 6);
      for (let j = 0; j < points.length; j++) {
        const distance = Math.abs(i - j);
        if (distance && distance <= radius)
          points[j][1] = clamp(
            Math.round(
              base[j][1] + delta * influence * (1 - distance / (radius + 1)),
            ),
            0,
            255,
          );
      }
    }
    commit();
  }
  const hover = (e) => {
    if (!tracking) {
      chosen = coords(e).near;
      paint();
    }
  };
  canvas.onpointermove = hover;
  canvas.onpointerdown = (e) => {
    if (e.button !== 0) return;
    const { x, y, near, hit, input } = coords(e);
    if (!hit && (x < 0 || y < 0 || x > w || y > h)) return;
    canvas.focus({ preventScroll: true });
    chosen = near;
    tracking = true;
    let saved = false;
    if (!rgb && !hit) {
      const i = points.findIndex((p) => p[0] >= input - 1e-8);
      chosen = { i };
      if (Math.abs(points[i][0] - input) > 1e-8) {
        if (points.length >= 256) {
          tracking = false;
          chosen = near;
          text.textContent = "Remove a point before adding another.";
          return;
        }
        remember();
        saved = true;
        points.splice(i, 0, [input, Math.round(255 * clamp(1 - y / h))]);
        commit();
      }
    }
    paint();
    dragStart = structuredClone(points);
    drag(
      e,
      (ev) => {
        if (!saved) {
          remember();
          saved = true;
        }
        const { input, y } = coords(ev);
        move(input, rgb ? (1 - (2 * y) / h) * range : 255 * (1 - y / h));
      },
      () => {
        tracking = false;
        dragStart = null;
        canvas.onpointermove = hover;
      },
    );
  };
  canvas.ondblclick = (e) => {
    if (rgb) return;
    const {
      near: { i },
      hit,
    } = coords(e);
    if (hit && i > 0 && i < points.length - 1) {
      remember();
      points.splice(i, 1);
      chosen = null;
      commit();
    }
  };
  canvas.onkeydown = (e) => {
    if (!chosen || !["ArrowUp", "ArrowDown"].includes(e.key)) return;
    e.preventDefault();
    e.stopPropagation();
    if (!e.repeat) remember();
    const { i, ch } = chosen,
      n = (e.key === "ArrowUp" ? 1 : -1) * (e.shiftKey ? 5 : 1);
    move(
      points[i]?.[0],
      rgb ? matrix[i][ch] + (n * range) / 250 : points[i][1] + n,
    );
  };
  resetPoint.onclick = () => {
    const { i, ch } = chosen;
    remember();
    if (rgb) matrix[i][ch] = 0;
    else points[i][1] = points[i][0];
    commit();
  };
  disconnectCurve();
  observer = new ResizeObserver(paint);
  observer.observe(box);
  paint();
}

export function disconnectCurve() {
  observer?.disconnect();
  observer = null;
}
