// Built with a content revision, independent of the desktop release version.
const prefix = "storage-saver-studio-";
const cacheName = prefix + REVISION;
const root = "/app/storage-saver-studio";
const files = [root, ...ASSET_NAMES.map((name) => root + "/" + name)];

self.addEventListener("install", (event) => {
  // Keep the previous worker until all Studio windows close. Never reload an edit.
  event.waitUntil(
    caches
      .open(cacheName)
      .then((cache) =>
        cache.addAll(
          files.map((path) => new Request(path, { cache: "reload" })),
        ),
      ),
  );
});
self.addEventListener("activate", (event) => {
  event.waitUntil(
    (async () => {
      for (const key of await caches.keys()) {
        if (key.startsWith(prefix) && key !== cacheName)
          await caches.delete(key);
      }
      await self.clients.claim();
    })(),
  );
});
self.addEventListener("fetch", (event) => {
  const request = event.request;
  const url = new URL(request.url);
  if (request.method !== "GET" || url.origin !== self.location.origin) return;
  const path = [root + "/", root + "/index.html"].includes(url.pathname)
    ? root
    : url.pathname;
  if (!files.includes(path)) return;
  event.respondWith(
    (async () => {
      const cache = await caches.open(cacheName);
      return (await cache.match(path)) || fetch(request);
    })(),
  );
});
