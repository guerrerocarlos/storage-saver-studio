import { exportTarget } from "./export-name.js";
import { setupInstall, receiveFiles, standalone } from "./native.js";
import compressedWorker from "../.deps/wasm/worker.js.gz";
import { setupResizing } from "./layout.js";
import { curveEditor, disconnectCurve } from "./curves.js";
import {
  family,
  jpegDefaults,
  hdrControls,
  matrix,
  development,
  formats,
  outputType,
  hdrDefaults,
  isHDR,
  special,
  isRaw,
  validateRaw,
} from "./options.js";
import { restoreSession, storeSession } from "./session.js";
import { available, present, setupDisplay } from "./display.js";
setupResizing();
let outputProfiles = {},
  pinned = false;
let hdrDisplay = true,
  hHeld = false;
const $ = (s) => document.querySelector(s),
  by = (id) => document.getElementById(id);
const macKeys = navigator.platform.startsWith("Mac");
const shortcuts = (text) =>
  macKeys ? text : text.replaceAll("⇧", "Shift+").replaceAll("⌘", "Ctrl+");
for (const el of document.querySelectorAll("[title]"))
  el.title = shortcuts(el.title);
setupInstall(by);
const symbols = ICONS;
const icon = (n) => symbols[n] || "";
for (const el of document.querySelectorAll("[data-icon]")) {
  el.innerHTML = icon(el.dataset.icon);
  if (el.title) el.setAttribute("aria-label", el.title);
}
const clamp = (v, l = 0, h = 1) => Math.max(l, Math.min(h, v));
const size = (n) =>
  n >= 1048576
    ? (n / 1048576).toFixed(2) + " MB"
    : Math.max(1, Math.round(n / 1024)) + " KB";
const identity = () => [0, 0, 1, 1];
const defaults = () => ({
  ...development,
  enabled: true,
  light: true,
  color: true,
  detail: true,
  ranges: true,
  sectors: Array.from({ length: 12 }, () => [0, 0, 0]),
  curves: true,
  smoothCurve: true,
  matrix: matrix(),
  points: [
    [0, 0],
    [255, 255],
  ],
  crop: identity(),
  turn: 0,
  exposure: 0,
  contrast: 0,
  highlights: 0,
  shadows: 0,
  whites: 0,
  blacks: 0,
  warmth: 0,
  tint: 0,
  saturation: 0,
  vibrance: 0,
  sharpen: 0,
  smooth: 0,
});
const output = {
  ...hdrDefaults,
  ...jpegDefaults,
  box: null,
  type: "jpeg",
  edge: 3840,
  quality: 40,
  metadata: true,
  sidecar: false,
};
let photos = [],
  active,
  selected = new Set(),
  demo = false,
  tab = "Edit",
  encoded = false,
  split = false,
  holding = false,
  crop = null,
  sequence = 0;
let undo = [],
  redo = [],
  frame = null,
  busy = false,
  pending = false,
  owner = null,
  zoom = 1,
  offset = [0, 0],
  fitScale = 1;
let noticeTimer,
  referenceWorker,
  refImage,
  refOwner,
  referenceHold = false;
function note(msg, timeout = 3200) {
  clearTimeout(noticeTimer);
  by("toast").textContent = msg;
  by("toast").hidden = !msg;
  if (timeout)
    noticeTimer = setTimeout(() => (by("toast").hidden = true), timeout);
}
by("toast").onclick = () => note("");
// Inflate once, then share the same script URL across preview and export workers.
const workerStream = new Blob([compressedWorker])
  .stream()
  .pipeThrough(new DecompressionStream("gzip"));
const url = URL.createObjectURL(
  await new Response(workerStream, {
    headers: { "Content-Type": "text/javascript" },
  }).blob(),
);
function worker() {
  return new Worker(url);
}
// A single preview worker owns the developed sample. Changes while it is
// busy only set pending, so its next request reads the latest controls.
const preview = worker();
const nameOrder = new Intl.Collator(undefined, { numeric: true });
function chronological(a, b) {
  return (
    (a.captureTime ?? a.file.lastModified) -
      (b.captureTime ?? b.file.lastModified) ||
    nameOrder.compare(a.file.name, b.file.name) ||
    a.source - b.source
  );
}
function recordTime(p, value) {
  if (!Number.isFinite(value) || p.captureTime != null || !photos.includes(p))
    return;
  for (const photo of photos)
    if (photo.file === p.file) photo.captureTime = value;
  const previous = [...photos];
  photos.sort(chronological);
  if (photos.some((photo, i) => photo !== previous[i])) strip();
  else scheduleStore();
}
function job(p) {
  return {
    id: p.source,
    file: p.file,
    edit: p.edit,
    output,
    readTime: !demo && p.captureTime == null,
  };
}
function bitmap(canvas, image) {
  canvas.width = image.width;
  canvas.height = image.height;
  canvas.getContext("2d").drawImage(image, 0, 0);
}
function thumbnail(p, blob, original = false) {
  if (original && !p.originalThumb) p.originalThumb = URL.createObjectURL(blob);
  if (p.thumb) URL.revokeObjectURL(p.thumb);
  p.thumb = URL.createObjectURL(blob);
  if (p.tile?.isConnected) tile(p);
  if (active === p && !frame) showPlaceholder();
}
let thumbs,
  queue = [];
function fillStrip() {
  if (thumbs?.busy) return;
  while (queue.length) {
    const p = queue.shift();
    if (!photos.includes(p) || p.thumb || p === active) continue;
    thumbs ??= worker();
    thumbs.busy = true;
    const next = () => {
      thumbs.busy = false;
      fillStrip();
    };
    thumbs.onmessage = ({ data }) => {
      recordTime(p, data.captureTime);
      if (photos.includes(p) && !p.thumb && data.thumb)
        thumbnail(p, data.thumb, true);
      next();
    };
    thumbs.onerror = () => {
      thumbs.terminate();
      thumbs = null;
      fillStrip();
    };
    thumbs.postMessage({ ...job(p), edit: defaults(), thumbnail: true });
    return;
  }
  thumbs?.terminate();
  thumbs = null;
}
function tile(p) {
  let el = p.tile;
  el.className = [
    p === active ? "current" : "",
    p.thumb ? "complete" : "",
    selected.has(p) ? "selected" : "",
    p.mark === "X" ? "rejected" : "",
  ].join(" ");
  el.setAttribute("aria-pressed", String(selected.has(p)));
  el.title =
    p.name +
    " · P or Z to pick · X to reject · U to unmark · Shift for range · ⌘/Ctrl to toggle";
  el.setAttribute("aria-label", p.name);
  el.innerHTML = p.thumb ? '<img draggable="false" alt="">' : icon("FileImage");
  if (p.thumb) {
    const img = el.firstChild;
    img.onload = () => {
      if (img.src !== p.thumb) return;
      img.style.setProperty(
        "--aspect",
        clamp(img.naturalWidth / img.naturalHeight, 0.25, 3),
      );
    };
    img.src = p.thumb;
    el.onmouseenter = () => {
      if (p.originalThumb) img.src = p.originalThumb;
    };
    el.onmouseleave = () => (img.src = p.thumb);
  }
  element(el, "small", "", p.name);
  const badge = document.createElement("span");
  badge.textContent = p.mark;
  el.append(badge);
}
function strip() {
  scheduleStore();
  const row = by("photos");
  for (const p of photos) {
    if (!p.tile) {
      p.tile = document.createElement("button");
      p.tile.onclick = (e) => select(p, e);
    }
    tile(p);
  }
  row.replaceChildren(...photos.map((p) => p.tile));
  active?.tile.scrollIntoView({ block: "nearest", inline: "nearest" });
  by("position").textContent = active
    ? photos.indexOf(active) + 1 + " / " + photos.length
    : "0 / 0";
  by("export").querySelector("span").textContent =
    selected.size > 1 ? "Save (" + selected.size + ")" : "Save";
  by("prev").disabled = !active || active === photos[0];
  by("next").disabled = !active || active === photos.at(-1);
  for (const id of ["crop", "eye", "compare", "full", "fit", "minus", "plus"])
    by(id).disabled = !active;
  by("export").classList.toggle("saving", saving);
  by("export").setAttribute("aria-busy", saving);
  by("export").dataset.progress = saveCompleted + "/" + saveTotal;
  by("export").disabled = !active || saving || !!crop;
  by("saveAll").disabled = !active || saving || !!crop;
  statusDot();
  by("empty").hidden = !!active;
  by("name").textContent = active?.name || "";
  by("undo").disabled = !undo.length;
  by("redo").disabled = !redo.length;
}
let anchor,
  rangeBase = new Set();
