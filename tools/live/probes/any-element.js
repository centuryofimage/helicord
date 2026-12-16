// What a Discord AnyElement looks like: 0x20 bytes here, against 0x18 in
// upstream GPUI (ArenaBox<dyn ElementObject>: data, vtable, Rc<Cell<bool>>).
//
//     uv run --project tools/live tools/live/run.py tools/live/probes/any-element.js --seconds 10
//
// Hooks gpui.div_children_push 0x149d664c0(&mut SmallVec, &AnyElement), which
// the core doesn't hook, and samples the element being pushed: its four words,
// which of them point into Discord.exe, and the vtable's first entries.

const LINK_BASE = ptr("0x140000000");
const exe = Process.getModuleByName("Discord.exe");
const at = (va) => exe.base.add(ptr(va).sub(LINK_BASE));
const inExe = (p) => p.compare(exe.base) >= 0 && p.compare(exe.base.add(exe.size)) < 0;
const show = (p) => (inExe(p) ? "exe:0x" + p.sub(exe.base).add(LINK_BASE).toString(16) : p.toString());

const seen = new Map(); // vtable -> { count, sample }
let calls = 0;

Interceptor.attach(at("0x149d664c0"), {
  onEnter(args) {
    calls++;
    if (calls % 7 !== 0 || seen.size >= 12) return; // sample, keep it cheap
    try {
      const e = args[1];
      const w = [0, 8, 16, 24].map((o) => e.add(o).readPointer());
      const vi = w.findIndex(inExe);
      if (vi < 0) return;
      const key = w[vi].toString();
      const s = seen.get(key);
      if (s) { s.count++; return; }
      const vt = [];
      for (let i = 0; i < 9; i++) vt.push(show(w[vi].add(i * 8).readPointer()));
      // The other heap words: an RcBox<Cell<bool>> is strong, weak, value.
      const extra = w.map((p, i) => {
        if (i === vi || inExe(p) || p.isNull()) return null;
        try { return `w${i}: ` + [0, 8, 16].map((o) => p.add(o).readU64().toString(16)).join(" "); } catch (_) { return `w${i}: unreadable`; }
      }).filter(Boolean);
      seen.set(key, { count: 1, sample: `words ${w.map(show).join(" ")}\n    vtable at w${vi}: ${vt.join(" ")}\n    ${extra.join("\n    ")}` });
    } catch (_) {}
  },
});

rpc.exports = {
  init() { send("any-element: sampling AnyElements pushed onto Div children"); },
  finish() {
    const out = [`${calls} pushes`];
    for (const [vt, s] of seen) out.push(`vtable ${show(ptr(vt))} x${s.count}\n    ${s.sample}`);
    return out.join("\n");
  },
};
