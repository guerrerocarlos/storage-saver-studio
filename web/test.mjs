import { chromium } from "playwright";
import { fileURLToPath } from "node:url";
import { readFileSync } from "node:fs";
import assert from "node:assert/strict";
import { unzipSync, strFromU8 } from "fflate";
import exif from "piexifjs";

// Tiny uncompressed Bayer test chart. All offsets are local to this fixture.
function dng() {
  const w = 384,
    h = 256,
    buf = Buffer.alloc(4096 + w * h * 2);
  const tags = [
    [256, 4, w],
    [257, 4, h],
    [258, 3, 16],
    [259, 3, 1],
    [262, 3, 32803],
    [271, 2, "Studio"],
    [272, 2, "Test"],
    [273, 4, 4096],
    [274, 3, 1],
    [277, 3, 1],
    [278, 4, h],
    [279, 4, w * h * 2],
    [284, 3, 1],
    [33421, 3, [2, 2]],
    [33422, 1, [0, 1, 1, 2]],
    [50706, 1, [1, 4, 0, 0]],
    [50707, 1, [1, 1, 0, 0]],
    [50708, 2, "Studio Test"],
    [50714, 3, 0],
    [50717, 4, 16383],
    [50721, 10, [3, -1, 0, -1, 2, 0, 0, 0, 1].flatMap((x) => [x, 1])],
    [50728, 5, [1, 2, 1, 1, 2, 3]],
    [50778, 3, 21],
  ];
  buf.write("II");
  buf.writeUInt16LE(42, 2);
  buf.writeUInt32LE(8, 4);
  buf.writeUInt16LE(tags.length, 8);
  let next = 512;
  tags.forEach(([key, t, val], i) => {
    const p = 10 + i * 12;
    const a = t === 2 ? [...Buffer.from(val + "\0")] : [val].flat();
    const bytes = t < 3 ? 1 : t === 3 ? 2 : 4;
    buf.writeUInt16LE(key, p);
    buf.writeUInt16LE(t, p + 2);
    buf.writeUInt32LE(a.length / (t === 10 || t === 5 ? 2 : 1), p + 4);
    const offset = a.length * bytes <= 4 ? p + 8 : next;
    if (offset === next) {
      buf.writeUInt32LE(next, p + 8);
      next += Math.ceil((a.length * bytes) / 4) * 4;
    }
    a.forEach((n, j) => buf.writeUIntLE(n >>> 0, offset + j * bytes, bytes));
  });
  for (let i = 0; i < w * h; i++)
    buf.writeUInt16LE(500 + (i % w) * 30, 4096 + i * 2);
  return {
    name: "chart.dng",
    mimeType: "application/octet-stream",
    buffer: buf,
  };
}

