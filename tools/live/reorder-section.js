// Experiment: the sidebar is built from a static table of sections, each with
// a &[Page] slice (0x15163ace0, 6 entries of 0x40 bytes, slice at +0x30).
// Point the Experience section's slice at our own array, with Phoenix moved
// to the top. Pure data patch; the original pointer is restored on unload.

const LINK_BASE = ptr("0x140000000");
const exe = Process.getModuleByName("Discord.exe");
const at = (va) => exe.base.add(ptr(va).sub(LINK_BASE));

const EXPERIENCE = at("0x15163ad60");
const SLICE = EXPERIENCE.add(0x30);

const origPtr = SLICE.readPointer();
const origLen = SLICE.add(8).readU64();
const orig = Array.from(new Uint8Array(origPtr.readByteArray(origLen.toNumber())));
send(`Experience pages: [${orig}]`);

// Phoenix first, everything else in its original order (poggermode, 13, kept).
const pages = [16, ...orig.filter((p) => p !== 16)];
const arr = Memory.alloc(pages.length);
arr.writeByteArray(pages);

Memory.protect(SLICE, 16, "rw-");
SLICE.writePointer(arr);
SLICE.add(8).writeU64(pages.length);
send(`Experience pages now: [${pages}]  (close and reopen settings if it doesn't redraw)`);

// Frida calls rpc.exports.dispose when the script unloads.
rpc.exports = {
  dispose() {
    SLICE.writePointer(origPtr);
    SLICE.add(8).writeU64(origLen);
    Memory.protect(SLICE, 16, "r--");
  },
};