function select(p, e = {}) {
  if (!p || crop) return;
  const range = e.shiftKey && selected.has(anchor);
  if (range) {
    const [a, b] = [photos.indexOf(anchor), photos.indexOf(p)].sort(
      (x, y) => x - y,
    );
    if (e.type !== "keydown") rangeBase.clear();
    selected = new Set([...rangeBase, ...photos.slice(a, b + 1)]);
  } else {
    if (e.metaKey || e.ctrlKey) {
      if (selected.has(p)) {
        if (selected.size === 1) return;
        selected.delete(p);
        p = selected.has(active) ? active : [...selected].at(-1);
      } else selected.add(p);
    } else selected = new Set([p]);
  }
  activate(p, range);
}
function discardReference() {
  referenceWorker?.terminate();
  referenceWorker = null;
  statusDot();
  refImage?.close();
  refImage = null;
  refOwner = null;
  referenceHold = false;
}
function reference() {
  if (!active?.reference || refOwner === active) return;
  const hold = referenceHold;
  discardReference();
  referenceHold = hold;
  refOwner = active;
  const task = worker();
  referenceWorker = task;
  statusDot();
  function done(error) {
    task.terminate();
    if (task !== referenceWorker) return;
    referenceWorker = null;
    statusDot();
    if (error) {
      refOwner = null;
      referenceHold = false;
      split = false;
      by("compare").classList.remove("active");
      note("Could not open reference. " + error, 0);
    }
    draw();
  }
  task.onmessage = ({ data }) => {
    if (task === referenceWorker) refImage = data.original;
    done(data.error);
  };
  task.onerror = () => done("Unsupported file.");
  task.postMessage({
    file: active.reference,
    id: active.source,
    edit: defaults(),
    reference: true,
  });
}
function attach(file) {
  if (!active || crop || !file) return;
  discardReference();
  active.reference = file;
  scheduleStore();
  split = false;
  by("compare").classList.remove("active");
  panel();
  draw();
  note("Reference attached · Press B to compare");
}
by("refPicker").onchange = (e) => {
  attach(e.target.files[0]);
  e.target.value = "";
};
function activate(p, keepAnchor = false) {
  if (!keepAnchor) {
    anchor = p;
    rangeBase = new Set(selected);
  }
  if (active !== p) {
    editing = false;
    discardReference();
    holding = pinned = false;
    active = p;
    zoom = 1;
    offset = [0, 0];
    split = false;
    clearFrame();
    note("");
  }
  strip();
  panel();
  request();
}
function showPlaceholder() {
  const img = by("placeholder");
  img.hidden = !active?.thumb;
  if (active?.thumb) img.src = active.thumb;
  else img.removeAttribute("src");
}
function clearFrame() {
  present(by("hdr"), null, false);
  showPlaceholder();
  frame?.shown.close();
  frame?.original.close();
  frame = null;
  for (const c of document.querySelectorAll(".pane canvas:not(#hdr),#graph"))
    c.getContext("2d").clearRect(0, 0, c.width, c.height);
  by("dimensions").textContent = "";
  by("left").hidden = true;
  $("#live label").hidden = true;
  by("compare").classList.remove("active");
  by("eye").classList.remove("active");
}
function request() {
  scheduleStore();
  summary();
  if (!active) return;
  if (busy) {
    pending = true;
    return;
  }
  busy = true;
  statusDot();
  owner = {
    active,
    crop: !!crop,
    turn: crop?.turn ?? active.edit.turn,
    rect: (crop ? identity() : active.edit.crop).join(),
  };
  pending = false;
  const task = {
    ...job(active),
    draft: editing,
    plotSize: [by("graph").clientWidth, by("graph").clientHeight].map((n) =>
      Math.min(n, 800),
    ),
    scope: by("scope").value,
    encoded: encoded && !crop && !holding && !pinned,
    eye: holding || pinned,
    originalThumb: !active.originalThumb && !crop,
  };
  if (crop) task.edit = { ...active.edit, crop: identity(), turn: crop.turn };
  preview.postMessage(task);
}
preview.onerror = (e) => {
  busy = false;
  statusDot();
  note("Preview unavailable. " + e.message, 0);
};
preview.onmessage = ({ data: r }) => {
  recordTime(owner.active, r.captureTime);
  busy = false;
  const valid =
    active &&
    owner.active === active &&
    owner.crop === !!crop &&
    owner.turn === (crop?.turn ?? active.edit.turn) &&
    owner.rect === (crop ? identity() : active.edit.crop).join();
  if (r.error) {
    if (valid && !pending)
      note("Cannot preview " + active.name + ". " + r.error, 0);
  } else if (valid) {
    frame?.shown.close();
    frame?.original.close();
    if (!r.estimate && frame && (editing || holding || pinned))
      r.estimate = frame.estimate;
    if (r.codecUnavailable && !pending && encoded) {
      encoded = false;
      note(
        "This browser cannot decode the file preview. Showing adjustments. Save is still available.",
        5500,
      );
    }
    frame = r;
    if (!r.plot) by("graph").width = 0;
    if (r.originalThumb && !active.originalThumb)
      active.originalThumb = URL.createObjectURL(r.originalThumb);
    if (!crop && r.thumb) thumbnail(active, r.thumb);
    if (r.plot) {
      bitmap(by("graph"), r.plot);
      r.plot.close();
    }
    draw();
    summary();
  } else {
    r.shown.close();
    r.original.close();
    r.plot?.close();
  }
  if (pending && active) request();
  statusDot();
};
function draw() {
  updatePreviewButtons();
  if (!frame) return;
  by("placeholder").hidden = true;
  const comparing =
    split && !crop && !document.body.classList.contains("focus");
  by("left").hidden = !comparing;
  $("#live label").hidden = !comparing && !holding;
  $("#live label").textContent = holding || pinned ? "Original" : "Edited";
  if ((comparing || referenceHold) && active.reference) reference();
  const useReference = referenceHold && refImage && !crop;
  if (comparing) {
    const left = $("#left canvas");
    $("#left label").textContent = active.reference ? "Reference" : "Original";
    if (active.reference && !refImage)
      left.getContext("2d").clearRect(0, 0, left.width, left.height);
    else bitmap(left, refImage || frame.original);
  }
  if (useReference) {
    $("#live label").hidden = false;
    $("#live label").textContent = "Reference";
  }
  bitmap(
    $("#live canvas"),
    useReference ? refImage : holding || pinned ? frame.original : frame.shown,
  );
  present(
    by("hdr"),
    frame,
    hdrDisplay &&
      !hHeld &&
      !holding &&
      !pinned &&
      !useReference &&
      !crop &&
      isHDR(output.type),
  );
  by("stage").dataset.backend = frame.backend || "";
  by("dimensions").textContent = frame.sw + " × " + frame.sh;
  layout();
}
function layout() {
  if (!frame) return;
  const live = by("live"),
    w = live.clientWidth,
    h = live.clientHeight;
  fitScale = Math.min(w / frame.shown.width, h / frame.shown.height);
  const cw = frame.shown.width * fitScale * zoom,
    ch = frame.shown.height * fitScale * zoom;
  offset[0] = clamp(
    offset[0],
    -Math.max(0, (cw - w) / 2),
    Math.max(0, (cw - w) / 2),
  );
  offset[1] = clamp(
    offset[1],
    -Math.max(0, (ch - h) / 2),
    Math.max(0, (ch - h) / 2),
  );
  for (const c of document.querySelectorAll(".pane canvas")) {
    const scale = Math.min(w / c.width, h / c.height) * zoom;
    c.style.width = c.width * scale + "px";
    c.style.height = c.height * scale + "px";
    c.style.transform = "translate(" + offset[0] + "px," + offset[1] + "px)";
  }
  by("fit").textContent = zoom === 1 ? "Fit" : Math.round(zoom * 100) + "%";
  if (crop) positionCrop();
}
new ResizeObserver(layout).observe(by("live"));
function magnify(f, x = 0, y = 0) {
  if (crop || !frame || !fitScale) return;
  const next = clamp(f, Math.min(1, 1 / fitScale), Math.max(12, 8 / fitScale));
  offset = offset.map(
    (v, i) => (v * next) / zoom + (i ? y : x) * (1 - next / zoom),
  );
  zoom = next;
  layout();
}
by("stage").onwheel = (e) => {
  e.preventDefault();
  const box = e.target.closest(".pane")?.getBoundingClientRect();
  if (box)
    magnify(
      zoom * Math.exp(-e.deltaY * 0.003),
      e.clientX - box.left - box.width / 2,
      e.clientY - box.top - box.height / 2,
    );
};
by("panes").onpointerdown = (e) => {
  if (crop || zoom === 1) return;
  const [x, y] = offset;
  drag(e, (ev) => {
    offset = [x + ev.clientX - e.clientX, y + ev.clientY - e.clientY];
    layout();
  });
};
function drag(e, move, end = () => {}) {
  const el = e.currentTarget;
  el.setPointerCapture(e.pointerId);
  el.onpointermove = move;
  el.onlostpointercapture = () => {
    el.onpointermove = null;
    el.onlostpointercapture = null;
    end();
  };
}
by("fit").onclick = () => magnify(1);
by("minus").onclick = () => magnify(zoom / 1.25);
by("plus").onclick = () => magnify(zoom * 1.25);
by("photos").onwheel = (e) => {
  const el = by("photos");
  if (
    Math.abs(e.deltaX) >= Math.abs(e.deltaY) ||
    el.scrollWidth <= el.clientWidth
  )
    return;
  e.preventDefault();
  el.scrollLeft += e.deltaY * (e.deltaMode === 1 ? 16 : 1);
};
by("prev").onclick = () => select(photos[photos.indexOf(active) - 1]);
by("next").onclick = () => select(photos[photos.indexOf(active) + 1]);
by("compare").onclick = () => {
  split = !split;
  by("compare").classList.toggle("active", split);
  draw();
};
function eye(on) {
  if (crop || holding === on || !active) return;
  holding = on;
  by("eye").classList.toggle("active", on);
  draw();
  request();
}
by("eye").onpointerdown = (e) => {
  eye(true);
  drag(e, null, () => eye(false));
};
function release() {
  if (referenceHold) {
    referenceHold = false;
    draw();
  }
  eye(false);
}
window.onblur = () => {
  hHeld = false;
  release();
  draw();
};
by("full").onclick = () => {
  document.body.classList.toggle("focus");
  draw();
};
by("stage").ondblclick = () => {
  if (!crop && active) by("full").click();
};
let scopeTimer;
new ResizeObserver(() => {
  clearTimeout(scopeTimer);
  const graph = by("graph");
  if (
    graph.clientWidth &&
    graph.clientHeight &&
    (graph.width !== Math.min(800, graph.clientWidth) * 2 ||
      graph.height !== Math.min(800, graph.clientHeight) * 2)
  )
    scopeTimer = setTimeout(() => {
      if (active && !crop) request();
    }, 120);
}).observe(by("graph"));
by("scope").onchange = () => {
  by("graph").hidden = by("scope").value === "None";
  request();
};

