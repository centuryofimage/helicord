// Which code builds a piece of text? The quickest way from an element in the
// a11y tree (uia-dump.py, a11y-tree.js) to the Rust function that draws it,
// when the element has no author_id to search for.
//
//     run.py who-builds.js --param text="x64 ("
//
// Hooks the leyline text constructor (0x149665e00, docs/ui-components.md) and
// reports each distinct call site whose text contains `text`, with a short
// backtrace. Each site is reported once, so leaving it running is cheap.

const LINK_BASE = ptr("0x140000000");
const exe = Process.getModuleByName("Discord.exe");
const at = (va) => exe.base.add(ptr(va).sub(LINK_BASE));
const inExe = (p) => p.compare(exe.base) >= 0 && p.compare(exe.base.add(exe.size)) < 0;
const toVa = (p) => (inExe(p) ? "0x" + p.sub(exe.base).add(LINK_BASE).toString(16) : p.toString());

let needle = null;
const seen = new Map(); // call site -> { text, count }

// SharedString (SmolStr): byte 0 is 0..=23 inline length, 24 static &str at
// +8/+16, 25 Arc<str> with the pointer at +8 (data after two counters) and
// the length at +16.
function readShared(p) {
  const tag = p.readU8();
  if (tag <= 23) return p.add(1).readUtf8String(tag);
  const len = p.add(16).readU64().toNumber();
  if (len > 4096) return null;
  if (tag === 24) return p.add(8).readPointer().readUtf8String(len);
  if (tag === 25) return p.add(8).readPointer().add(16).readUtf8String(len);
  return null;
}

Interceptor.attach(at("0x149665e00"), {
  onEnter(args) {
    if (needle === null) return;
    const site = this.returnAddress;
    const key = site.toString();
    const hit = seen.get(key);
    if (hit) {
      hit.count++;
      return;
    }
    let text;
    try {
      text = readShared(args[2]);
    } catch (e) {
      return;
    }
    if (text === null || !text.includes(needle)) return;
    const trace = Thread.backtrace(this.context, Backtracer.FUZZY).slice(0, 6).map(toVa).join(" < ");
    seen.set(key, { text, count: 1 });
    send(`text "${text}" built at ${toVa(site)}\n  ${trace}`);
  },
});

rpc.exports = {
  init(params) {
    needle = params.text ?? null;
    send(needle === null ? "who-builds: pass --param text=..." : `who-builds: waiting for text containing "${needle}"`);
  },
  finish() {
    const lines = [...seen].map(([site, v]) => `${toVa(ptr(site))}  x${v.count}  "${v.text}"`);
    return lines.length ? lines.join("\n") : "no matching text was built";
  },
  dispose() {},
};
