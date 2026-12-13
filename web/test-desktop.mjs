import { chromium } from "playwright";
import { createServer } from "node:http";
import { fileURLToPath } from "node:url";
import { readFileSync } from "node:fs";
import assert from "node:assert/strict";
import { desktopPlatform } from "./native.js";
import { exportTarget } from "./export-name.js";

const root = "/app/storage-saver-studio";
const types = {
  html: "text/html",
  webmanifest: "application/manifest+json",
  png: "image/png",
  js: "text/javascript",
};
const bytes = (name) =>
  readFileSync(new URL("./dist/" + name, import.meta.url));
const paths = new Map([
  [root, "index.html"],
  ["/app/studio-sw.js", "studio-sw.js"],
  ...["manifest.webmanifest", "studio-192.png", "studio-512.png"].map((n) => [
    root + "/" + n,
    n,
  ]),
]);

export async function testDesktop(browser) {
  assert.equal(
    desktopPlatform({
      userAgentData: { platform: "Windows" },
      platform: "Linux",
    }),
    "windows",
  );
  const job = { file: { name: "source.dng" }, output: { type: "pq" } };
  assert.equal(exportTarget([job]).name, "source-edited.avif");
  assert.equal(exportTarget([job, job]).name, "Studio-exports.zip");
  assert.equal(
    exportTarget([{ ...job, output: { sidecar: true } }]).name,
    "Studio-exports.zip",
  );
  let revision = 1;
  const requests = [];
  const server = createServer((req, res) => {
    const name = paths.get(req.url);
    requests.push(req.url);
    if (req.url === "/") {
      res.writeHead(200, { "Content-Type": "text/html" }).end("<html></html>");
      return;
    }
    if (!name) {
      res.writeHead(404).end();
      return;
    }
    let data = bytes(name);
    if (revision === 2 && name === "studio-sw.js")
      data = data
        .toString()
        .replace(
          /const cacheName = prefix \+ /,
          'const cacheName = prefix + "next-" + ',
        );
    if (revision === 2 && name === "index.html")
      data = data.toString().replace("<body>", '<body data-updated="yes">');
    res
      .writeHead(200, {
        "Content-Type": types[name.split(".").pop()],
        "Cache-Control": "no-store",
      })
      .end(data);
  });
  await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));
  const url = "http://127.0.0.1:" + server.address().port + root;
  const contexts = [];
  async function open(os, installed = false) {
    const context = installed
      ? await chromium.launchPersistentContext("", {
          channel: process.env.CHROME_CHANNEL || "chrome",
          headless: true,
        })
      : await browser.newContext({ acceptDownloads: true });
    contexts.push(context);
    await context.addInitScript(
      ({ os, installed }) => {
        Object.defineProperties(navigator, {
          platform: { value: os },
          userAgentData: { value: undefined },
          userAgent: { value: os },
        });
        if (installed) {
          const real = window.matchMedia.bind(window);
          window.matchMedia = (q) =>
            real(q === "(display-mode: standalone)" ? "all" : q);
          window.showSaveFilePicker = async ({ suggestedName }) => {
            if (window.cancelSave)
              throw new DOMException("Cancelled", "AbortError");
            return {
              name: window.fileName || suggestedName,
              createWritable: async () =>
                new WritableStream({
                  write(chunk) {
                    window.written = (window.written || 0) + chunk.length;
                  },
                  close() {
                    window.saved = suggestedName;
                  },
                }),
            };
          };
          Object.defineProperty(window, "launchQueue", {
            value: {
              setConsumer(fn) {
                window.openFiles = fn;
              },
            },
          });
        }
      },
      { os, installed },
    );
    const page = await context.newPage();
    page.setDefaultTimeout(15000);
    await page.goto(url);
    await page.waitForFunction(
      () => window.onkeydown && navigator.serviceWorker.controller,
    );
    return page;
  }
  try {
    for (const os of ["MacIntel", "Linux x86_64", "Win32"]) {
      const page = await open(os);
      const link = page.locator("#downloadNative");
      const mac = os === "MacIntel";
      assert.equal(
        (await link.innerText()).trim(),
        mac ? "Download for Apple Silicon" : "Download app",
      );
      for (const width of [320, 768, 1024, 1440]) {
        await page.setViewportSize({ width, height: 820 });
        const reference = await page.locator("#compare").boundingBox();
        const button = await link.boundingBox();
        const gap = button.x - reference.x - reference.width;
        assert(
          gap >= 0 &&
            gap <= 8 &&
            button.y === reference.y &&
            button.x + button.width <= width,
        );
      }
      if (mac) {
        await link.click();
        assert.match(await page.innerText("#brewHeading"), /^Download /);
        const commands = await page.textContent("#brewCommands");
        assert.doesNotMatch(await page.innerText("#brewHelp"), /\bquit\b/i);
        // Leave trust prompts to Homebrew in the interactive Terminal session.
        assert.equal(
          commands,
          "brew install guerrerocarlos/tap/storage-saver-studio && storage-saver-studio",
        );
        assert.match(await page.innerText("#brewHelp"), /first launch/i);
        assert.doesNotMatch(await page.innerText("#brewHelp"), /shortcut cask/i);
        assert(await page.isHidden("#brewUpdate"));
        for (const width of [1440, 1024, 768, 360]) {
          await page.setViewportSize({ width, height: 820 });
          const layout = await page.locator("#brewCommands").evaluate((el) => {
            const style = getComputedStyle(el);
            const height =
              el.clientHeight -
              parseFloat(style.paddingBlockStart) -
              parseFloat(style.paddingBlockEnd);
            return {
              lines: Math.round(height / parseFloat(style.lineHeight)),
              scrolls: el.scrollWidth > el.clientWidth,
              fits:
                el.closest("dialog").scrollWidth <=
                el.closest("dialog").clientWidth,
            };
          });
          assert.deepEqual(layout, {
            lines: 1,
            scrolls: width === 360,
            fits: true,
          });
        }
        assert.equal(await page.textContent("#brewHelp code"), "/Applications");
        assert((await page.innerText("#brewHelp")).includes("Gatekeeper"));
        await page.evaluate(() => {
          navigator.clipboard.writeText = async (s) => {
            window.copied = s;
          };
        });
        await page.click("#copyBrew");
        await page.waitForFunction(
          () => document.querySelector("#copyBrew").textContent === "Copied",
        );
        assert.equal(await page.evaluate(() => window.copied), commands);
        await page.keyboard.press("Escape");
        assert(await page.isHidden("#brewHelp"));
      } else {
        await page.evaluate(() => {
          const e = new Event("beforeinstallprompt", { cancelable: true });
          e.prompt = () => {
            window.prompted = true;
          };
          window.dispatchEvent(e);
        });
        await link.click();
        assert(await page.evaluate(() => window.prompted));
        await link.click();
        assert(await page.isVisible("#installHelp"));
        assert.equal(
          await page.isVisible("#linuxPackage"),
          os.startsWith("Linux"),
        );
        await page.evaluate(() =>
          window.dispatchEvent(new Event("appinstalled")),
        );
        assert(await link.isHidden());
      }
      await page.context().close();
    }
    const page = await open("Win32", true);
    const context = page.context();
    assert(await page.isHidden("#downloadNative"));
    assert.equal(
      await page.getAttribute('link[rel="icon"]', "href"),
      root + "/studio-192.png",
    );
    const cdp = await context.newCDPSession(page);
    const manifest = await cdp.send("Page.getAppManifest");
    assert.deepEqual(manifest.errors, []);
    const app = JSON.parse(manifest.data);
    assert.equal(app.start_url, root);
    assert.equal(app.display, "standalone");
    assert(app.file_handlers[0].accept["image/jpeg"].includes(".jpg"));
    const { installabilityErrors } = await cdp.send(
      "Page.getInstallabilityErrors",
    );
    assert.deepEqual(installabilityErrors, []);
    await context.setOffline(true);
    const offline = await page.reload();
    assert(offline.fromServiceWorker());
    await page.waitForFunction(() => !!window.openFiles);
    await page.setInputFiles(
      "#picker",
      fileURLToPath(
        new URL("./samples/1500534623283-312aade485b7.jpg", import.meta.url),
      ),
    );
    await page.evaluate(async () => {
      const canvas = document.createElement("canvas");
      canvas.width = 640;
      canvas.height = 420;
      const blob = await new Promise((resolve) =>
        canvas.toBlob(resolve, "image/jpeg"),
      );
      await window.openFiles({
        files: [
          {
            getFile: async () =>
              new File([blob], "launch.jpg", { type: "image/jpeg" }),
          },
        ],
      });
    });
    await page.waitForFunction(
      () =>
        document.querySelector("#name").textContent === "launch.jpg" &&
        document.querySelector("#dimensions").textContent.includes("640"),
    );
    await page.evaluate(() => (window.cancelSave = true));
    await page.click("#export");
    await page.evaluate(() => {
      window.cancelSave = false;
      window.fileName = "launch.jpg";
    });
    await page.click("#export");
    await page.waitForFunction(() =>
      document
        .querySelector("#toast")
        .textContent.includes("different filename"),
    );
    assert(!(await page.evaluate(() => window.written)));
    await page.evaluate(() => (window.fileName = null));
    await page.click("#export");
    await page.waitForFunction(
      () => window.saved === "launch-edited.jpg" && window.written > 0,
    );
    await context.setOffline(false);
    await page.evaluate(() => caches.open("unrelated"));
    revision = 2;
    await page.evaluate(async () =>
      (await navigator.serviceWorker.ready).update(),
    );
    await page.waitForFunction(
      async () => !!(await navigator.serviceWorker.ready).waiting,
    );
    await page.waitForFunction(
      () => !document.querySelector("#brewUpdate").hidden,
    );
    assert.equal(await page.textContent("#name"), "launch.jpg");
    const keepAlive = await context.newPage();
    // Observe activation from outside the app scope so this page cannot keep the old worker alive.
    await keepAlive.goto(new URL("/", url).href);
    await page.close();
    await keepAlive.waitForFunction(
      async () =>
        (await caches.keys())
          .filter((k) => k.startsWith("storage-saver-studio-"))
          .every((k) => k.includes("next-")),
      null,
      { timeout: 4500 },
    );
    await keepAlive.goto(url);
    await keepAlive.waitForFunction(
      () => document.body.dataset.updated === "yes" && !!window.onkeydown,
    );
    const keys = await keepAlive.evaluate(() => caches.keys());
    assert(keys.includes("unrelated"));
    assert.equal(
      keys.filter((k) => k.startsWith("storage-saver-studio-")).length,
      1,
    );
    assert(
      requests.every(
        (path) => paths.has(path) || path === "/" || path === "/favicon.ico",
      ),
    );
    console.log(
      "Desktop install UI, Chrome installability, offline startup, file launch, safe save and deferred update passed",
    );
  } finally {
    await Promise.all(contexts.map((c) => c.close()));
    server.close();
  }
}
