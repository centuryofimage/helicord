// Find a function by the shape of its arguments, among the functions one call
// of a known function reaches. Used to find Window::paint_quad: Div::paint
// reaches it through closures, so fn-refs can't, and it has no strings.
//
//     uv run --project tools/live tools/live/run.py tools/live/probes/find-by-args.js --param fn=0x149e067b0 --seconds 40
//
// `fn` defaults to Div's paint on 2.0.101321; `lo` and `hi` bound the functions
// that get hooked.
//
// 1. Follows one call of `fn` (args: self, &mut Window, &mut App) with Stalker
//    and collects every function in Discord.exe it calls.
// 2. Attaches to each of them and counts calls that look like
//    f(&mut Window, &PaintQuad): first argument the same Window, second a
//    pointer to bounds that make sense at PaintQuad's offsets (upstream
//    layout from lab/gpui-ref: border_style +0, background +4, bounds +0x4c,
//    corner_radii +0x5c, border_widths +0x6c, border_color +0x7c).
// The app has to repaint while this runs: scroll or hover.

const LINK_BASE = ptr("0x140000000");
const exe = Process.getModuleByName("Discord.exe");
const at = (va) => exe.base.add(ptr(va).sub(LINK_BASE));
const inExe = (p) => p.compare(exe.base) >= 0 && p.compare(exe.base.add(exe.size)) < 0;
const toVa = (p) => "0x" + ptr(p).sub(exe.base).add(LINK_BASE).toString(16);

// Only hook functions in this range: GPUI's own code on 2.0.101321. Hooking
// all ~650 functions a Div paint reaches made Discord exit.
let lo = at("0x149900000"), hi = at("0x149f00000");
const inRange = (p) => p.compare(lo) >= 0 && p.compare(hi) < 0;

let window = null;
const found = new Set();
let targets = null;
const hits = new Map(); // va -> { calls, shaped, sample }
let phase = "waiting";

function plausibleBounds(p) {
  const x = p.readFloat(), y = p.add(4).readFloat(), w = p.add(8).readFloat(), h = p.add(12).readFloat();
  const ok = (v, lo) => Number.isFinite(v) && v >= lo && v < 20000 && (v === 0 || Math.abs(v) > 1e-3);
  return ok(x, -5000) && ok(y, -5000) && ok(w, 0) && ok(h, 0) && (w > 0 || h > 0) ? [x, y, w, h] : null;
}

// Interceptor overwrites a function's first 5 bytes with a jmp. A small leaf
// function whose loop jumps back into those bytes then runs garbage: that
// crashed Discord at 0x149c3996f. Only hook functions that open with a normal
// prologue (push, sub rsp, or spilling registers), which loops don't jump to.
function hasPrologue(p) {
  const b = p.readByteArray(4);
  const u = new Uint8Array(b);
  if (u[0] >= 0x53 && u[0] <= 0x57) return true; // push rbx/rsp/rbp/rsi/rdi
  if (u[0] === 0x41 && u[1] >= 0x54 && u[1] <= 0x57) return true; // push r12-r15
  if (u[0] === 0x48 && (u[1] === 0x83 || u[1] === 0x81) && u[2] === 0xec) return true; // sub rsp
  if ((u[0] === 0x48 || u[0] === 0x4c) && u[1] === 0x89 && (u[2] & 0xc7) === 0x44 && u[3] === 0x24) return true; // mov [rsp+x], reg
  return false;
}

function watch() {
  phase = "watching";
  const before = targets.length;
  targets = targets.filter((t) => { try { return hasPrologue(ptr(t)); } catch (_) { return false; } });
  send(`find-by-args: ${before - targets.length} of ${before} skipped for lacking a prologue`);
  for (const t of targets) {
    const va = toVa(t);
    const rec = { calls: 0, shaped: 0, sample: null, windowFirst: 0, arg1: null };
    hits.set(va, rec);
    try {
      Interceptor.attach(ptr(t), {
        onEnter(args) {
          rec.calls++;
          if (!args[0].equals(window)) return;
          rec.windowFirst++;
          if (rec.arg1 === null) {
            try {
              const words = [];
              for (let o = 0; o < 0x90; o += 4) words.push(args[1].add(o).readU32());
              rec.arg1 = words.map((w) => {
                const f = new Float32Array(new Uint32Array([w]).buffer)[0];
                return Math.abs(f) > 0.01 && Math.abs(f) < 100000 ? f.toFixed(1) : w.toString(16);
              }).join(" ");
            } catch (_) { rec.arg1 = "unreadable"; }
          }
          if (rec.shaped > 50) return;
          try {
            const q = args[1];
            const style = q.readU32();
            if (style > 1) return;
            const b = plausibleBounds(q.add(0x4c));
            if (!b) return;
            rec.shaped++;
            if (!rec.sample) rec.sample = `style ${style} bounds ${b.map((v) => v.toFixed(1)).join(",")}`;
          } catch (_) {}
        },
      });
    } catch (_) {}
  }
  send(`find-by-args: watching ${targets.length} functions`);
}

const trace = {
  onEnter(args) {
    if (phase !== "waiting") return;
    phase = "tracing";
    window = args[1];
    this.traced = true;
    Stalker.follow(this.threadId, {
      events: { call: true },
      onCallSummary(s) {
        for (const t of Object.keys(s)) if (inRange(ptr(t))) found.add(t);
      },
    });
  },
  onLeave() {
    if (!this.traced) return;
    Stalker.unfollow(this.threadId);
    Stalker.flush();
    phase = "traced";
    send("find-by-args: traced one call, waiting for the summary");
  },
};

// Stalker delivers the summary asynchronously; attach once it's there.
const timer = setInterval(() => {
  if (phase === "traced" && found.size > 0) {
    clearInterval(timer);
    targets = [...found];
    watch();
  }
}, 200);

rpc.exports = {
  init(params) {
    if (params.lo) lo = at(params.lo);
    if (params.hi) hi = at(params.hi);
    Interceptor.attach(at(params.fn || "0x149e067b0"), trace);
    send("find-by-args: waiting for a Div paint; scroll or hover");
  },
  finish() {
    if (phase !== "watching") return `stopped in phase ${phase}`;
    const rows = [...hits].filter(([, r]) => r.shaped > 0).sort((a, b) => b[1].shaped - a[1].shaped);
    const wf = [...hits].filter(([, r]) => r.windowFirst > 0).sort((a, b) => b[1].windowFirst - a[1].windowFirst);
    return `${rows.length} candidates of ${targets.length}\n` +
      rows.map(([va, r]) => `${va}  shaped ${r.shaped}/${r.calls}  ${r.sample}`).join("\n") +
      `\n\nfunctions called with the Window first (${wf.length}):\n` +
      wf.map(([va, r]) => `${va}  ${r.windowFirst}/${r.calls}\n    arg1: ${r.arg1}`).join("\n");
  },
  dispose() { Interceptor.detachAll(); },
};
