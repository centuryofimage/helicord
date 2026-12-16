// The PlatformInput tags as Window::dispatch_event (0x149bbf520 on
// 2.0.101321, found with find-input.js) receives them: for each tag, a count
// and the first event's words. Cheap: one hook, called once per input event.
//
//     uv run --project tools/live tools/live/run.py tools/live/probes/input-tags.js --seconds 40     then move, click and scroll

const exe = Process.getModuleByName("Discord.exe");
const at = (va) => exe.base.add(ptr(va).sub(ptr("0x140000000")));
let fnVa = "0x149bbf520";
const tags = new Map();
const self = new Set();

function words(p) {
  const out = [];
  for (let o = 0; o < 0x30; o += 4) {
    const w = p.add(o).readU32();
    const f = new Float32Array(new Uint32Array([w]).buffer)[0];
    out.push(Math.abs(f) > 0.01 && Math.abs(f) < 100000 ? f.toFixed(1) : w.toString(16));
  }
  return out.join(" ");
}

rpc.exports = {
  init(params) {
    if (params.fn) fnVa = params.fn;
    Interceptor.attach(at(fnVa), {
      onEnter(args) {
        self.add(args[0].toString());
        const tag = args[1].readU32();
        const r = tags.get(tag) || { n: 0, first: null };
        r.n++;
        if (!r.first) try { r.first = words(args[1]); } catch (_) { r.first = "unreadable"; }
        tags.set(tag, r);
      },
    });
    send(`input-tags: hooked ${fnVa}; move, click and scroll`);
  },
  finish() {
    return `arg0 values: ${[...self].join(", ")}\n` +
      [...tags].sort((a, b) => a[0] - b[0]).map(([t, r]) => `tag 0x${t.toString(16)}  x${r.n}  ${r.first}`).join("\n");
  },
  dispose() { Interceptor.detachAll(); },
};
