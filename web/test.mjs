import { chromium } from "playwright";
import { fileURLToPath } from "node:url";
import { readFileSync, statSync, writeFileSync } from "node:fs";
import assert from "node:assert/strict";
import { unzipSync, strFromU8 } from "fflate";
import exif from "piexifjs";
import { testDesktop } from "./test-desktop.mjs";
import { desktopPlatform } from "./native.js";
import { toneCurve } from "./tone.js";

// Same normalized anchors and reference values as the Swift tests.
const anchors = [
  [0, 0],
  [0.5, 0.75],
  [1, 1],
];
const smooth = toneCurve(anchors);
assert.equal(smooth(0.25), 0.453125);
assert.equal(smooth(0.75), 0.921875);
assert.equal(toneCurve(anchors, false)(0.25), 0.375);
const turns = [
  [0, 0.1],
  [0.0001, 0.85],
  [0.25, 0.2],
  [0.5, 0.2],
  [0.99, 0.9],
  [1, 0.8],
];
const spline = toneCurve(turns);
for (const [i, [x, y]] of turns.entries()) {
  assert.equal(spline(x), y);
  if (!i) continue;
  const [a, b] = turns[i - 1];
  for (let j = 0; j < 100; j++) {
    const value = spline(a + ((x - a) * j) / 100);
    assert(value >= Math.min(b, y) - 1e-12 && value <= Math.max(b, y) + 1e-12);
  }
}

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

for (const env of [
  { platform: "Linux armv8l", userAgent: "Android" },
  { platform: "Linux x86_64", userAgent: "CrOS" },
  { platform: "MacIntel", maxTouchPoints: 5 },
  { platform: "Linux aarch64", userAgent: "QtWebEngine/6.8" },
])
  assert.equal(desktopPlatform(env), null);

const studioPage = new URL("./dist/index.html", import.meta.url);
const pageSize = statSync(studioPage).size;
assert(pageSize <= 10_000_000, `W7S file limit exceeded: ${pageSize} bytes`);

