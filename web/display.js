// Float16 linear sRGB is submitted directly to an extended-range canvas.
// Keep the normal 2D canvas mounted for comparison and automatic SDR fallback.
let device, context, current;
const display = matchMedia("(dynamic-range: high)");
export async function setupDisplay(canvas, changed) {
  if (!navigator.gpu) return;
  try {
    const adapter = await navigator.gpu.requestAdapter();
    if (!adapter) return;
    device = await adapter.requestDevice();
    context = canvas.getContext("webgpu");
    context.configure({
      device,
      format: "rgba16float",
      toneMapping: { mode: "extended" },
      usage: GPUTextureUsage.COPY_DST | GPUTextureUsage.RENDER_ATTACHMENT,
    });
    device.lost.then(() => {
      context = null;
      canvas.hidden = true;
      changed();
    });
    display.addEventListener("change", changed);
    changed();
  } catch {
    context = null;
  }
}
export function available() {
  return !!context && display.matches;
}
export function present(canvas, frame, show) {
  canvas.hidden = !(available() && show && frame?.hdr);
  if (canvas.hidden) {
    current = null;
    return;
  }
  if (current === frame.hdr) return;
  canvas.width = frame.shown.width;
  canvas.height = frame.shown.height;
  device.queue.writeTexture(
    { texture: context.getCurrentTexture() },
    frame.hdr,
    { bytesPerRow: canvas.width * 8 },
    [canvas.width, canvas.height],
  );
  current = frame.hdr;
}