function snapshot() {
  return {
    photos: [...photos],
    active,
    selected: new Set(selected),
    values: photos.map((p) => [p, p.edit, p.mark]),
  };
}
function remember() {
  undo.push(snapshot());
  if (undo.length > 40) undo.shift();
  redo = [];
  by("undo").disabled = false;
  by("redo").disabled = true;
}
function restore(from, to) {
  if (!from.length || crop) return;
  to.push(snapshot());
  const s = from.pop();
  photos = s.photos;
  if (!demo) photos.sort(chronological);
  selected = s.selected;
  for (const [p, edit, mark] of s.values) {
    p.edit = edit;
    p.mark = mark;
  }
  activate(s.active);
}
by("undo").onclick = () => restore(undo, redo);
by("redo").onclick = () => restore(redo, undo);
function patch(values) {
  for (const p of selected) p.edit = { ...p.edit, ...values };
  request();
}
function update(values) {
  remember();
  patch(values);
  panel();
}
function mark(value) {
  if ([...selected].every((p) => p.mark === value)) return;
  remember();
  for (const p of selected) p.mark = value;
  strip();
}
function remove() {
  remember();
  const index = photos.indexOf(active);
  photos = photos.filter((p) => !selected.has(p));
  const p = photos[Math.min(index, photos.length - 1)];
  selected = new Set(p ? [p] : []);
  activate(p);
}
function duplicate() {
  remember();
  const copies = [];
  photos = photos.flatMap((p) => {
    if (!selected.has(p)) return [p];
    const copy = {
      ...p,
      name: p.name + " · Copy",
      tile: null,
      thumb: null,
      originalThumb: null,
    };
    copies.push(copy);
    queue.push(copy);
    return [p, copy];
  });
  selected = new Set(copies);
  activate(copies[0]);
  fillStrip();
}
function clearSession() {
  for (const p of new Set([
    ...photos,
    ...undo.flatMap((s) => s.photos),
    ...redo.flatMap((s) => s.photos),
  ])) {
    if (p.thumb) URL.revokeObjectURL(p.thumb);
    if (p.originalThumb) URL.revokeObjectURL(p.originalThumb);
  }
  photos = [];
  undo = [];
  redo = [];
  queue = [];
}
function applyRecipe(data) {
  const e = data.edit && {
    ...development,
    smoothCurve: false,
    matrix: matrix(),
    ...data.edit,
  };
  if (data.studio_web !== 1 || !e)
    throw Error("Expected a Studio web settings file");
  validateRaw(e);
  const clean = defaults();
  for (const [k, v] of Object.entries(clean)) {
    if (Array.isArray(v)) continue;
    if (
      typeof e[k] !== typeof v ||
      (typeof v === "number" &&
        (!Number.isFinite(e[k]) || Math.abs(e[k]) > 100))
    )
      throw Error("Invalid setting");
    clean[k] = e[k];
  }
  if (
    !Number.isInteger(e.turn) ||
    e.turn < 0 ||
    e.turn > 3 ||
    !Array.isArray(e.crop) ||
    e.crop.length !== 4 ||
    !e.crop.every((x) => Number.isFinite(x) && x >= 0 && x <= 1) ||
    !e.crop[2] ||
    !e.crop[3] ||
    e.crop[0] + e.crop[2] > 1.00001 ||
    e.crop[1] + e.crop[3] > 1.00001
  )
    throw Error("Invalid crop");
  if (
    !Array.isArray(e.points) ||
    e.points.length > 256 ||
    e.points[0]?.[0] !== 0 ||
    e.points.at(-1)?.[0] !== 255 ||
    !e.points.every(
      (p, i) =>
        Array.isArray(p) &&
        p.length === 2 &&
        p.every((n) => Number.isFinite(n) && n >= 0 && n <= 255) &&
        (!i || p[0] > e.points[i - 1][0]),
    )
  )
    throw Error("Invalid curve");
  if (
    !Array.isArray(e.sectors) ||
    e.sectors.length !== 12 ||
    !e.sectors.every(
      (a) =>
        Array.isArray(a) &&
        a.length === 3 &&
        a.every((n) => Number.isFinite(n) && Math.abs(n) <= 100),
    )
  )
    throw Error("Invalid hue sectors");
  if (
    !Array.isArray(e.matrix) ||
    e.matrix.length !== 13 ||
    !e.matrix.every(
      (row) =>
        Array.isArray(row) &&
        row.length === 3 &&
        row.every((v) => Number.isFinite(v) && Math.abs(v) <= 10),
    )
  )
    throw Error("Invalid RGB curve");
  clean.matrix = e.matrix;
  clean.sectors = e.sectors;
  if (Math.abs(e.exposure) > 5 || e.smooth < 0 || e.sharpen < 0)
    throw Error("Invalid adjustment");
  const out = data.output && {
    ...data.output,
    type: outputType(data.output.type),
  };
  if (
    out &&
    Object.hasOwn(formats, out.type) &&
    [0, 7680, 3840, 2560, 1920, 1440, 1080, 960, 720].includes(out.edge) &&
    Number.isInteger(out.quality) &&
    out.quality >= 1 &&
    out.quality <= 100
  ) {
    // Keep local privacy and download preferences when applying someone else's recipe.
    if (
      out.box != null &&
      (!Array.isArray(out.box) ||
        out.box.length !== 2 ||
        !out.box.every((n) => Number.isInteger(n) && n >= 1 && n <= 16384))
    )
      throw Error("Invalid output dimensions");
    const profile = { ...hdrDefaults, ...jpegDefaults };
    for (const [key, , min, max, step] of hdrControls) {
      if (out[key] === undefined) continue;
      if (
        !Number.isFinite(out[key]) ||
        out[key] < min ||
        out[key] > max ||
        (step === 1 && !Number.isInteger(out[key]))
      )
        throw Error("Invalid HDR setting");
      profile[key] = out[key];
    }
    for (const key of ["multi", "optimize", "progressive"])
      if (typeof out[key] === "boolean") profile[key] = out[key];
    if ([0, 1].includes(out.preset)) profile.preset = out.preset;
    if ([0, 1, 2].includes(out.sampling)) profile.sampling = out.sampling;
    changeFamily(family(out.type));
    Object.assign(output, profile, {
      type: out.type,
      edge: out.edge,
      quality: out.quality,
      box: out.box ?? null,
    });
  }
  update({ ...clean, points: e.points, crop: e.crop });
}
async function load(files, sample = false) {
  if (crop || !files.length) return;
  if (files.length === 1 && /\.json$/i.test(files[0].name)) {
    try {
      if (!active) throw Error("Select a photo first");
      applyRecipe(JSON.parse(await files[0].text()));
      note("Settings applied");
    } catch (err) {
      note(err.message, 0);
    }
    return;
  }
  files = files.filter(
    (f) =>
      isRaw(f) ||
      f.type.startsWith("image/") ||
      /\.(jpe?g|png|webp|avif|heic|heif|gif|bmp|tiff?|jxl|jp2|ico|apng|svg|jfif|jpe|jxr|hdr|exr)$/i.test(
        f.name,
      ),
  );
  if (!files.length)
    return note("Choose a photo or one Studio web settings file");
  if (demo || sample || !photos.length) clearSession();
  demo = sample;
  const added = files.map((file) => ({
    source: ++sequence,
    name: file.name,
    file,
    edit: defaults(),
    mark: "",
  }));
  photos.push(...added);
  if (!demo) photos.sort(chronological);
  select(added[0]);
  queue.push(...added);
  fillStrip();
  if (!sample)
    note(
      remembering
        ? "Local session enabled"
        : "Session in memory · Use Session to keep photos after closing.",
      4500,
    );
}
function samples() {
  load(
    SAMPLES.map(
      ([name, b64]) =>
        new File([Uint8Array.from(atob(b64), (c) => c.charCodeAt(0))], name, {
          type: "image/jpeg",
        }),
    ),
    true,
  );
}
by("demo").onclick = samples;
for (const id of ["add", "import", "browse"])
  by(id).onclick = () => by("picker").click();
