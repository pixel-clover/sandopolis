export const BIOS_KEY_PREFIX = "__segacd_bios_";
export const S32X_BIOS_KEY_PREFIX = "__s32x_bios_";

const MAX_RECENT_ROMS = 10;
const MAX_RECENT_BYTES = 128 * 1024 * 1024;
const RECENTS = "recent-roms";

function isBiosKey(name) {
    return name.startsWith(BIOS_KEY_PREFIX) || name.startsWith(S32X_BIOS_KEY_PREFIX);
}

function newestFirst(a, b) {
    return b.timestamp - a.timestamp;
}

function nextTimestamp(entries) {
    return Math.max(Date.now(), ...entries.map((entry) => entry.timestamp + 1));
}

function trimRecentRoms(tx, entries) {
    const metadata = tx.objectStore(RECENTS);
    const roms = tx.objectStore("roms");
    let count = 0;
    let size = 0;
    for (const entry of entries) {
        if (entry.size <= MAX_RECENT_BYTES) {
            count++;
            size += entry.size;
            if (count <= MAX_RECENT_ROMS && size <= MAX_RECENT_BYTES) continue;
        }
        metadata.delete(entry.name);
        roms.delete(entry.name);
    }
}

export function upgradeRomCache(tx) {
    const metadata = tx.db.createObjectStore(RECENTS, {keyPath: "name"});
    const entries = [];
    const request = tx.objectStore("roms").openCursor();
    request.onsuccess = () => {
        const cursor = request.result;
        if (!cursor) {
            trimRecentRoms(tx, entries.sort(newestFirst));
            return;
        }
        if (!isBiosKey(cursor.key)) {
            const {bytes, timestamp} = cursor.value;
            const entry = {name: cursor.key, size: bytes.byteLength, timestamp};
            entries.push(entry);
            metadata.put(entry);
        }
        cursor.continue();
    };
}

function readRequest(request) {
    return new Promise((resolve, reject) => {
        request.onsuccess = () => resolve(request.result);
        request.onerror = () => reject(request.error);
    });
}

function commit(tx) {
    return new Promise((resolve, reject) => {
        tx.oncomplete = () => resolve();
        tx.onabort = () => reject(tx.error ?? new DOMException("Transaction aborted", "AbortError"));
    });
}

export async function getRecentRoms(db) {
    const tx = db.transaction(RECENTS, "readonly");
    const entries = await readRequest(tx.objectStore(RECENTS).getAll());
    return entries.sort(newestFirst);
}

export async function readRecentRom(db, name) {
    const tx = db.transaction("roms", "readonly");
    const entry = await readRequest(tx.objectStore("roms").get(name));
    return entry?.bytes;
}

export async function saveRecentRom(db, name, bytes) {
    const size = bytes.byteLength;
    if (size > MAX_RECENT_BYTES) throw new RangeError("ROM exceeds the recent ROMs cache limit");
    if (isBiosKey(name)) throw new Error("ROM filename is reserved for a BIOS");
    const tx = db.transaction([RECENTS, "roms"], "readwrite");
    const metadata = tx.objectStore(RECENTS);
    const request = metadata.getAll();
    request.onsuccess = () => {
        const previous = request.result.filter((entry) => entry.name !== name).sort(newestFirst);
        const entry = {name, size, timestamp: nextTimestamp(request.result)};
        trimRecentRoms(tx, [entry, ...previous]);
        metadata.put(entry);
        tx.objectStore("roms").put({bytes}, name);
    };
    await commit(tx);
}

export async function touchRecentRom(db, name) {
    const tx = db.transaction(RECENTS, "readwrite");
    const metadata = tx.objectStore(RECENTS);
    const request = metadata.getAll();
    request.onsuccess = () => {
        const entries = request.result;
        const entry = entries.find((entry) => entry.name === name);
        if (entry) metadata.put({...entry, timestamp: nextTimestamp(entries)});
    };
    await commit(tx);
}
