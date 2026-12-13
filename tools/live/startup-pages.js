// Run with --spawn. Watches the sidebar key -> page table from process start,
// to find when sidebar rows get their page values, and remaps Phoenix to
// Language & Time's page (15) to test borrowing a page value.

const LINK_BASE = ptr("0x140000000");
const exe = Process.getModuleByName("Discord.exe");
const at = (va) => exe.base.add(ptr(va).sub(LINK_BASE));
const toVa = (p) =>
  p.compare(exe.base) >= 0 && p.compare(exe.base.add(exe.size)) < 0
    ? "0x" + p.sub(exe.base).add(LINK_BASE).toString(16)
    : p.toString();

const BORROWER = "phoenix_sidebar_item";
const BORROWED_PAGE = 15;
const t0 = Date.now();
const stamp = () => `${((Date.now() - t0) / 1000).toFixed(1)}s`;

function str(p, len) {
  try {
    return p.readUtf8String(len.toInt32());
  } catch (e) {
    return `<unreadable ${p}>`;
  }
}

// Count calls per caller so a hot path doesn't flood the log.
const counts = new Map();
function once(key, line) {
  const n = (counts.get(key) || 0) + 1;
  counts.set(key, n);
  if (n === 1 || n === 10 || n === 100 || n === 1000) send(`${stamp()} ${line}${n > 1 ? ` (call #${n})` : ""}`);
}

// sidebar_key_to_page(key, len) -> u8 in al
Interceptor.attach(at("0x148347113"), {
  onEnter(args) {
    this.key = str(args[0], args[1]);
    this.caller = toVa(this.returnAddress);
  },
  onLeave(retval) {
    const page = retval.toUInt32() & 0xff;
    let note = "";
    if (this.key === BORROWER) {
      retval.replace(ptr(BORROWED_PAGE));
      note = `, replaced with ${BORROWED_PAGE}`;
    }
    once(`lookup ${this.key} ${this.caller}`, `lookup ${this.key} -> ${page}${note} from ${this.caller}`);
  },
});

// table iterator constructor (out, flag)
Interceptor.attach(at("0x14834715d"), {
  onEnter() {
    const caller = toVa(this.returnAddress);
    once(`iter ${caller}`, `table iterator from ${caller}`);
  },
});

Interceptor.attach(at("0x1402bda41"), {
  onEnter(args) {
    send(`${stamp()} set_page page=${args[1].toUInt32() & 0xff}`);
  },
});

Interceptor.attach(at("0x1402be16a"), {
  onEnter(args) {
    send(`${stamp()} page_to_key -> ${str(args[1], args[2])}`);
  },
});

send("startup-pages loaded before Discord's code ran");