by("picker").onchange = (e) => {
  load([...e.target.files]);
  e.target.value = "";
};
window.ondragover = (e) => {
  e.preventDefault();
  if (!crop) document.body.classList.add("drag");
};
window.ondragleave = (e) => {
  if (!e.relatedTarget) document.body.classList.remove("drag");
};
window.ondrop = (e) => {
  e.preventDefault();
  document.body.classList.remove("drag");
  if (
    e.altKey &&
    active &&
    e.dataTransfer.files.length === 1 &&
    e.target.closest("#stage") &&
    e.clientX <
      by("stage").getBoundingClientRect().left + by("stage").clientWidth / 2
  )
    return attach(e.dataTransfer.files[0]);
  load([...e.dataTransfer.files]);
};
const groups = [
  [
    "light",
    "Light",
    "Sun",
    ["exposure", "contrast", "highlights", "shadows", "whites", "blacks"],
  ],
  ["color", "Color", "Palette", ["saturation", "vibrance", "warmth", "tint"]],
  ["raw", "RAW development", "Aperture", []],
  ["ranges", "Color ranges", "CircleDashed", []],
  ["detail", "Detail", "Focus", ["sharpen", "smooth"]],
];
const gradients = {
  warmth: "#689dff,#f8ce71",
  tint: "#77c98a,#dc8dde",
  vibrance: "#777,#91c6e8,#dc9ed6",
  saturation: "#777,#ed8c81,#eecc6d,#7cc7ac,#828ae0",
};
let sector = 0;
const closed = new Set(["ranges"]);
function rawPanel(e, parent) {
  for (const [key, name, values] of [
    ["whiteBalance", "White balance", ["Camera", "Auto", "Daylight"]],
    ["demosaic", "Demosaic", ["Linear", "VNG", "PPG", "AHD"]],
    [
      "highlightsMode",
      "Highlights",
      [
        "Clip",
        "Unclip",
        "Blend",
        "Rebuild 3",
        "Rebuild 4",
        "Rebuild 5",
        "Rebuild 6",
        "Rebuild 7",
        "Rebuild 8",
        "Rebuild 9",
      ],
    ],
    ["fbdd", "FBDD", ["Off", "Light", "Full"]],
  ]) {
    option(
      name,
      values.map((v, i) => [i, v]),
      e[key],
      (v) => update({ [key]: Number(v) }),
      parent,
    );
  }
  setting(
    "Auto brightness",
    e.autoBright,
    (v) => update({ autoBright: v }),
    parent,
  );
  for (const [key, min, max, step] of [
    ["rawEV", -2, 2, 0.01],
    ["preserve", 0, 100, 1],
    ["denoise", 0, 100, 1],
    ["median", 0, 5, 1],
  ]) {
    slider(parent, key, e[key], min, max, step, (v) => patch({ [key]: v }));
  }
}
function huePanel(parent, e) {
  const dots = element(parent, "div", "dots");
  for (let i = 0; i < 12; i++) {
    const dot = element(dots, "button", sector === i ? "chosen" : "");
    dot.title = "OKLab hue " + i * 30 + "°";
    dot.setAttribute("aria-label", dot.title);
    dot.style.setProperty("--hue", "oklch(72% .17 " + i * 30 + ")");
    dot.onclick = () => {
      sector = i;
      panel();
    };
  }
  for (const [n, k] of ["chroma", "luminance", "rotation"].entries()) {
    slider(parent, k, e.sectors[sector][n], -100, 100, 1, (value) => {
      for (const p of selected) {
        const sectors = structuredClone(p.edit.sectors);
        sectors[sector][n] = value;
        p.edit = { ...p.edit, sectors };
      }
      request();
    });
    parent.lastChild.querySelector("input").style.backgroundImage =
      "linear-gradient(to right,#666,oklch(72% .17 " + sector * 30 + "))";
  }
}
const area = by("panel");
function element(parent, tag, cls, text) {
  const el = document.createElement(tag);
  el.className = cls;
  if (text) el.textContent = text;
  parent.append(el);
  return el;
}
function resetButton(parent, label, fn) {
  const btn = element(parent, "button", "");
  btn.textContent = label;
  btn.onclick = fn;
}
function toggle(parent, label, on, fn) {
  const el = element(parent, "input", "switch");
  el.type = "checkbox";
  el.checked = on;
  el.setAttribute("aria-label", label);
  el.onchange = () => {
    fn(el.checked);
    scheduleStore();
  };
}
let finishWheel;
function slider(parent, key, value, low, high, step, fn, save = true) {
  const label =
    hdrControls.find((item) => item[0] === key)?.[1] ||
    {
      rawEV: "RAW EV",
      warmth: "Warmth offset",
      tint: "Tint offset",
    }[key] ||
    key[0].toUpperCase() + key.slice(1);
  const row = element(parent, "div", "row");
  if (label.length > 14) row.classList.add("wide");
  const text = element(row, "label", "", label);
  const range = element(row, "input", "");
  text.htmlFor = range.id = "range-" + key;
  range.type = "range";
  range.min = low;
  range.max = high;
  range.step = step;
  range.value = value;
  if (gradients[key])
    range.style.backgroundImage =
      "linear-gradient(to right," + gradients[key] + ")";
  const number = element(row, "input", "");
  number.type = "number";
  number.step = step;
  number.value = value;
  number.setAttribute("aria-label", label + " value");
  let tracking = false;
  function apply(v) {
    if (!tracking && save) remember();
    tracking = true;
    range.value = v;
    number.value = +range.value;
    fn(+range.value);
  }
  // Accumulate sub-step motion and group a whole wheel gesture into one
  // undo entry. Vertical motion stays with the sidebar's scroll container.
  let wheelValue, wheelTimer;
  function endWheel() {
    clearTimeout(wheelTimer);
    finishWheel = undefined;
    if (!tracking) return;
    tracking = false;
    editing = false;
    request();
  }
  row.addEventListener(
    "wheel",
    (event) => {
      if (event.ctrlKey || event.metaKey || event.altKey) return;
      const shifted = event.shiftKey && !event.deltaX;
      const dx = shifted ? event.deltaY : event.deltaX;
      if (!dx || (!shifted && Math.abs(dx) <= Math.abs(event.deltaY) * 1.2))
        return;
      event.preventDefault();
      if (finishWheel !== endWheel) {
        finishWheel?.();
        wheelValue = +range.value;
        finishWheel = endWheel;
      }
      const unit = event.deltaMode === 1 ? 12 : event.deltaMode === 2 ? 550 : 1;
      // Browser scroll deltas have the opposite sign to AppKit's scrollingDeltaX.
      wheelValue = clamp(
        wheelValue - (dx * unit * (high - low)) / 550,
        low,
        high,
      );
      const next = clamp(
        low + Math.round((wheelValue - low) / step) * step,
        low,
        high,
      );
      if (Math.abs(next - Number(range.value)) > 1e-9) {
        editing = true;
        apply(next);
      }
      clearTimeout(wheelTimer);
      wheelTimer = setTimeout(endWheel, 140);
    },
    { passive: false },
  );
  range.oninput = () => {
    finishWheel?.();
    editing = true;
    apply(range.value);
  };
  range.onchange = () => {
    editing = false;
    tracking = false;
    request();
  };
  range.ondblclick = () => {
    finishWheel?.();
    apply(hdrDefaults[key] ?? (key === "quality" ? 40 : 0));
    tracking = false;
  };
  number.onchange = () => {
    finishWheel?.();
    const v = number.valueAsNumber;
    if (!Number.isFinite(v) || v < low || v > high) {
      note("Enter a value from " + low + " to " + high);
      number.value = range.value;
      return;
    }
    apply(v);
    tracking = false;
  };
}
function option(name, values, current, fn, parent = area) {
  const row = element(parent, "div", "row option");
  const label = element(row, "label", "", name);
  const select = element(row, "select", "");
  select.id = label.htmlFor = "opt-" + name.replaceAll(" ", "");
  for (const [v, text] of values)
    select.add(new Option(text, v, false, v === current));
  select.onchange = () => fn(select.value);
}
function setting(name, on, fn, parent = area) {
  const row = element(parent, "div", "row option");
  element(row, "label", "", name);
  toggle(row, name, on, fn);
}
function heading(name, reset) {
  const row = element(area, "div", "heading", name);
  resetButton(row, "Reset All", reset);
}
function showTab(next) {
  tab = next === tab && next !== "Output" ? "None" : next;
  area.scrollTop = 0;
  scheduleStore();
  panel();
}
for (const b of document.querySelectorAll("[data-tab]"))
  b.onclick = () => showTab(b.dataset.tab);

