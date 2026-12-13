// Experiment: claim the hidden poggermode page (13) as a sidebar row after
// Phoenix. Data patch: the Experience section's page slice. Hook: the sidebar
// visibility check, so page 13 isn't filtered out. Undone on unload.

const LINK_BASE = ptr("0x140000000");
const exe = Process.getModuleByName("Discord.exe");
const at = (va) => exe.base.add(ptr(va).sub(LINK_BASE));

const CLAIMED = 13;
const SLICE = at("0x15163ad60").add(0x30); // Experience section, &[Page]

const origPtr = SLICE.readPointer();
const origLen = SLICE.add(8).readU64();
const orig = Array.from(new Uint8Array(origPtr.readByteArray(origLen.toNumber())));
const pages = [...orig.filter((p) => p !== CLAIMED), CLAIMED];
const arr = Memory.alloc(pages.length);
arr.writeByteArray(pages);
Memory.protect(SLICE, 16, "rw-");
SLICE.writePointer(arr);
SLICE.add(8).writeU64(pages.length);
send(`Experience pages: [${orig}] -> [${pages}]`);

// sidebar page visible?(env, &page) -> bool
let logged = false;
Interceptor.attach(at("0x14037cef8"), {
  onEnter(args) {
    this.page = args[1].readU8();
  },
  onLeave(retval) {
    if (this.page !== CLAIMED) return;
    if (!logged) {
      send(`visibility check for page ${CLAIMED} returned ${retval.toUInt32() & 0xff}, forcing 1`);
      logged = true;
    }
    retval.replace(ptr(1));
  },
});

Interceptor.attach(at("0x1402bda41"), {
  onEnter(args) {
    send(`set_page page=${args[1].toUInt32() & 0xff}`);
  },
});

rpc.exports = {
  dispose() {
    SLICE.writePointer(origPtr);
    SLICE.add(8).writeU64(origLen);
    Memory.protect(SLICE, 16, "r--");
  },
};

send("claim-page loaded: reopen settings, look after Phoenix, click the new row");
