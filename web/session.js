// Only the manifest is rewritten on slider changes. Source and reference bytes
// are shared across copies, with a single transaction for each IDB revision.
let db,
  directory,
  previous = new Map(),
  queue = Promise.resolve();
const ids = new WeakMap();
function idFor(file) {
  if (!ids.has(file)) ids.set(file, crypto.randomUUID());
  return ids.get(file);
}
function transaction(mode, work) {
  return new Promise((resolve, reject) => {
    const tx = db.transaction("session", mode);
    const request = work(tx.objectStore("session"));
    tx.oncomplete = () => resolve(request?.result);
    tx.onabort = () => reject(tx.error || Error("Storage operation failed"));
  });
}
async function open() {
  const key = "storage-saver-studio-web:" + location.pathname;
  db = await new Promise((resolve, reject) => {
    const req = indexedDB.open(key, 1);
    req.onupgradeneeded = () => req.result.createObjectStore("session");
    req.onsuccess = () => resolve(req.result);
    req.onerror = () => reject(req.error);
  });
  // Local file URLs can have IndexedDB without OPFS.
  try {
    const root = await navigator.storage.getDirectory();
    directory = await root.getDirectoryHandle("storage-saver-studio", {
      create: true,
    });
  } catch {
    directory = null;
  }
}
export async function restoreSession() {
  await open();
  const state = await transaction("readonly", (store) => store.get("manifest"));
  if (!state) return null;
  const files = new Map();
  for (const meta of state.files) {
    previous.set(meta.id, meta);
    let blob;
    if (meta.disk) {
      const file = await (await directory.getFileHandle(meta.id)).getFile();
      // The live session and undo history must survive removal from storage.
      blob = new Blob([await file.arrayBuffer()]);
    } else blob = await transaction("readonly", (store) => store.get(meta.id));
    if (!blob || blob.size !== meta.size)
      throw Error("Incomplete stored photo");
    const file = new File([blob], meta.name, {
      type: meta.type,
      lastModified: meta.modified,
    });
    files.set(meta.id, file);
    ids.set(file, meta.id);
  }
  for (const p of state.photos) {
    p.file = files.get(p.file);
    p.reference = files.get(p.reference);
  }
  return state;
}
export function storeSession(state) {
  const files = new Map();
  const add = (file) => {
    if (!file) return null;
    const id = idFor(file);
    files.set(id, file);
    return id;
  };
  const manifest = state && {
    ...state,
    photos: state.photos.map(
      ({ name, file, source, reference, edit, mark, captureTime }) => ({
        captureTime,
        name,
        file: add(file),
        source,
        reference: add(reference),
        edit,
        mark,
      }),
    ),
  };
  const write = async () => {
    if (!db) await open();
    const next = new Map(),
      newBlobs = new Map(),
      created = [];
    try {
      for (const [id, file] of files) {
        if (previous.has(id)) {
          next.set(id, previous.get(id));
          continue;
        }
        const meta = {
          id,
          name: file.name,
          size: file.size,
          type: file.type,
          modified: file.lastModified,
          disk: !!directory,
        };
        next.set(id, meta);
        if (directory) {
          const handle = await directory.getFileHandle(id, { create: true });
          created.push(id);
          await file.stream().pipeTo(await handle.createWritable());
        } else newBlobs.set(id, new Blob([await file.arrayBuffer()]));
      }
      if (manifest) manifest.files = [...next.values()];
      await transaction("readwrite", (store) => {
        for (const key of previous.keys())
          if (!next.has(key)) store.delete(key);
        for (const [id, blob] of newBlobs) store.put(blob, id);
        if (manifest) store.put(manifest, "manifest");
        else store.clear();
      });
    } catch (error) {
      for (const key of created)
        await directory.removeEntry(key).catch(() => {});
      throw error;
    }
    const old = previous;
    previous = next;
    for (const [key, meta] of old)
      if (meta.disk && !next.has(key)) await directory.removeEntry(key);
  };
  queue = queue.catch(() => {}).then(write);
  return queue;
}
