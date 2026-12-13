const root = "/app/storage-saver-studio";
const hosted = () =>
  window.isSecureContext &&
  /^https?:$/.test(location.protocol) &&
  [root, root + "/", root + "/index.html"].includes(location.pathname);
export const standalone = () =>
  matchMedia("(display-mode: standalone)").matches;

// Reduced user agents can report MacIntel on Apple silicon or Linux on Android.
export function desktopPlatform({
  userAgentData,
  platform,
  userAgent,
  maxTouchPoints,
}) {
  const os = userAgentData?.platform || platform || "";
  if (
    userAgentData?.mobile ||
    /Android|CrOS|iPad|iPhone|iPod|QtWebEngine/i.test(userAgent)
  )
    return null;
  if (/^Mac/i.test(os) && !(maxTouchPoints > 1)) return "mac";
  if (/^Linux/i.test(os)) return "linux";
  if (/^Win/i.test(os)) return "windows";
  return null;
}

async function cacheStudio(status, brewUpdate) {
  const registration = await navigator.serviceWorker.register(
    "/app/studio-sw.js",
    {
      scope: root,
      updateViaCache: "none",
    },
  );
  function updateStatus() {
    brewUpdate.hidden = !registration.waiting;
    status.textContent = registration.waiting
      ? "Update ready. Close all Studio windows and tabs to apply it."
      : registration.active
        ? "Studio is ready to open offline."
        : "Preparing Studio for offline use…";
  }
  function watch() {
    const worker = registration.installing;
    worker?.addEventListener("statechange", () => {
      if (worker.state === "redundant" && !registration.active) {
        status.textContent =
          "Offline setup failed. Reconnect and reopen Studio to retry.";
      } else updateStatus();
    });
    updateStatus();
  }
  registration.addEventListener("updatefound", watch);
  watch();
  await navigator.serviceWorker.ready;
  updateStatus();
}

export function setupInstall(by) {
  const os = desktopPlatform(navigator);
  const web = hosted();
  const button = by("downloadNative");
  const display = matchMedia("(display-mode: standalone)");
  if (web && "serviceWorker" in navigator) {
    for (const [rel, name] of [
      ["icon", "studio-192.png"],
      ["manifest", "manifest.webmanifest"],
    ]) {
      const link = document.createElement("link");
      link.rel = rel;
      link.href = root + "/" + name;
      document.head.append(link);
    }
    const status = by("offlineStatus");
    status.hidden = false;
    cacheStudio(status, by("brewUpdate")).catch(() => {
      status.textContent =
        "Offline setup failed. Reconnect and reopen Studio to retry.";
    });
  }
  if (!os || (!web && os !== "mac")) return;
  const mac = os === "mac";
  const dialog = by(mac ? "brewHelp" : "installHelp");
  by("linuxPackage").hidden = os !== "linux";
  button.append(mac ? "Download for Apple Silicon" : "Download app");
  button.title = mac
    ? "Download the prebuilt macOS app with Homebrew"
    : "Download Storage Saver Studio";
  let prompt,
    installed = false;
  function visibility() {
    button.hidden = installed || display.matches;
  }
  visibility();
  display.addEventListener("change", visibility);
  if (mac) {
    const copy = by("copyBrew");
    dialog.onclose = () => (copy.textContent = "Copy command");
    copy.onclick = async () => {
      const commands = by("brewCommands");
      try {
        await navigator.clipboard.writeText(commands.textContent);
        copy.textContent = "Copied";
      } catch {
        const range = document.createRange();
        range.selectNodeContents(commands);
        const selection = getSelection();
        selection.removeAllRanges();
        selection.addRange(range);
        copy.textContent = "Press ⌘C to copy";
      }
    };
  } else {
    window.addEventListener("beforeinstallprompt", (event) => {
      event.preventDefault();
      prompt = event;
    });
    window.addEventListener("appinstalled", () => {
      installed = true;
      prompt = null;
      dialog.close();
      visibility();
    });
  }
  button.onclick = async () => {
    if (!prompt) return dialog.showModal();
    const event = prompt;
    prompt = null;
    try {
      await event.prompt();
    } catch {
      dialog.showModal();
    }
  };
}

export function receiveFiles(load, note) {
  if (!hosted() || !window.launchQueue) return;
  window.launchQueue.setConsumer(async ({ files }) => {
    if (!files?.length) return;
    const results = await Promise.allSettled(
      files.map((handle) => handle.getFile()),
    );
    const opened = results
      .filter((result) => result.status === "fulfilled")
      .map((result) => result.value);
    if (opened.length) await load(opened);
    if (opened.length !== files.length)
      note(
        "Some photos could not be opened. Try Import to choose them again.",
        0,
      );
  });
}