function panel() {
  finishWheel?.();
  disconnectCurve();
  document.body.classList.toggle("noPanel", tab === "None");
  const scroll = area.scrollTop;
  area.replaceChildren();
  for (const b of document.querySelectorAll("[data-tab]"))
    b.classList.toggle("active", b.dataset.tab === tab);
  toolbar();
  if (!active || tab === "None") return;
  const e = active.edit;
  if (tab === "Edit") {
    heading("Adjustments", () => {
      const { turn, crop, points, curves, matrix, smoothCurve, ...clean } =
        defaults();
      update(clean);
    });
    const master = element(area.firstChild, "span", "");
    area.firstChild.insertBefore(
      master,
      area.firstChild.querySelector("button"),
    );
    master.style.marginRight = "auto";
    toggle(master, "Adjustments", e.enabled, (v) => update({ enabled: v }));
    for (const [key, title, symbol, controls] of groups) {
      if (key === "raw" && !isRaw(active.file)) continue;
      const g = element(area, "section", "group");
      const head = element(g, "div", "groupTitle");
      const btn = element(head, "button", "");
      btn.innerHTML =
        icon(symbol) +
        "<strong>" +
        (key === "light"
          ? "Light · relative offsets"
          : key === "ranges"
            ? "Individual color ranges"
            : title) +
        "</strong>" +
        icon(closed.has(key) ? "ChevronRight" : "ChevronDown");
      btn.setAttribute("aria-expanded", !closed.has(key));
      btn.onclick = () => {
        closed.has(key) ? closed.delete(key) : closed.add(key);
        panel();
      };
      toggle(head, title, e[key], (v) => update({ [key]: v }));
      head.lastChild.disabled = !e.enabled;
      if (closed.has(key)) continue;
      const sliders = element(g, "div", "sliders");
      if (!e.enabled || !e[key]) sliders.style.opacity = 0.45;
      if (key === "raw") rawPanel(e, sliders);
      if (key === "ranges") huePanel(sliders, e);
      for (const k of controls)
        slider(
          sliders,
          k,
          e[k],
          ...(k === "exposure"
            ? [-5, 5, 0.01]
            : [key === "detail" ? 0 : -100, 100, 1]),
          (v) => patch({ [k]: v }),
        );
    }
    const ref = element(area, "div", "row option");
    element(
      ref,
      "button",
      "border",
      active.reference ? "Replace reference" : "Attach reference",
    ).onclick = () => by("refPicker").click();
    if (active.reference)
      element(ref, "button", "", "Detach").onclick = () => {
        discardReference();
        active.reference = null;
        scheduleStore();
        split = false;
        by("compare").classList.remove("active");
        draw();
        panel();
      };
    const actions = element(area, "div", "row");
    for (const [label, fn] of [
      ["Virtual copy", duplicate],
      ["Remove", remove],
    ])
      element(actions, "button", "border", label).onclick = fn;
  } else if (tab === "Curves") {
    curveEditor(area, e, {
      patch,
      update,
      remember,
      drag,
      toggle,
      element,
      panel,
    });
  } else if (tab === "HDR") {
    hdrPanel();
  } else {
    heading("Export settings", () => {
      Object.assign(output, {
        ...hdrDefaults,
        ...jpegDefaults,
        box: null,
        type: "jpeg",
        quality: 40,
        edge: 3840,
        metadata: true,
        sidecar: false,
      });
      panel();
      request();
    });
    option("Format", Object.entries(formats), output.type, (v) => {
      changeFamily(family(v));
      output.type = v;
      outputChanged();
    });
    option(
      "Long edge",
      [
        [7680, "8K · 7680 px"],
        [3840, "4K · 3840 px"],
        [2560, "2560 px"],
        [1920, "1920 px"],
        [1440, "1440 px"],
        [1080, "1080 px"],
        [960, "1K · 960 px"],
        [720, "0.7K · 720 px"],
        [0, "Original size"],
        ...(output.box ? [[-1, output.box.join(" × ")]] : []),
      ],
      output.box ? -1 : output.edge,
      (v) => {
        if (v === "-1") return;
        output.edge = +v;
        output.box = null;
        request();
      },
    );
    if (output.type === "jpeg" && matchMedia("(max-width: 920px)").matches) {
      option(
        "JPEG chroma",
        ["4:4:4", "4:2:2", "4:2:0"].map((v, i) => [i, v]),
        output.sampling,
        (v) => {
          output.sampling = +v;
          request();
        },
      );
      setting("Optimize JPEG", output.optimize, (v) => {
        output.optimize = v;
        request();
      });
      setting("Progressive JPEG", output.progressive, (v) => {
        output.progressive = v;
        request();
      });
    }
    slider(
      area,
      "quality",
      output.quality,
      1,
      100,
      1,
      (v) => {
        output.quality = v;
        request();
      },
      false,
    );
    element(area, "button", "border", "HDR settings…").onclick = () =>
      showTab("HDR");
    setting("Preview compression", encoded, (v) => {
      pinned = false;
      encoded = v;
      request();
    });
    setting(
      "Keep RAW and JPEG EXIF and GPS",
      output.metadata,
      (v) => (output.metadata = v),
    );
    setting(
      "Include web settings in ZIP",
      output.sidecar,
      (v) => (output.sidecar = v),
    );
    element(
      area,
      "p",
      "",
      special(output.type)
        ? "Select the file preview to encode at preview resolution. Transparent areas become white."
        : "SDR in sRGB. Transparent areas become white. Sizes are estimates.",
    );
    element(
      area,
      "p",
      "",
      "RAW and JPEG exports can include camera serial numbers and location. Turn off metadata to omit these details.",
    );
    element(
      area,
      "button",
      "border",
      "Export all (" + photos.length + ")",
    ).onclick = () => save(photos);
  }
  area.scrollTop = scroll;
}
// A single busy interval spans queued preview upgrades and overlapping
// exports. A slow operation adds a spinner next to the red footer dot.
let spinnerTimer;
function statusDot() {
  const rendering = busy || saving || !!referenceWorker;
  const spinner = by("spinner");
  if (!rendering) {
    clearTimeout(spinnerTimer);
    spinnerTimer = undefined;
    spinner.hidden = true;
  } else if (spinnerTimer === undefined) {
    spinnerTimer = setTimeout(() => {
      spinner.hidden = false;
    }, 2000);
  }
  by("stage").setAttribute("aria-busy", rendering);
  by("status").classList.toggle("busy", rendering);
  by("status").setAttribute("aria-label", rendering ? "Rendering" : "Idle");
  active?.tile?.classList.toggle("rendering", busy);
}
function changeFamily(next) {
  const current = family(output.type);
  if (current === next) return;
  const keys = [
    "quality",
    "type",
    ...Object.keys(hdrDefaults),
    ...Object.keys(jpegDefaults),
  ];
  outputProfiles[current] = Object.fromEntries(keys.map((k) => [k, output[k]]));
  Object.assign(
    output,
    outputProfiles[next] ?? {
      ...hdrDefaults,
      ...jpegDefaults,
      type: next,
      quality: 40,
    },
  );
}
function outputChanged() {
  panel();
  request();
}
for (const button of document.querySelectorAll("[data-family]")) {
  button.onclick = () => {
    changeFamily(button.dataset.family);
    outputChanged();
  };
}
by("quality").onchange = (e) => {
  output.quality = +e.target.value;
  outputChanged();
};
by("variant").onchange = (e) => {
  output.type = e.target.value;
  outputChanged();
};
by("chroma").onchange = (e) => {
  output.sampling = e.target.selectedIndex;
  request();
};
for (const key of ["optimize", "progressive"])
  by(key).onchange = (e) => {
    output[key] = e.target.checked;
    request();
  };