const browser = await chromium.launch({
  channel: process.env.CHROME_CHANNEL || "chrome",
  headless: true,
  args: process.env.SSS_CPU_ONLY ? ["--disable-features=WebGPUService"] : [],
});
try {
  await testDesktop(browser);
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
  // Hold a preview at the worker boundary so even fast machines exercise
  // the delayed indicator and its failure path deterministically.
  await page.addInitScript(() => {
    const post = Worker.prototype.postMessage;
    Worker.prototype.postMessage = function (job, ...args) {
      if (window.blockPreview && job?.plotSize) {
        window.releasePreview = (fail = false) => {
          window.blockPreview = false;
          window.releasePreview = null;
          if (fail)
            this.dispatchEvent(
              new MessageEvent("message", {
                data: { error: "Delayed test failure" },
              }),
            );
          else post.call(this, job, ...args);
        };
        return;
      }
      return post.call(this, job, ...args);
    };
  });
  await page.goto(studioPage.href);
  await wait();
  assert.equal(await page.inputValue("#scope"), "Histogram");
  assert(await page.isVisible("#graph"));
  assert.equal(await page.locator("#photos button").count(), 7);
  const idle = () =>
    page.waitForFunction(
      () =>
        document.querySelector("#status").getAttribute("aria-label") ===
          "Idle" && !!document.querySelector("#dimensions").textContent,
    );
  const panelButton = (name) => page.locator('[data-tab="' + name + '"]');
  const resize = async (selector, dx, dy) => {
    const { x, y, width, height } = await page.locator(selector).boundingBox();
    await page.mouse.move(x + width / 2, y + height / 2);
    await page.mouse.down();
    await page.mouse.move(x + width / 2 + dx, y + height / 2 + dy, {
      steps: 4,
    });
    await page.mouse.up();
  };
  const dim = async (sel, key) => (await page.locator(sel).boundingBox())[key];
  await idle();
  const tiles = page.locator("#photos button");
  const selection = page.locator("#photos button.selected");
  await tiles.nth(0).click();
  await page.keyboard.press("Shift+ArrowLeft");
  assert.equal(await selection.count(), 1);
  await page.keyboard.press("Shift+ArrowRight");
  await page.keyboard.press("Shift+ArrowRight");
  assert.equal(await selection.count(), 3);
  await page.keyboard.press("Shift+ArrowLeft");
  assert.equal(await selection.count(), 2);
  await tiles.nth(4).click({ modifiers: ["Meta"] });
  assert.equal(await selection.count(), 3);
  await page.keyboard.press("Shift+ArrowRight");
  assert.equal(await selection.count(), 4);
  await tiles.nth(0).click();
  await idle();
  assert.equal(await dim("aside", "width"), 340);
  await panelButton("Edit").click();
  assert(await page.isHidden("aside"));
  await panelButton("Edit").click();
  await resize("#railResize", -40, 0);
  assert.equal(await dim("aside", "width"), 380);
  const stripBefore = await dim("#strip", "height");
  await resize("#stripResize", 0, 32);
  assert.equal(await dim("#strip", "height"), stripBefore - 32);
  const scopeBefore = await dim("#graph", "height");
  await resize("#scopeResize", 0, 24);
  assert(Math.abs((await dim("#graph", "height")) - scopeBefore - 24) < 2);
  await page.reload();
  await wait();
  assert.equal(await dim("aside", "width"), 380);
  assert.equal(await dim("#strip", "height"), stripBefore - 32);
  for (const selector of ["#railResize", "#stripResize", "#scopeResize"])
    await page.dblclick(selector);
  await page.click("#file");
  assert.equal(await text("srgb"), "Original");
  await page.click("#encoded");
  assert.equal(await text("srgb"), "File · SDR");
  await page.click("#adjusted");
  assert.equal(await text("srgb"), "Adjustments · SDR");
  await page.keyboard.press("Control+x");
  assert(await page.isHidden("header"));
  await page.keyboard.press("Escape");
  assert(await page.isVisible("header"));
  await page.click("#saveMenu");
  assert(await page.isVisible("#saveAll"));
  await page.keyboard.press("Escape");
  await page.selectOption("#quality", "70");
  await page.selectOption("#chroma", "4:4:4");
  await page.check("#progressive");
  await page.fill("#outWidth", "600");
  await page.keyboard.press("Enter");
  await idle();
  const progressive = await download();
  assert.deepEqual(await dimensions(progressive.data), [600, 400]);
  const sof = progressive.data.indexOf(Buffer.from([255, 194]));
  assert(
    sof > 0 && progressive.data[sof + 11] === 0x11,
    "Progressive 4:4:4 JPEG",
  );
  for (const [label, width, height] of [
    ["0.7K", 720, 480],
    ["1K", 960, 640],
  ]) {
    await page.selectOption("#resolutionChoice", { label });
    await idle();
    assert.equal(await page.inputValue("#outWidth"), String(width));
    assert.equal(await page.inputValue("#outHeight"), String(height));
    assert.deepEqual(await dimensions((await download()).data), [width, height]);
  }
  await page.selectOption("#resolutionChoice", "3840");
  await page.click('[data-family="avif"]');
  assert.equal(await page.inputValue("#quality"), "40");
  await panelButton("HDR").click();
  await page.check('[aria-label="Enable HDR"]');
  assert.equal(await page.inputValue("#variant"), "pq");
  await page.click('[data-family="jpeg"]');
  assert.equal(await page.inputValue("#quality"), "70");
  assert(await page.isChecked("#progressive"));
  assert(!(await page.isChecked('[aria-label="Enable HDR"]')));
  await page.check('[aria-label="Enable HDR"]');
  await page.fill('[aria-label="Highlight boost value"]', "1.2");
  await page.keyboard.press("Enter");
  assert.equal(await text("format"), "Ultra HDR JPEG");
  await page.click("#encoded");
  await idle();
  assert((await text("estimate")).includes("≈"));
  await page.click("#adjusted");
  await page.uncheck('[aria-label="Enable HDR"]');
  await page.uncheck("#progressive");
  await page.selectOption("#chroma", "4:2:0");
  await page.selectOption("#quality", "40");
  await panelButton("Curves").click();
  await idle();
  assert.equal(await page.locator("#range-influence").count(), 0);
  const chart = await page.locator("#curve").boundingBox();
  const x = chart.x + chart.width * 0.5,
    y = chart.y + chart.height * 0.27;
  await page.mouse.move(x, y);
  await page.mouse.down();
  assert((await text("curveReadout")).startsWith("Point 2"));
  await page.mouse.move(x + 20, y + 10);
  await page.mouse.up();
  assert.equal(
    await panelButton("Curves").getAttribute("data-modified"),
    "true",
  );
  await page.mouse.dblclick(x + 20, y + 10);
  assert.equal(
    await panelButton("Curves").getAttribute("data-modified"),
    "false",
  );
  await page
    .getByRole("button", { name: "Shadow detail", exact: true })
    .click();
  const shadowX = chart.x + 38 + (chart.width - 48) * 0.15;
  await page.mouse.click(shadowX, y);
  assert((await text("curveReadout")).startsWith("Point 2 · In 0.000"));
  await page.mouse.dblclick(shadowX, y);
  assert.equal(
    await panelButton("Curves").getAttribute("data-modified"),
    "false",
  );
  await page.getByRole("button", { name: "Linear", exact: true }).click();
  await page.getByRole("button", { name: "RGB", exact: true }).click();
  await page.getByRole("button", { name: "Red", exact: true }).click();
  await idle();
  const beforeRGB = await pixel();
  const pos = await page.locator("#curve").boundingBox();
  await page.mouse.move(pos.x + 38, pos.y + 8 + (pos.height - 44) / 2);
  await page.mouse.down();
  await page.mouse.move(pos.x + 38, pos.y + pos.height * 0.77);
  await page.mouse.up();
  await idle();
  assert((await pixel()) < beforeRGB);
  await page.uncheck('[aria-label="Enable Curves"]');
  await idle();
  assert.equal(await pixel(), beforeRGB);
  await page.check('[aria-label="Enable Curves"]');
  await idle();
  assert((await pixel()) < beforeRGB);
  await page.getByRole("button", { name: "Reset All", exact: true }).click();
  await page.getByRole("button", { name: "Luminance", exact: true }).click();
  await panelButton("Edit").click();
  for (const width of [320, 390, 768, 1024, 1280, 1440]) {
    await page.setViewportSize({ width, height: 844 });
    assert(
      await page.evaluate(
        () =>
          document.body.scrollWidth <= innerWidth &&
          document.querySelector("#export").getBoundingClientRect().right <=
            innerWidth,
      ),
    );
  }
  await page.setViewportSize({ width: 1280, height: 800 });
  await idle();
  console.log(
    "Toolbar settings, progressive JPEG, HDR, resizing, footer, click-drag curves, RGB bypass and responsive layout passed",
  );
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
  const wheel = (init) =>
    page.locator("#range-exposure").evaluate(
      (el, opts) =>
        el.dispatchEvent(
          new WheelEvent("wheel", {
            bubbles: true,
            cancelable: true,
            ...opts,
          }),
        ),
      init,
    );
  assert(await wheel({ deltaY: 55 }));
  assert.equal(await page.inputValue("#range-exposure"), "0");
  assert.equal(await wheel({ deltaX: 55 }), false);
  const left = Number(await page.inputValue("#range-exposure"));
  assert(left < 0);
  assert.equal(await wheel({ deltaX: -110 }), false);
  assert.equal(Number(await page.inputValue("#range-exposure")), -left);
  assert.equal(await wheel({ deltaY: 110, shiftKey: true }), false);
  assert.equal(Number(await page.inputValue("#range-exposure")), left);
  await page.waitForTimeout(200);
  await idle();
  await page.click("#undo");
  assert.equal(await page.inputValue("#range-exposure"), "0");
  await idle();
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
  await page.getByText("Individual color ranges", { exact: true }).click();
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
  await page.click("[data-tab=Edit]");
  const setRawExposure = async (value) => {
    await page.fill('[aria-label="RAW EV value"]', value);
    await page.keyboard.press("Enter");
  };
  await idle();
  for (const fail of [false, true]) {
    await page.evaluate(() => {
      window.blockPreview = true;
    });
    await setRawExposure(fail ? "-0.9" : "-0.5");
    await page.waitForFunction(() => !!window.releasePreview);
    await page.waitForTimeout(1400);
    assert(await page.isHidden("#spinner"));
    await page.waitForSelector("#spinner", { state: "visible" });
    assert(await page.isVisible("#status.busy"));
    const dot = await page.locator("#status").boundingBox(),
      spin = await page.locator("#spinner").boundingBox();
    assert(dot.x > spin.x && dot.x - spin.x - spin.width < 10);
    assert(Math.abs(dot.y + dot.height / 2 - spin.y - spin.height / 2) < 2);
    if (!fail) await setRawExposure("-0.75");
    await page.evaluate((error) => window.releasePreview(error), fail);
    await idle();
    assert(await page.isHidden("#spinner"));
    assert(await page.isVisible("#status"));
    if (fail) {
      assert.match(await text("toast"), /Delayed test failure/);
      await page.click("#toast");
    }
  }
  console.log(
    "Horizontal wheel editing, grouped undo and delayed RAW progress passed",
  );
  await page.selectOption("#opt-Whitebalance", "1");
  await page.fill('[aria-label="RAW EV value"]', "-1");
  await page.keyboard.press("Enter");
  await page.click("#session");
  await page.check("#remember");
  await page.waitForFunction(() =>
    document.querySelector("#storageStatus").textContent.startsWith("Saved"),
  );
  await page.reload();
  await wait();
  assert.equal(await text("name"), "chart.dng");
  assert.equal(await page.inputValue("#range-rawEV"), "-1");
  await page.click("#session");
  await page.uncheck("#remember");
  await page.waitForFunction(
    () =>
      document.querySelector("#storageStatus").textContent ===
      "No session stored",
  );
  await page.click("#closeStorage");
  await page.click('[aria-label="RAW development"]');
  await page.locator("#range-exposure").evaluate((el) => {
    el.value = "-1";
    el.dispatchEvent(new Event("input"));
  });
  await page.waitForFunction(() =>
    ["WebGPU", "WebAssembly"].includes(
      document.querySelector("#stage").dataset.backend,
    ),
  );
  const backend = await page.getAttribute("#stage", "data-backend");
  if (process.env.SSS_CPU_ONLY) assert.equal(backend, "WebAssembly");
  const draft = await pixel();
  await page.locator("#range-exposure").dispatchEvent("change");
  await page.waitForFunction(
    () => document.querySelector("#stage").dataset.backend === "WebAssembly",
  );
  assert(Math.abs((await pixel()) - draft) <= 2);
  console.log("Draft renderer:", backend, "· persisted RAW edits restored");
  await page.click("#undo");
  await page.click("#crop");
  await page.click("#turn");
  await page.click("#apply");
  const rotated = await download();
  assert.deepEqual(await dimensions(rotated.data), [256, 384]);
  const rawTags = exif.load(rotated.data.toString("binary"));
  assert.equal(rawTags["0th"][271], "Studio");
  assert.equal(rawTags["0th"][274], 1);
  assert.equal(rawTags.Exif[40962], 256);
  assert.equal(rawTags.Exif[40963], 384);
  console.log("LibRaw DNG import and rotated JPEG export passed");

  await page.click("[data-tab=Output]");
  let ultra;
  assert.deepEqual(
    await page
      .locator("#opt-Format option")
      .evaluateAll((nodes) => nodes.map((n) => n.value)),
    ["jpeg", "ultra", "avif", "pq"],
  );
  for (const format of ["avif", "pq", "ultra"]) {
    await page.selectOption("#opt-Format", format);
    const { data, name } = await download();
    assert(data.includes(Buffer.from("Studio\0")), format + " RAW make");
    if (format === "ultra") {
      assert(data.includes(Buffer.from("MPF\0")));
      assert(data.includes(Buffer.from("hdrgm:")));
      ultra = data;
    } else {
      assert.equal(data.toString("ascii", 4, 12), "ftypavif");
      assert(name.endsWith(".avif") && data.includes(Buffer.from("av01")));
      assert.deepEqual(await dimensions(data), [256, 384]);
      const offset = data.indexOf("nclx");
      assert(offset > 0);
      assert.equal(data.readUInt16BE(offset + 6), format === "pq" ? 16 : 13);
    }
    if (process.env.SSS_CHECK_DIR)
      writeFileSync(
        process.env.SSS_CHECK_DIR + "/" + format + "-" + name,
        data,
      );
  }
  await page.selectOption("#opt-Format", "jpeg");
  console.log(
    "10-bit AVIF, PQ transfer and Ultra HDR gain-map containers passed",
  );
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
  await idle();
  await page.click("#crop", { modifiers: ["Meta"] });
  await idle();
  assert.equal(await text("dimensions"), "1280 × 1920");
  await page.keyboard.press("Control+z");
  await idle();
  const jpeg = await download();
  assert.deepEqual(await dimensions(jpeg.data), [1280, 1280]);
  const copied = exif.load(jpeg.data.toString("binary"));
  assert.equal(copied["0th"][274], 1);
  assert.equal(copied.Exif[40962], 1280);
  assert.equal(copied.Exif[37500], undefined);
  assert.equal(copied["0th"][271], "Studio");
  await page.click("[data-tab=Output]");
  await page.selectOption("#opt-Longedge", "1080");
  await page.selectOption("#opt-Format", "avif");
  const avif = await download();
  assert.deepEqual(await dimensions(avif.data), [1080, 1080]);
  assert(
    avif.data.includes(Buffer.from("Exif")) &&
      avif.data.includes(Buffer.from("Studio")),
  );
  await page.selectOption("#opt-Format", "jpeg");
  await page.click('[aria-label="Include web settings in ZIP"]');
  await page.keyboard.press("Control+d");
  await page.keyboard.press("Control+a");
  const marks = page.locator("#photos button.selected > span");
  for (const [key, expected] of [
    ["p", "♥"],
    ["p", "♥"],
    ["z", "♥"],
    ["x", "X"],
    ["x", "X"],
    ["u", ""],
    ["u", ""],
    ["Control+z", "X"],
    ["Control+z", "♥"],
    ["Control+z", ""],
    ["z", "♥"],
    ["u", ""],
  ]) {
    await page.keyboard.press(key);
    assert.deepEqual(
      await marks.allTextContents(),
      Array(3).fill(expected),
      key,
    );
  }
  const zip = unzipSync((await download()).data);
  const names = Object.keys(zip);
  assert.deepEqual(
    await dimensions(
      Buffer.from(
        zip[
          names.find((n) => n.startsWith("orientation") && n.endsWith("jpg"))
        ],
      ),
    ),
    [1080, 1080],
  );
  assert.equal(names.length, 6);
  const recipe = names.find(
    (n) => n.startsWith("orientation") && n.endsWith("json"),
  );
  const saved = JSON.parse(strFromU8(zip[recipe]));
  assert.equal(saved.edit.smoothCurve, true);
  assert(!("influence" in saved.edit));
  assert.deepEqual(saved.edit.crop, [0, (1 - 2 / 3) / 2, 1, 2 / 3]);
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
  await page.setInputFiles("#picker", {
    name: "gain.jpg",
    mimeType: "image/jpeg",
    buffer: ultra,
  });
  await wait();
  await page.click("[data-tab=Output]");
  await page.selectOption("#opt-Format", "ultra");
  const roundtrip = await download();
  assert(roundtrip.data.includes(Buffer.from("MPF\0")));
  if (process.env.SSS_CHECK_DIR)
    writeFileSync(process.env.SSS_CHECK_DIR + "/roundtrip.jpg", roundtrip.data);
  await page.reload();
  await wait();
  assert.equal(await page.locator("#photos button").count(), 7);
  // A legacy three-point recipe maps 64 to 96 linearly. Move its middle
  // point up and back to switch to the new spline at identical coordinates.
  const gray = await page.evaluate(() => {
    const canvas = document.createElement("canvas");
    canvas.width = canvas.height = 64;
    const ctx = canvas.getContext("2d");
    ctx.fillStyle = "#404040";
    ctx.fillRect(0, 0, 64, 64);
    return canvas.toDataURL().split(",")[1];
  });
  await page.setInputFiles("#picker", {
    name: "gray.png",
    mimeType: "image/png",
    buffer: Buffer.from(gray, "base64"),
  });
  await idle();
  assert.equal(await pixel(), 64);
  const legacy = structuredClone(saved);
  legacy.output.quality = 100;
  delete legacy.edit.smoothCurve;
  Object.assign(legacy.edit, {
    influence: 1,
    points: [
      [0, 0],
      [128, 192],
      [255, 255],
    ],
    crop: [0, 0, 1, 1],
    enabled: false,
    curves: true,
  });
  await page.setInputFiles("#picker", {
    name: "legacy.json",
    mimeType: "application/json",
    buffer: Buffer.from(JSON.stringify(legacy)),
  });
  await page.waitForFunction(
    () => document.querySelector("#toast").textContent === "Settings applied",
  );
  await idle();
  assert.equal(await pixel(), 96);
  await panelButton("Curves").click();
  const graph = await page.locator("#curve").boundingBox();
  await page.mouse.click(
    graph.x + 38 + ((graph.width - 48) * 128) / 255,
    graph.y + 8 + (graph.height - 44) * (1 - 192 / 255),
  );
  await idle();
  assert.equal(await pixel(), 96);
  await page.keyboard.press("ArrowUp");
  await page.keyboard.press("ArrowDown");
  await idle();
  assert.equal(await pixel(), 116);
  const exported = await download();
  assert.equal(
    await page.evaluate(async (b64) => {
      const img = await createImageBitmap(
        new Blob([Uint8Array.from(atob(b64), (c) => c.charCodeAt(0))]),
      );
      const ctx = new OffscreenCanvas(64, 64).getContext("2d");
      ctx.drawImage(img, 0, 0);
      return ctx.getImageData(32, 32, 1, 1).data[0];
    }, exported.data.toString("base64")),
    116,
  );
  console.log(
    "Legacy straight segments, smooth edits and matching JPEG pixels verified",
  );
  await page.setInputFiles("#picker", {
    name: "reopened.avif",
    mimeType: "image/avif",
    buffer: avif.data,
  });
  await page.waitForFunction(
    () => document.querySelector("#dimensions").textContent === "1080 × 1080",
  );
  await idle();
  assert.equal(await text("name"), "reopened.avif");
  const dated = (name, day, fraction) => ({
    ...sampleFile,
    name,
    buffer: Buffer.from(
      exif.insert(
        exif.dump({
          Exif: { 36867: "2001:01:" + day + " 10:30:00", 37521: fraction },
        }),
        sample.toString("binary"),
      ),
      "binary",
    ),
  });
  await page.setInputFiles("#picker", [
    dated("b-latest.jpg", "02", "012"),
    dated("a-middle.jpg", "01", "999"),
    dated("z-earliest.jpg", "01", "100"),
  ]);
  await page.waitForFunction(
    () =>
      [...document.querySelectorAll("#photos button small")]
        .slice(0, 3)
        .map((el) => el.textContent)
        .join() === "z-earliest.jpg,a-middle.jpg,b-latest.jpg",
  );
  await idle();
  assert.equal(await text("name"), "b-latest.jpg");
  await page.keyboard.press("Shift+ArrowLeft");
  assert.equal(await text("name"), "a-middle.jpg");
  assert.equal(await selection.count(), 2);
  console.log(
    "Chronological EXIF order, subseconds, active identity and range navigation passed",
  );
  // Intercept a localhost navigation to exercise OPFS without a server.
  const hosted = await browser.newPage();
  hosted.setDefaultTimeout(12000);
  hosted.on("pageerror", (e) => failures.push(e.message));
  await hosted.route("**/*", (route) =>
    route.fulfill({
      path: fileURLToPath(new URL("dist/index.html", import.meta.url)),
      contentType: "text/html",
    }),
  );
  if (backend === "WebGPU")
    await hosted.addInitScript(() => {
      // Simulate the display capability only. Submit real WebGPU textures.
      const match = window.matchMedia.bind(window);
      window.matchMedia = (q) =>
        q === "(dynamic-range: high)" ? match("all") : match(q);
      const write = GPUQueue.prototype.writeTexture;
      GPUQueue.prototype.writeTexture = function (dest, data, ...args) {
        if (dest.texture.format === "rgba16float")
          window.extended = new Uint16Array(data.buffer).some(
            (v) => v > 0x3c00 && v < 0x7c00,
          );
        return write.call(this, dest, data, ...args);
      };
    });
  await hosted.goto("http://localhost/studio.html");
  await hosted.waitForFunction(
    () => document.querySelector("#dimensions").textContent,
  );
  assert.equal(await hosted.inputValue("#scope"), "Histogram");
  await hosted.selectOption("#scope", "Vectorscope");
  await hosted.setInputFiles("#picker", dng());
  await hosted.click("#session");
  await hosted.check("#remember");
  await hosted.waitForFunction(() =>
    document.querySelector("#storageStatus").textContent.startsWith("Saved"),
  );
  const countFiles = () =>
    hosted.evaluate(async () => {
      const root = await navigator.storage.getDirectory();
      const dir = await root.getDirectoryHandle("storage-saver-studio");
      let count = 0;
      for await (const key of dir.keys()) count++;
      return count;
    });
  assert.equal(await countFiles(), 1);
  await hosted.reload();
  await hosted.waitForFunction(
    () => document.querySelector("#name").textContent === "chart.dng",
  );
  assert.equal(await hosted.inputValue("#scope"), "Vectorscope");
  await hosted.click("#session");
  await hosted.uncheck("#remember");
  await hosted.waitForFunction(
    () =>
      document.querySelector("#storageStatus").textContent ===
      "No session stored",
  );
  assert.equal(await countFiles(), 0);
  await hosted.click("#closeStorage");
  await hosted.click("[data-tab=Output]");
  await hosted.selectOption("#opt-Format", "ultra");
  const [restored] = await Promise.all([
    hosted.waitForEvent("download"),
    hosted.click("#export"),
  ]);
  assert(readFileSync(await restored.path()).includes(Buffer.from("MPF\0")));
  if (backend === "WebGPU") {
    await hosted.waitForFunction(
      () => window.extended && !document.querySelector("#hdr").hidden,
    );
    await hosted.click("#stage", { position: { x: 2, y: 2 } });
    await hosted.keyboard.down("h");
    assert(await hosted.isHidden("#hdr"));
    await hosted.keyboard.up("h");
    assert(await hosted.isVisible("#hdr"));
    console.log("Float16 HDR texture submission and SDR comparison passed");
  }
  console.log("OPFS restore, purge and continued export passed");
  assert.deepEqual(failures, []);
  console.log(
    "Oriented JPEG, EXIF sanitation, crop, resizing, AVIF, ZIP, virtual copies, settings, removal and offline checks passed",
  );
} finally {
  await browser.close();
}