const browser = await chromium.launch({
  channel: process.env.CHROME_CHANNEL || "chrome",
  headless: true,
});
try {
  const page = await browser.newPage({ offline: true, acceptDownloads: true });
  page.setDefaultTimeout(12000);
  const failures = [];
  page.on("pageerror", (e) => failures.push(e.message));
  page.on("request", (r) => {
    if (/^https?:/.test(r.url())) failures.push(r.url());
  });
  page.on("console", (m) => {
    if (m.type() === "error") failures.push(m.text());
  });
  const text = (id) => page.textContent("#" + id);
  const wait = async () =>
    page.waitForFunction(
      () =>
        document.querySelector("#dimensions").textContent &&
        document.querySelector("#estimate").textContent.includes("≈"),
    );
  const download = async () => {
    const [file] = await Promise.all([
      page.waitForEvent("download"),
      page.click("#export"),
    ]);
    return {
      data: readFileSync(await file.path()),
      name: file.suggestedFilename(),
    };
  };
  const dimensions = async (data) =>
    page.evaluate(async (b64) => {
      const b = await createImageBitmap(
        new Blob([Uint8Array.from(atob(b64), (c) => c.charCodeAt(0))]),
      );
      return [b.width, b.height];
    }, data.toString("base64"));
  const pixel = () =>
    page.$eval(
      "#live canvas",
      (c) =>
        c.getContext("2d").getImageData(c.width / 2, c.height / 2, 1, 1)
          .data[0],
    );
  await page.goto(new URL("./dist/index.html", import.meta.url).href);
  await wait();
  assert.equal(await page.locator("#photos button").count(), 7);
  const initial = await pixel();
  await page.fill('[aria-label="Exposure value"]', "-2");
  await page.keyboard.press("Enter");
  await page.waitForFunction((v) => {
    const c = document.querySelector("#live canvas");
    return (
      c.getContext("2d").getImageData(c.width / 2, c.height / 2, 1, 1).data[0] <
      v
    );
  }, initial);
  await page.keyboard.down("Space");
  assert.equal(await pixel(), initial);
  await page.keyboard.up("Space");
  await page.click("#undo");
  assert.equal(await page.inputValue("#range-exposure"), "0");
  await page.setInputFiles(
    "#refPicker",
    fileURLToPath(
      new URL("samples/1519681393784-d120267933ba.jpg", import.meta.url),
    ),
  );
  await page.click("#compare");
  assert(await page.isVisible("#left"));
  await page.waitForFunction(
    () =>
      document.querySelector("#left label").textContent === "Reference" &&
      document.querySelector("#left canvas").width === 1440,
  );
  await page.getByText("Color ranges", { exact: true }).click();
  await page.click('[aria-label="OKLab hue 180°"]');
  await page.fill('[aria-label="Rotation value"]', "35");
  await page.keyboard.press("Enter");
  assert.equal(await page.inputValue("#range-rotation"), "35");
  await page.click("#undo");
  assert.equal(await page.inputValue("#range-rotation"), "0");
  await page.click("#compare");
  for (const scope of [
    "RGB parade",
    "Vectorscope",
    "Luma waveform",
    "Histogram",
  ])
    await page.selectOption("#scope", scope);
  await page.click("[data-tab=Curves]");
  await page.click("#curve", { position: { x: 80, y: 80 } });
  await page.click("#undo");
  console.log(
    "Offline demo, adjustment, comparison, scopes and history passed",
  );
  await page.setInputFiles("#picker", dng());
  await wait();
  assert.equal(await text("dimensions"), "384 × 256");
  assert((await pixel()) > 20);
  await page.click("#crop");
  await page.click("#turn");
  await page.click("#apply");
  const rotated = await download();
  assert.deepEqual(await dimensions(rotated.data), [256, 384]);
  console.log("LibRaw DNG import and rotated JPEG export passed");

  const sample = readFileSync(
    fileURLToPath(
      new URL("samples/1501785888041-af3ef285b470.jpg", import.meta.url),
    ),
  );
  const meta = exif.dump({
    "0th": { 271: "Studio", 274: 6 },
    Exif: { 36867: "2026:12:12 12:12:12", 40962: 12, 40963: 13, 37500: "test" },
  });
  const sampleFile = {
    name: "orientation.jpg",
    mimeType: "image/jpeg",
    buffer: Buffer.from(exif.insert(meta, sample.toString("binary")), "binary"),
  };
  await page.setInputFiles("#picker", sampleFile);
  await wait();
  assert.equal(await text("dimensions"), "1280 × 1920");
  await page.click("#crop");
  await page.selectOption("#ratio", "1");
  await page.click("#apply");
  const jpeg = await download();
  assert.deepEqual(await dimensions(jpeg.data), [1280, 1280]);
  const copied = exif.load(jpeg.data.toString("binary"));
  assert.equal(copied["0th"][274], 1);
  assert.equal(copied.Exif[40962], 1280);
  assert.equal(copied.Exif[37500], undefined);
  assert.equal(copied["0th"][271], "Studio");
  await page.click("[data-tab=Output]");
  await page.selectOption("#opt-Longedge", "1080");
  await page.selectOption("#opt-Format", "webp");
  const webp = await download();
  assert.deepEqual(await dimensions(webp.data), [1080, 1080]);
  assert.equal(webp.data.toString("ascii", 8, 12), "WEBP");
  await page.selectOption("#opt-Format", "png");
  await page.click('[aria-label="Include web settings in ZIP"]');
  await page.keyboard.press("Control+d");
  await page.keyboard.press("Control+a");
  const zip = unzipSync((await download()).data);
  const names = Object.keys(zip);
  assert.deepEqual(
    await dimensions(
      Buffer.from(
        zip[
          names.find((n) => n.startsWith("orientation") && n.endsWith("png"))
        ],
      ),
    ),
    [1080, 1080],
  );
  assert.equal(names.length, 6);
  const recipe = names.find(
    (n) => n.startsWith("orientation") && n.endsWith("json"),
  );
  assert.deepEqual(JSON.parse(strFromU8(zip[recipe])).edit.crop, [
    0,
    (1 - 2 / 3) / 2,
    1,
    2 / 3,
  ]);
  await page.setInputFiles("#picker", {
    name: "settings.json",
    mimeType: "application/json",
    buffer: Buffer.from(zip[recipe]),
  });
  await page.waitForFunction(
    () => document.querySelector("#toast").textContent === "Settings applied",
  );
  await page.keyboard.press("Delete");
  assert(await page.isVisible("#empty"));
  await page.click("#undo");
  assert.equal(await page.locator("#photos button").count(), 3);
  await page.setViewportSize({ width: 390, height: 844 });
  assert(await page.isVisible("#export"));
  await page.setViewportSize({ width: 1366, height: 768 });
  await page.click("[data-tab=Edit]");
  await page.click("#prev");
  await page.click("#next");
  await page.waitForFunction(
    () =>
      document.querySelector("#name").textContent ===
        "orientation.jpg · Copy" &&
      document.querySelector("#dimensions").textContent === "1280 × 1920",
  );
  assert.deepEqual(failures, []);
  console.log(
    "Oriented JPEG, EXIF sanitation, crop, resizing, WebP, ZIP, virtual copies, settings, removal and offline checks passed",
  );
} finally {
  await browser.close();
}