by("hdrDisplay").onchange = (e) => {
  hdrDisplay = e.target.checked;
  draw();
  scheduleStore();
};
function customBox() {
  const dims = ["outWidth", "outHeight"].map((id) => by(id).valueAsNumber);
  if (!dims.every((n) => Number.isInteger(n) && n >= 1 && n <= 16384)) {
    note("Enter dimensions between 1 and 16384 pixels.");
    toolbar();
    return;
  }
  output.edge = 0;
  output.box = dims;
  outputChanged();
}
by("outWidth").onchange = by("outHeight").onchange = customBox;
by("resolutionChoice").onchange = (e) => {
  if (e.target.value === "-1") {
    customBox();
    by("outWidth").select();
    return;
  }
  output.edge = +e.target.value;
  output.box = null;
  outputChanged();
};
function toolbar() {
  const type = output.type;
  for (const button of document.querySelectorAll("[data-family]")) {
    const selected = button.dataset.family === family(type);
    button.classList.toggle("active", selected);
    button.setAttribute("aria-pressed", selected);
  }
  by("variant").hidden = family(type) !== "avif";
  by("variant").value = type;
  by("jpegControls").hidden = type !== "jpeg";
  by("chroma").selectedIndex = output.sampling;
  by("optimize").checked = output.optimize;
  by("progressive").checked = output.progressive;
  const picker = by("quality");
  if (picker.value !== String(output.quality)) {
    picker.replaceChildren();
    for (let q = 1; q <= 100; q++)
      if (q % 10 === 0 || q === output.quality)
        picker.add(new Option("Q" + q, q, false, q === output.quality));
  }
  const resolution = by("resolutionChoice");
  const choice = output.box ? -1 : output.edge;
  if (![...resolution.options].some((o) => o.value === String(choice)))
    resolution.add(new Option(choice + " px", choice));
  resolution.value = choice;
  const dims = output.box ?? [frame?.width, frame?.height];
  for (const [i, id] of ["outWidth", "outHeight"].entries()) {
    if (document.activeElement !== by(id)) by(id).value = dims[i] ?? "";
    by(id).title = frame
      ? "Actual output " + frame.width + " × " + frame.height + " px"
      : "Output fit box";
  }
  const e = active?.edit;
  const { turn, crop, points, curves, matrix, smoothCurve, ...neutral } =
    defaults();
  const modified = {
    HDR: isHDR(type),
    Curves:
      e &&
      (!e.curves ||
        e.points.length !== 2 ||
        e.points.some(([a, b]) => a !== b) ||
        e.matrix.some((r) => r.some(Boolean))),
    Edit:
      e &&
      Object.entries(neutral).some(([k, v]) =>
        k === "sectors" ? e.sectors.some((r) => r.some(Boolean)) : e[k] !== v,
      ),
  };
  for (const b of document.querySelectorAll("nav button")) {
    b.dataset.modified = !!modified[b.dataset.tab];
    b.setAttribute("aria-pressed", b.dataset.tab === tab);
  }
  updatePreviewButtons();
}
function updatePreviewButtons() {
  const original = holding || pinned;
  by("hdrDisplay").checked = hdrDisplay && !hHeld;
  by("srgb").textContent = original
    ? "Original"
    : encoded
      ? "File · SDR"
      : "Adjustments · SDR";
  for (const [id, on] of [
    ["file", original],
    ["adjusted", !original && !encoded],
    ["encoded", !original && encoded],
  ]) {
    by(id).classList.toggle("active", on);
    by(id).setAttribute("aria-pressed", on);
    by(id).disabled = !active;
  }
}
for (const id of ["file", "adjusted", "encoded"])
  by(id).onclick = () => {
    pinned = id === "file";
    encoded = id === "encoded";
    draw();
    request();
    if (tab === "Output") panel();
  };
const saveOptions = by("saveOptions");
const popovers = typeof saveOptions.hidePopover === "function";
const menuOpen = () =>
  popovers ? saveOptions.matches(":popover-open") : !saveOptions.hidden;
function closeMenu() {
  if (popovers) saveOptions.hidePopover();
  else saveOptions.hidden = true;
}
// Qt 6.4 and 6.5 predate the HTML popover API.
if (!popovers) {
  saveOptions.hidden = true;
  Object.assign(saveOptions.style, { position: "fixed", zIndex: 20 });
  document.addEventListener("pointerdown", (event) => {
    if (!event.target.closest("#saveMenu, #saveOptions")) closeMenu();
  });
}
by("saveMenu").onclick = () => {
  if (!popovers) saveOptions.hidden = !saveOptions.hidden;
  const rect = by("saveMenu").getBoundingClientRect();
  Object.assign(by("saveOptions").style, {
    right: innerWidth - rect.right + "px",
    top: rect.bottom + 5 + "px",
  });
};
for (const [id, action] of Object.entries({
  saveAll: () => save(photos),
  saveSettings: () => showTab("Output"),
  saveSession: () => by("session").click(),
  saveHelp: () => by("help").click(),
}))
  by(id).onclick = () => {
    closeMenu();
    action();
  };
