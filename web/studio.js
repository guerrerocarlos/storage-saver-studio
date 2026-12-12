import {
  development,
  formats,
  hdrDefaults,
  isHDR,
  special,
  isRaw,
  validateRaw,
} from "./options.js";
import { restoreSession, storeSession } from "./session.js";
import { available, present, setupDisplay } from "./display.js";
let hdrDisplay = true,
  hHeld = false;
const $ = (s) => document.querySelector(s),
  by = (id) => document.getElementById(id);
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
const url = URL.createObjectURL(
  new Blob([WORKER], { type: "text/javascript" }),
);
function worker() {
  return new Worker(url);
}
// A single preview worker owns the developed sample. Changes while it is
// busy only set pending, so its next request reads the latest controls.
const preview = worker();
function job(p) {
  return { id: p.source, file: p.file, edit: p.edit, output };
}
function bitmap(canvas, image) {
  canvas.width = image.width;
  canvas.height = image.height;
  canvas.getContext("2d").drawImage(image, 0, 0);
}
function thumbnail(p, blob) {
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
      if (photos.includes(p) && !p.thumb && data.thumb)
        thumbnail(p, data.thumb);
      next();
    };
    thumbs.onerror = () => {
      thumbs.terminate();
      thumbs = null;
      fillStrip();
    };
    thumbs.postMessage({ ...job(p), thumbnail: true });
    return;
  }
  thumbs?.terminate();
  thumbs = null;
}
function tile(p) {
  let el = p.tile;
  el.className = [
    p === active ? "current" : "",
    selected.has(p) ? "selected" : "",
    p.mark === "X" ? "rejected" : "",
  ].join(" ");
  el.setAttribute("aria-pressed", String(selected.has(p)));
  el.title = p.name + " · Shift for range · ⌘/Ctrl to toggle";
  el.setAttribute("aria-label", p.name);
  el.innerHTML = p.thumb ? '<img draggable="false" alt="">' : icon("FileImage");
  if (p.thumb) el.firstChild.src = p.thumb;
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
    selected.size > 1 ? "Export (" + selected.size + ")" : "Export";
  by("prev").disabled = !active || active === photos[0];
  by("next").disabled = !active || active === photos.at(-1);
  for (const id of ["crop", "eye", "compare", "full", "fit", "minus", "plus"])
    by(id).disabled = !active;
  by("export").disabled = !active || saving;
  by("empty").hidden = !!active;
  by("name").textContent = active?.name || "";
  by("undo").disabled = !undo.length;
  by("redo").disabled = !redo.length;
}
let anchor;
function select(p, e = {}) {
  if (!p || crop) return;
  if (e.shiftKey && photos.includes(anchor)) {
    const [a, b] = [photos.indexOf(anchor), photos.indexOf(p)].sort(
      (x, y) => x - y,
    );
    selected = new Set(photos.slice(a, b + 1));
  } else {
    if (e.metaKey || e.ctrlKey) {
      if (selected.has(p)) {
        if (selected.size === 1) return;
        selected.delete(p);
        p = selected.has(active) ? active : [...selected].at(-1);
      } else selected.add(p);
    } else selected = new Set([p]);
    anchor = p;
  }
  activate(p);
}
function discardReference() {
  referenceWorker?.terminate();
  referenceWorker = null;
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
  function done(error) {
    task.terminate();
    if (task !== referenceWorker) return;
    referenceWorker = null;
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
function activate(p) {
  if (active !== p) {
    editing = false;
    discardReference();
    holding = false;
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
  owner = {
    active,
    crop: !!crop,
    turn: crop?.turn ?? active.edit.turn,
    rect: (crop ? identity() : active.edit.crop).join(),
  };
  pending = false;
  const task = {
    ...job(active),
    draft: editing && (!encoded || special(output.type)),
    scope: by("scope").value,
    encoded: encoded && !crop && !special(output.type),
    eye: holding,
  };
  if (crop) task.edit = { ...active.edit, crop: identity(), turn: crop.turn };
  preview.postMessage(task);
}
preview.onerror = (e) => {
  busy = false;
  note("Preview unavailable. " + e.message, 0);
};
preview.onmessage = ({ data: r }) => {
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
    if (!r.estimate && frame && !special(output.type))
      r.estimate = frame.estimate;
    frame = r;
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
};
function draw() {
  if (!frame) return;
  by("placeholder").hidden = true;
  const comparing = split && !crop;
  by("left").hidden = !comparing;
  $("#live label").hidden = !comparing && !holding;
  $("#live label").textContent = holding ? "Original" : "Edited";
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
    useReference ? refImage : holding ? frame.original : frame.shown,
  );
  present(
    by("hdr"),
    frame,
    hdrDisplay &&
      !hHeld &&
      !holding &&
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
  if (crop || !frame) return;
  const next = clamp(f, 1, 12);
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
by("full").onclick = () => document.body.classList.toggle("focus");
by("stage").ondblclick = () => {
  if (!crop && active) by("full").click();
};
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
  remember();
  const clear = [...selected].every((p) => p.mark === value);
  for (const p of selected) p.mark = clear ? "" : value;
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
    const copy = { ...p, name: p.name + " · Copy", tile: null, thumb: null };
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
  ]))
    if (p.thumb) URL.revokeObjectURL(p.thumb);
  photos = [];
  undo = [];
  redo = [];
  queue = [];
}
function applyRecipe(data) {
  const e = data.edit && { ...development, ...data.edit };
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
        p.every((n) => Number.isInteger(n) && n >= 0 && n <= 255) &&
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
  clean.sectors = e.sectors;
  if (Math.abs(e.exposure) > 5 || e.smooth < 0 || e.sharpen < 0)
    throw Error("Invalid adjustment");
  const out = data.output;
  if (
    out &&
    Object.hasOwn(formats, out.type) &&
    [0, 3840, 2560, 1920, 1440, 1080].includes(out.edge) &&
    Number.isInteger(out.quality) &&
    out.quality >= 1 &&
    out.quality <= 100
  ) {
    // Keep local privacy and download preferences when applying someone else's recipe.
    Object.assign(output, {
      type: out.type,
      strength: Number.isFinite(out.strength) ? clamp(out.strength, 0, 2) : 1,
      headroom: [2, 4, 8].includes(out.headroom) ? out.headroom : 4,
      edge: out.edge,
      quality: out.quality,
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
  files = files.filter((f) =>
    /\.(jpe?g|png|webp|avif|heic|heif|cr[23]|nef|arw|dng|raf|raw|rw2|pef|orf|srw|nrw|3fr|iiq)$/i.test(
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
    e.target.closest("#stage")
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
  ["color", "Color", "Palette", ["warmth", "tint", "vibrance", "saturation"]],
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
function rawPanel(e) {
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
    );
  }
  setting("Auto brightness", e.autoBright, (v) => update({ autoBright: v }));
  for (const [key, min, max, step] of [
    ["rawEV", -2, 2, 0.01],
    ["preserve", 0, 100, 1],
    ["denoise", 0, 100, 1],
    ["median", 0, 5, 1],
  ]) {
    slider(area, key, e[key], min, max, step, (v) => patch({ [key]: v }));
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
  btn.innerHTML = icon("RotateCcw") + label;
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
function slider(parent, key, value, low, high, step, fn, save = true) {
  const label =
    key === "rawEV" ? "RAW EV" : key[0].toUpperCase() + key.slice(1);
  const row = element(parent, "div", "row");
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
  range.oninput = () => {
    editing = true;
    apply(range.value);
  };
  range.onchange = () => {
    editing = false;
    tracking = false;
    request();
  };
  range.ondblclick = () => {
    apply(key === "strength" ? 1 : low === 1 ? 40 : 0);
    tracking = false;
  };
  number.onchange = () => {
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
function option(name, values, current, fn) {
  const row = element(area, "div", "row option");
  const label = element(row, "label", "", name);
  const select = element(row, "select", "");
  select.id = label.htmlFor = "opt-" + name.replaceAll(" ", "");
  for (const [v, text] of values)
    select.add(new Option(text, v, false, v === current));
  select.onchange = () => fn(select.value);
}
function setting(name, on, fn) {
  const row = element(area, "div", "row option");
  element(row, "label", "", name);
  toggle(row, name, on, fn);
}
function heading(name, reset) {
  const row = element(area, "div", "heading", name);
  resetButton(row, "Reset", reset);
}
function showTab(next) {
  tab = next;
  area.scrollTop = 0;
  scheduleStore();
  panel();
}
for (const b of document.querySelectorAll("[data-tab]"))
  b.onclick = () => showTab(b.dataset.tab);
by("settings").onclick = () => showTab("Output");
function panel() {
  const scroll = area.scrollTop;
  area.replaceChildren();
  for (const b of document.querySelectorAll("[data-tab]"))
    b.classList.toggle("active", b.dataset.tab === tab);
  if (!active) return;
  const e = active.edit;
  if (tab === "Edit") {
    heading("Adjustments", () => {
      const { turn, crop, points, curves, ...clean } = defaults();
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
        title +
        "</strong>" +
        icon(closed.has(key) ? "ChevronRight" : "ChevronDown");
      btn.setAttribute("aria-expanded", !closed.has(key));
      btn.onclick = () => {
        closed.has(key) ? closed.delete(key) : closed.add(key);
        panel();
      };
      toggle(head, title, e[key], (v) => update({ [key]: v }));
      if (closed.has(key)) continue;
      const sliders = element(g, "div", "sliders");
      if (!e.enabled || !e[key]) sliders.style.opacity = 0.45;
      if (key === "raw") rawPanel(e);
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
    heading("Luminance", () =>
      update({ curves: true, points: defaults().points }),
    );
    const canvas = element(area, "canvas", "");
    canvas.id = "curve";
    canvas.width = canvas.height = 600;
    canvas.setAttribute("aria-label", "Luminance curve");
    setting("Enable curve", e.curves, (v) => update({ curves: v }));
    element(
      area,
      "p",
      "",
      "Click the line to add a point. Drag points to adjust luminance. Double-click an interior point to remove it.",
    );
    curveEditor(canvas);
  } else {
    heading("Export settings", () => {
      Object.assign(output, {
        ...hdrDefaults,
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
      output.type = v;
      panel();
      request();
    });
    option(
      "Long edge",
      [
        [3840, "4K · 3840 px"],
        [2560, "2560 px"],
        [1920, "1920 px"],
        [1440, "1440 px"],
        [1080, "1080 px"],
        [0, "Original size"],
      ],
      output.edge,
      (v) => {
        output.edge = +v;
        request();
      },
    );
    if (output.type !== "png")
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
    if (isHDR(output.type)) {
      option(
        "Headroom",
        [
          [2, "2×"],
          [4, "4×"],
          [8, "8×"],
        ],
        output.headroom,
        (v) => {
          output.headroom = +v;
          request();
        },
      );
      slider(
        area,
        "strength",
        output.strength,
        0,
        2,
        0.01,
        (v) => {
          output.strength = v;
          request();
        },
        false,
      );
      setting("HDR display", hdrDisplay, (v) => {
        hdrDisplay = v;
        draw();
      });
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
        "Calibrated JPEGs use their embedded gain. Other SDR images use generated highlight expansion. Ultra HDR rounds odd dimensions down.",
      );
    }
    if (!special(output.type))
      setting("Preview compression", encoded, (v) => {
        encoded = v;
        request();
      });
    if (output.type === "jpeg" || special(output.type))
      setting(
        "Keep JPEG EXIF and GPS",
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
        ? "Full codec compression runs on export. Transparent areas become white."
        : "SDR in sRGB. Transparent areas become white. Sizes are estimates.",
    );
    if (output.type === "jpeg" || special(output.type))
      element(
        area,
        "p",
        "",
        "Only JPEG inputs can pass through selected capture details. Disable metadata to remove location data.",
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
function curveEditor(canvas) {
  const c = canvas.getContext("2d"),
    points = structuredClone(active.edit.points);
  const pos = (n) => 12 + (n * 576) / 255;
  function paint() {
    c.fillStyle = "#101113";
    c.fillRect(0, 0, 600, 600);
    c.strokeStyle = "#38393b";
    c.lineWidth = 2;
    for (let i = 12; i < 600; i += 144) {
      c.strokeRect(i, 12, 0, 576);
      c.strokeRect(12, i, 576, 0);
    }
    c.beginPath();
    c.moveTo(12, 588);
    c.lineTo(588, 12);
    c.stroke();
    c.strokeStyle = "#eee";
    c.lineWidth = 3;
    c.beginPath();
    for (const [x, y] of points) c.lineTo(pos(x), pos(255 - y));
    c.stroke();
    for (const [x, y] of points) {
      c.beginPath();
      c.arc(pos(x), pos(255 - y), 9, 0, Math.PI * 2);
      c.fillStyle = "white";
      c.fill();
    }
  }
  function coords(ev) {
    const r = canvas.getBoundingClientRect();
    return [ev.clientX - r.x, r.bottom - ev.clientY].map((v) =>
      Math.round(255 * clamp(((v / r.width) * 600 - 12) / 576)),
    );
  }
  function commit() {
    paint();
    patch({ points: structuredClone(points) });
  }
  canvas.onpointerdown = (e) => {
    let [x, y] = coords(e);
    let i = points.findIndex((p) => Math.abs(p[0] - x) < 9);
    remember();
    if (i < 0) {
      i = points.findIndex((p) => p[0] > x);
      points.splice(i, 0, [x, y]);
      commit();
    }
    drag(e, (ev) => {
      const [x, y] = coords(ev);
      points[i] = [
        i && i < points.length - 1
          ? clamp(x, points[i - 1][0] + 1, points[i + 1][0] - 1)
          : points[i][0],
        y,
      ];
      commit();
    });
  };
  canvas.ondblclick = (e) => {
    const [x] = coords(e),
      i = points.findIndex((p) => Math.abs(p[0] - x) < 9);
    if (i > 0 && i < points.length - 1) {
      remember();
      points.splice(i, 1);
      commit();
    }
  };
  paint();
}
function summary() {
  const type = formats[output.type];
  by("format").textContent = [
    type,
    output.edge === 3840
      ? "4K"
      : output.edge
        ? output.edge + " px"
        : "Original",
    output.type === "png" ? "Lossless" : "Q" + output.quality,
  ].join("  ·  ");
  by("sourceSize").textContent = active ? size(active.file.size) : "—";
  by("estimate").textContent = frame?.estimate
    ? "≈ " + size(frame.estimate)
    : "—";
  by("savings").textContent = "";
  if (!frame || !active || !frame.estimate) return;
  const diff = Math.round((frame.estimate / active.file.size - 1) * 100);
  by("savings").textContent = (diff > 0 ? "+" : "") + diff + "%";
  by("settings").title =
    frame.width + " × " + frame.height + " · Output settings";
}
let saving = false,
  editing = false;
function save(items) {
  if (!items.length || saving || crop) return;
  saving = true;
  strip();
  const exporter = worker();
  note(
    "Preparing " +
      items.length +
      " " +
      (items.length === 1 ? "photo" : "photos") +
      "…",
    0,
  );
  function finish() {
    exporter.terminate();
    saving = false;
    strip();
  }
  exporter.onerror = () => {
    finish();
    note("Export failed. Try a smaller size.", 0);
  };
  exporter.onmessage = ({ data }) => {
    finish();
    if (data.error) return note(data.error, 0);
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
  exporter.postMessage({ jobs: items.map(job) });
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
    "crop",
    "export",
  ])
    by(id).disabled = !!crop;
  if (!crop) strip();
  by("ratio").value = next && next.crop[2] === next.crop[3] ? -1 : 0;
  zoom = 1;
  offset = [0, 0];
  draw();
  request();
}
by("crop").onclick = () => {
  if (!frame) return;
  eye(false);
  cropMode({ crop: [...active.edit.crop], turn: active.edit.turn });
};
by("turn").onclick = () => {
  const [x, y, w, h] = crop.crop;
  crop.crop = [Math.max(0, 1 - y - h), x, h, w];
  crop.turn = (crop.turn + 1) % 4;
  by("ratio").value = 0;
  request();
};
by("clearCrop").onclick = () => cropMode({ crop: identity(), turn: 0 });
by("apply").onclick = () => cropMode(null, true);
by("cancel").onclick = () => cropMode(null);
function aspect() {
  const a = +by("ratio").value;
  return a < 0
    ? 1
    : a * (crop.turn % 2 ? frame.sw / frame.sh : frame.sh / frame.sw);
}
by("ratio").onchange = () => {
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
  ["F / Esc", "Image only / exit"],
  ["⌘+ / ⌘− / ⌘1", "Zoom in / out / fit"],
  ["P / X", "Pick / reject"],
  ["⌘D", "Virtual copy"],
  ["⌘A", "Select all"],
  ["⌘C / ⌘V", "Copy / paste edits"],
  ["Delete", "Remove selected"],
  ["⌘Z / ⇧⌘Z", "Undo / redo"],
]) {
  element(by("keys"), "kbd", "", key);
  element(by("keys"), "span", "", action);
}
let clipboard;
window.onkeydown = (e) => {
  if (by("info").open || by("storage").open) return;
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
  if (!cmd && e.target.matches("input") && k.startsWith("arrow")) return;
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
  let action = cmd
    ? {
        s: "export",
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
        x: () => mark("X"),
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
      for (const p of photos) sequence = Math.max(sequence, p.source);
      selected = new Set(photos.filter((_, i) => state.selected[i]));
      Object.assign(output, state.output);
      by("scope").value = state.scope;
      by("graph").hidden = state.scope === "None";
      tab = state.tab;
      hdrDisplay = state.hdrDisplay;
      activate(photos[state.active]);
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
  if (tab === "Output") panel();
});
start();
