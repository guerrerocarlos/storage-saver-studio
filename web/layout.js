// Layout preferences contain only dimensions and are independent of photo storage.
export function setupResizing() {
  const root = document.documentElement;
  for (const [id, key, min, max, initial] of [
    ["railResize", "rail", 340, 4096, 340],
    ["stripResize", "thumb", 50, 256, 128],
    ["scopeResize", "plot", 84, 2048, null],
  ]) {
    const grip = document.getElementById(id),
      horizontal = key === "rail";
    const storageKey = "sss-web-layout-" + key;
    const size = () =>
      horizontal
        ? document.querySelector("aside").offsetWidth
        : key === "plot"
          ? document.getElementById("graph").offsetHeight
          : document.getElementById("strip").offsetHeight - 44;
    function set(n, save = true) {
      const value = Math.max(min, Math.min(max, Math.round(n)));
      root.style.setProperty("--" + key, value + "px");
      grip.setAttribute("aria-valuenow", value);
      if (save)
        try {
          localStorage.setItem(storageKey, String(value));
        } catch {}
    }
    try {
      const value = Number(localStorage.getItem(storageKey));
      if (value >= min && value <= max) set(value, false);
    } catch {}
    grip.onpointerdown = (e) => {
      if (e.button !== 0) return;
      const start = size(),
        at = (ev) =>
          horizontal ? -ev.clientX : key === "plot" ? ev.clientY : -ev.clientY;
      grip.setPointerCapture(e.pointerId);
      grip.onpointermove = (ev) => set(start + at(ev) - at(e), false);
      grip.onlostpointercapture = () => {
        grip.onpointermove = null;
        set(size());
      };
    };
    grip.onkeydown = (e) => {
      const sign = horizontal
        ? { ArrowLeft: 1, ArrowRight: -1 }
        : { ArrowUp: -1, ArrowDown: 1 };
      if (!sign[e.key]) return;
      e.preventDefault();
      e.stopPropagation();
      set(size() + sign[e.key] * (key === "thumb" ? -8 : 8));
    };
    grip.ondblclick = () => {
      if (initial) set(initial);
      else {
        root.style.removeProperty("--" + key);
        try {
          localStorage.removeItem(storageKey);
        } catch {}
      }
    };
  }
}