function hdrPanel() {
  heading("HDR", () => {
    Object.assign(output, hdrDefaults);
    outputChanged();
  });
  const slot = element(area.firstChild, "span", "");
  area.firstChild.insertBefore(slot, area.firstChild.querySelector("button"));
  toggle(slot, "Enable HDR", isHDR(output.type), (on) => {
    output.type = on
      ? family(output.type) === "jpeg"
        ? "ultra"
        : "pq"
      : family(output.type);
    outputChanged();
  });
  if (!isHDR(output.type)) {
    element(
      area,
      "p",
      "",
      "Enable HDR to adjust " +
        (output.type === "jpeg"
          ? "Ultra HDR JPEG gain maps."
          : "10-bit PQ AVIF output."),
    );
    return;
  }
  function card(title, keys) {
    const g = element(area, "section", "group");
    element(g, "div", "groupTitle", title);
    for (const [key, , min, max, step] of hdrControls)
      if (keys.includes(key))
        slider(
          g,
          key,
          output[key],
          min,
          max,
          step,
          (v) => {
            output[key] = v;
            request();
          },
          false,
        );
    return g;
  }
  card("HDR mapping", [
    "strength",
    "headroom",
    "sceneScale",
    "threshold",
    "transition",
  ]);
  if (output.type === "ultra") {
    const g = card("Gain map encoding", ["mapScale", "mapQuality", "mapGamma"]);
    option(
      "Ultra HDR preset",
      [
        [0, "Realtime"],
        [1, "Best quality"],
      ],
      output.preset,
      (v) => {
        output.preset = +v;
        request();
      },
      g,
    );
    setting(
      "RGB gain map",
      output.multi,
      (v) => {
        output.multi = v;
        request();
      },
      g,
    );
  }
  element(
    area,
    "p",
    "",
    available()
      ? "Hold H to check SDR."
      : "SDR preview on this display. The export still contains HDR.",
  );
  element(
    area,
    "p",
    "",
    "Calibrated JPEGs use their embedded gain. Other sources use generated highlights. Ultra HDR rounds odd dimensions down.",
  );
}
function summary() {
  toolbar();
  by("format").textContent = formats[output.type];
  by("sourceSize").textContent = active
    ? active.file.name.split(".").pop().toUpperCase() +
      " · " +
      size(active.file.size)
    : "—";
  const estimate = frame?.estimate ? frame.estimate : null;
  by("estimate").textContent = estimate ? "≈ " + size(estimate) : "—";
  by("savings").textContent = "";
  if (!frame || !active || !estimate) return;
  const diff = Math.round((estimate / active.file.size - 1) * 100);
  by("savings").textContent = (diff > 0 ? "+" : "") + diff + "%";
  by("settings").title =
    frame.width + " × " + frame.height + " · Output settings";
}
let saveCompleted = 0, saveTotal = 0;
let saving = false,
  editing = false;
async function save(items) {
  if (!items.length || saving || crop) return;
  saveCompleted=0;saveTotal=items.length;
  saving = true;
  strip();
  const jobs = items.map(job);
  let destination;
  if (standalone() && window.showSaveFilePicker) {
    // A system picker must open during the click, before encoding starts.
    const { name, type, extension } = exportTarget(jobs);
    try {
      destination = await window.showSaveFilePicker({
        suggestedName: name,
        types: [
          {
            description: extension.toUpperCase(),
            accept: { [type]: ["." + extension] },
          },
        ],
        excludeAcceptAllOption: true,
      });
      if (
        photos.some((p) =>
          [p.file, p.reference].some(
            (file) =>
              file?.name?.toLowerCase() === destination.name.toLowerCase(),
          ),
        )
      ) {
        throw Error("Choose a different filename to keep the original photo.");
      }
    } catch (error) {
      saving = false;
      strip();
      if (error.name !== "AbortError") note(error.message, 0);
      return;
    }
  }
  const exporter = worker();

  function finish() {
    exporter.terminate();
    saving = false;
    strip();
  }
  exporter.onerror = () => {
    finish();
    note("Export failed. Try a smaller size.", 0);
  };
  exporter.onmessage = async ({ data }) => {
    if (data.progress != null) {
      saveCompleted = data.progress;
      by("export").dataset.progress = saveCompleted + "/" + saveTotal;
      return;
    }
    if (data.error) {
      finish();
      return note(data.error, 0);
    }
    if (destination) {
      try {
        const writer = await destination.createWritable();
        await data.blob.stream().pipeTo(writer);
        note(
          "Saved · " + destination.name + " · " + size(data.blob.size),
          5500,
        );
      } catch (error) {
        note("Could not save. " + error.message, 0);
      } finally {
        finish();
      }
      return;
    }
    finish();
    const a = document.createElement("a");
    a.href = URL.createObjectURL(data.blob);
    a.download = data.name;
    a.click();
    setTimeout(() => URL.revokeObjectURL(a.href), 60000);
    note(
      "Download requested · " + data.name + " · " + size(data.blob.size),
      5500,
    );
  };
  exporter.postMessage({ jobs });
}
by("export").onclick = () => save([...selected]);
const box = by("cropbox");
function bounds() {
  const b = $("#live canvas").getBoundingClientRect(),
    s = by("stage").getBoundingClientRect();
  return { x: b.x - s.x, y: b.y - s.y, w: b.width, h: b.height };
}
function positionCrop() {
  if (!crop || !frame) return;
  const [x, y, w, h] = crop.crop,
    r = bounds();
  Object.assign(box.style, {
    left: r.x + x * r.w + "px",
    top: r.y + y * r.h + "px",
    width: w * r.w + "px",
    height: h * r.h + "px",
  });
  const [W, H] = crop.turn % 2 ? [frame.sh, frame.sw] : [frame.sw, frame.sh];
  by("cropSize").textContent = Math.round(w * W) + " × " + Math.round(h * H);
}
function cropMode(next, commit = false) {
  if (commit) {
    remember();
    for (const p of selected) p.edit = { ...p.edit, ...crop };
  }
  crop = next;
  document.body.classList.toggle("cropping", !!crop);
  box.hidden = by("cropbar").hidden = !crop;
  for (const id of [
    "undo",
    "redo",
    "compare",
    "import",
    "eye",
    "export",
    "saveMenu",
  ])
    by(id).disabled = !!crop;
  for (const b of document.querySelectorAll(
    "[data-tab],#encoding input,#encoding select,#encoding button,#resolution input,#resolution select",
  ))
    b.disabled = !!crop;
  by("crop").classList.toggle("active", !!crop);
  if (!crop) strip();
  by("ratio").value = next && next.crop[2] === next.crop[3] ? -1 : -2;
  zoom = 1;
  offset = [0, 0];
  draw();
  request();
}
by("crop").onclick = (e) => {
  if (active && (e.metaKey || e.ctrlKey)) {
    const full = identity();
    const changed = [...selected].some(
      ({ edit }) => edit.turn || edit.crop.some((v, i) => v !== full[i]),
    );
    if (!changed && !crop) return;
    crop = { crop: full, turn: 0 };
    return cropMode(null, changed);
  }
  if (crop) return by("apply").click();
  if (!frame) return;
  eye(false);
  cropMode({ crop: [...active.edit.crop], turn: active.edit.turn });
};
by("turn").onclick = () => {
  const [x, y, w, h] = crop.crop;
  crop.crop = [Math.max(0, 1 - y - h), x, h, w];
  crop.turn = (crop.turn + 1) % 4;
  by("ratio").value = -2;
  request();
};
by("clearCrop").onclick = () => cropMode({ crop: identity(), turn: 0 });
by("apply").onclick = () => cropMode(null, true);
by("cancel").onclick = () => cropMode(null);
function aspect() {
  const a = +by("ratio").value;
  if (a === -2) return crop.crop[2] / crop.crop[3];
  return a < 0
    ? 1
    : a * (crop.turn % 2 ? frame.sw / frame.sh : frame.sh / frame.sw);
}
by("ratio").onchange = () => {
  if (by("ratio").value === "-2") return;
  const ratio = aspect();
  if (!ratio) return;
  const w = Math.min(1, ratio),
    h = w / ratio;
  crop.crop = [(1 - w) / 2, (1 - h) / 2, w, h];
  positionCrop();
};
box.onpointerdown = (e) => {
  const corner = e.target.dataset.corner,
    r = bounds(),
    [x, y, w, h] = crop.crop;
  drag(e, (ev) => {
    const dx = (ev.clientX - e.clientX) / r.w,
      dy = (ev.clientY - e.clientY) / r.h;
    if (!corner)
      crop.crop = [clamp(x + dx, 0, 1 - w), clamp(y + dy, 0, 1 - h), w, h];
    else {
      const left = corner.endsWith("w"),
        top = corner.startsWith("n");
      const ax = left ? x + w : x,
        ay = top ? y + h : y,
        maxW = left ? ax : 1 - ax,
        maxH = top ? ay : 1 - ay;
      let width = clamp(w + (left ? -dx : dx), 0.03, maxW),
        height = clamp(h + (top ? -dy : dy), 0.03, maxH);
      const a = ev.shiftKey ? 0 : aspect();
      if (a) {
        width = Math.min(
          maxW,
          maxH * a,
          Math.abs(dx) > Math.abs(dy) ? width : height * a,
        );
        height = width / a;
      }
      crop.crop = [
        left ? ax - width : ax,
        top ? ay - height : ay,
        width,
        height,
      ];
    }
    positionCrop();
  });
};
by("help").onclick = () => by("info").showModal();
by("closeHelp").onclick = () => by("info").close();
for (const [key, action] of [
  ["⌘O / ⌘S", "Import / export"],
  ["← / →", "Previous / next"],
  ["Space", "Hold for original"],
  ["B", "Compare side by side"],
  ["C", "Crop and rotate"],
  ["⌘click Crop", "Reset crop and rotation"],
  ["⇧← / ⇧→", "Extend selection"],
  ["⌘X / F / Esc", "Image only / exit"],
  ["H", "Hold for SDR display"],
  ["⌘0 / ⌘2–8", "Actual size / magnify"],
  ["⌘+ / ⌘− / ⌘1", "Zoom in / out / fit"],
  ["P or Z", "Pick"],
  ["X", "Reject"],
  ["U", "Unmark"],
  ["⌘D", "Virtual copy"],
  ["⌘A", "Select all"],
  ["⌘C / ⌘V", "Copy / paste edits"],
  ["Delete", "Remove selected"],
  ["⌘Z / ⇧⌘Z", "Undo / redo"],
]) {
  element(by("keys"), "kbd", "", shortcuts(key));
  element(by("keys"), "span", "", action);
}
let clipboard;
window.onkeydown = (e) => {
  if (!popovers && e.key === "Escape" && menuOpen()) return closeMenu();
  if (e.defaultPrevented || $("dialog[open]") || menuOpen()) return;
  const k = e.key.toLowerCase(),
    cmd = e.metaKey || e.ctrlKey;
  if (crop) {
    if (cmd && ["o", "s"].includes(k)) e.preventDefault();
    if (k === "escape") by("cancel").click();
    if (k === "enter") by("apply").click();
    return;
  }
  if (e.target.matches("input[type=number]")) {
    if (k === "enter") e.target.blur();
    return;
  }
  if (k === "escape") {
    document.body.classList.remove("focus");
    draw();
    note("");
    return;
  }
  if (cmd && k === "o") {
    e.preventDefault();
    by("import").click();
    return;
  }
  if (
    !active ||
    (!cmd && e.target.matches("select") && k.startsWith("arrow")) ||
    e.altKey
  )
    return;
  if (
    !cmd &&
    e.target.matches("input[type=checkbox]") &&
    k === " " &&
    e.target.matches(":focus-visible")
  )
    return;
  if (!cmd && e.target.matches("input") && k.startsWith("arrow")) return;
  if (!cmd && e.shiftKey && (k === "arrowleft" || k === "arrowright")) {
    e.preventDefault();
    select(photos[photos.indexOf(active) + (k === "arrowright" ? 1 : -1)], e);
    return;
  }
  if (!cmd && k === "h" && !e.repeat) {
    hHeld = true;
    draw();
    return;
  }
  if (e.ctrlKey && k === " " && active.reference) {
    e.preventDefault();
    if (!e.repeat) {
      referenceHold = true;
      draw();
    }
    return;
  }
  if (cmd && /^[02-8]$/.test(k)) {
    e.preventDefault();
    magnify((+k || 1) / fitScale);
    return;
  }
  let action = cmd
    ? {
        s: "export",
        x: "full",
        delete: remove,
        d: duplicate,
        z: e.shiftKey ? "redo" : "undo",
        a: () => {
          selected = new Set(photos);
          strip();
        },
        c: () => {
          clipboard = active.edit;
          note("Edits copied");
        },
        v: () => {
          if (clipboard) update(clipboard);
        },
        1: "fit",
        "+": "plus",
        "=": "plus",
        "-": "minus",
        arrowleft: "prev",
        arrowright: "next",
        backspace: remove,
      }[k]
    : {
        arrowleft: "prev",
        arrowright: "next",
        p: () => mark("♥"),
        z: () => mark("♥"),
        x: () => mark("X"),
        u: () => mark(""),
        b: "compare",
        c: "crop",
        f: "full",
        backspace: remove,
        delete: remove,
        " ": () => eye(true),
      }[k];
  if (!action) return;
  e.preventDefault();
  if (e.repeat && !k.startsWith("arrow")) return;
  if (typeof action === "string") by(action).click();
  else action();
};
window.onkeyup = (e) => {
  if (e.key.toLowerCase() === "h") {
    hHeld = false;
    draw();
  }
  if (e.key === " ") release();
};

