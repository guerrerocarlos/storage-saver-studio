import { createHash } from "node:crypto";
import { gzipSync } from "node:zlib";
import { build } from "esbuild";
import { readFileSync, writeFileSync, mkdirSync } from "node:fs";
import * as icons from "lucide";
const read = (p) => readFileSync(p, "utf8");
const bundle = async (entry, format, define = {}) =>
  (
    await build({
      entryPoints: [entry],
      bundle: true,
      write: false,
      format,
      platform: "browser",
      // Qt WebEngine 6.4 embeds Chromium 102, before Uint8Array.fromBase64.
      target: "chrome102",
      minify: true,
      loader: { ".wasm": "binary", ".gz": "binary" },
      define: { "import.meta.url": '"file:///worker.js"', ...define },
    })
  ).outputFiles[0].text;
// Compress the worker and its embedded codecs together for the single-file build.
const worker = await bundle("worker.js", "iife");
writeFileSync("../.deps/wasm/worker.js.gz", gzipSync(worker, { level: 9 }));
const samples = [
  ["Lago di Braies", "1501785888041-af3ef285b470"],
  ["Boathouse", "1470770841072-f978cf4d019e"],
  ["Highlands", "1470071459604-3b5ec3a7fe05"],
  ["Valley", "1464822759023-fed622ff2c3b"],
  ["At the pier", "1470770903676-69b98201ea1c"],
  ["Dusk", "1500534623283-312aade485b7"],
  ["Milky Way", "1519681393784-d120267933ba"],
].map(([name, id]) => [
  name + ".jpg",
  readFileSync("samples/" + id + ".jpg").toString("base64"),
]);
const symbols = {};
for (const name of "Database Aperture Plus Download Images RotateCcw RotateCw Undo2 Redo2 Crop Columns2 Eye ChevronDown ChevronRight ChevronLeft Minus Maximize2 X SlidersHorizontal ChartSpline Settings2 CircleHelp Sun Palette Focus CircleDashed ArrowRight FileImage".split(
  " ",
)) {
  if (!icons[name]) throw Error("Unknown icon " + name);
  symbols[name] =
    '<svg aria-hidden="true" viewBox="0 0 24 24">' +
    icons[name]
      .map(
        ([type, attr]) =>
          "<" +
          type +
          " " +
          Object.entries(attr)
            .map(([k, v]) => k + '="' + v + '"')
            .join(" ") +
          "/>",
      )
      .join("") +
    "</svg>";
}
const script = await bundle("studio.js", "esm", {
  SAMPLES: JSON.stringify(samples),
  ICONS: JSON.stringify(symbols),
});
const licenses =
  [
    "webavif/LICENSE",
    "webaom/LICENSE",
    "webaom/PATENTS",
    "libultrahdr/LICENSE",
    "libultrahdr/adobe-hdr-gain-map-license/NOTICE",
    "webjpeg/LICENSE.md",
    "webjpeg/README.ijg",
  ]
    .map((path) => path + "\n" + read("../.deps/" + path))
    .join("\n") +
  "\n" +
  ["LibRaw-COPYRIGHT", "LibRaw-LICENSE.CDDL"]
    .map((n) => read("notices/" + n))
    .join("\n") +
  "\n" +
  [
    "lucide/LICENSE",
    "fflate/LICENSE",
    "libraw-wasm-nothread/LICENSE",
    "piexifjs/LICENSE.txt",
  ]
    .map((path) => path + "\n" + read("node_modules/" + path))
    .join("\n");
const page = read("index.html")
  .replace("/*STYLE*/", () => read("style.css"))
  .replace("/*SCRIPT*/", () => script.replaceAll(/<\/script/gi, "<\\/script"))
  .replace("<!--LICENSES-->", () =>
    licenses.replaceAll("&", "&amp;").replaceAll("<", "&lt;"),
  );
mkdirSync("dist", { recursive: true });
// Pin the inline bundle. Emscripten's Embind glue generates JS adapters in
// the worker, which still requires unsafe-eval. No remote requests are used.
const inline = page.split('<script type="module">')[1].split("</script>")[0];
const hash = createHash("sha256").update(inline).digest("base64");
writeFileSync("dist/index.html", page.replace("SCRIPT_HASH", hash));

// The worker lives one directory above the editor so its scope can also
// cover the existing extensionless URL without a trailing slash.
const assets = ["manifest.webmanifest", "studio-192.png", "studio-512.png"];
const revision = createHash("sha256")
  .update(page)
  .update(read("service-worker.js"));
for (const name of assets) {
  const bytes = readFileSync(name.endsWith(".png") ? "icons/" + name : name);
  revision.update(bytes);
  writeFileSync("dist/" + name, bytes);
}
writeFileSync(
  "dist/studio-sw.js",
  read("service-worker.js")
    .replace("REVISION", JSON.stringify(revision.digest("hex")))
    .replace("ASSET_NAMES", JSON.stringify(assets)),
);