let remembering = false,
  debounce,
  generation = 0,
  revision = 0;
const status = by("storageStatus");
by("session").onclick = () => by("storage").showModal();
by("closeStorage").onclick = () => by("storage").close();
function scheduleStore() {
  if (!remembering || demo) return;
  clearTimeout(debounce);
  status.textContent = "Saving…";
  const token = ++generation;
  debounce = setTimeout(() => persist(token), 250);
}
async function persist(token) {
  const state = remembering
    ? {
        photos,
        active: photos.indexOf(active),
        selected: photos.map((p) => selected.has(p)),
        output: { ...output },
        outputProfiles: structuredClone(outputProfiles),
        scope: by("scope").value,
        tab,
        hdrDisplay,
      }
    : null;
  try {
    await storeSession(state);
    if (token !== generation) return;
    revision = token;
    status.textContent = remembering
      ? "Saved in this browser"
      : "No session stored";
  } catch (error) {
    if (token !== generation) return;
    status.textContent = "Storage failed. " + error.message;
    note(status.textContent, 0);
  }
}
by("remember").onchange = () => {
  clearTimeout(debounce);
  remembering = by("remember").checked;
  status.textContent = remembering ? "Saving…" : "Removing stored copies…";
  if (remembering && demo) {
    status.textContent = "Waiting for imported photos";
    return;
  }
  persist(++generation);
};
window.addEventListener("beforeunload", (e) => {
  if (saving || (remembering && generation !== revision)) {
    e.preventDefault();
    e.returnValue = true;
  }
});
async function start() {
  try {
    const state = await restoreSession();
    if (photos.length) return;
    if (state) {
      remembering = by("remember").checked = true;
      status.textContent = "Saved in this browser";
      photos = state.photos;
      for (const p of photos) {
        p.edit = { ...defaults(), smoothCurve: false, ...p.edit };
        delete p.edit.influence;
      }
      outputProfiles = {};
      for (const profile of Object.values(state.outputProfiles || {})) {
        if (!Object.hasOwn(formats, profile.type) && profile.type !== "heic")
          continue;
        const type = outputType(profile.type);
        outputProfiles[family(type)] = { ...profile, type };
      }
      for (const p of photos) sequence = Math.max(sequence, p.source);
      selected = new Set(photos.filter((_, i) => state.selected[i]));
      Object.assign(output, state.output, {
        type: outputType(state.output.type),
      });
      const scope = by("scope");
      if ([...scope.options].some((option) => option.value === state.scope))
        scope.value = state.scope;
      by("graph").hidden = scope.value === "None";
      tab = state.tab;
      hdrDisplay = state.hdrDisplay;
      const current = photos[state.active];
      photos.sort(chronological);
      activate(current);
      queue.push(...photos);
      fillStrip();
      return;
    }
  } catch (error) {
    status.textContent = "Cannot restore. " + error.message;
  }
  if (!photos.length) samples();
}
setupDisplay(by("hdr"), () => {
  draw();
  if (tab === "HDR") panel();
});
start().then(() =>
  receiveFiles((files) => {
    if (crop) return note("Finish cropping, then open the photos again.", 0);
    return load(files);
  }, note),
);
