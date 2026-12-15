// Every function one call of a function makes, recursively, with counts. For
// finding code reached through closures and trait objects, which fn-refs can't
// follow statically.
//
//     run.py trace-calls.js --param fn=0x149e067b0 [--param skip=200] [--param top=80]
//
// Waits `skip` calls (so the app is past startup), then follows the next call
// with Stalker on its own thread and stops when it returns. One call only:
// Stalker recompiles everything it runs, so a traced call is slow.
// Also counts, per target, calls whose first argument equals the traced
// function's argument `same` (default 1, e.g. GPUI's &mut Window).

const LINK_BASE = ptr("0x140000000");
const exe = Process.getModuleByName("Discord.exe");
const at = (va) => exe.base.add(ptr(va).sub(LINK_BASE));
const inExe = (p) => p.compare(exe.base) >= 0 && p.compare(exe.base.add(exe.size)) < 0;
const toVa = (p) => "0x" + ptr(p).sub(exe.base).add(LINK_BASE).toString(16);

let target = null, skip = 200, top = 80;
let calls = 0, tracing = false, done = false;
let summary = null;

function attach() {
  Interceptor.attach(target, {
    onEnter() {
      if (done || tracing || ++calls < skip) return;
      tracing = true;
      this.traced = true;
      Stalker.follow(this.threadId, {
        events: { call: true },
        onCallSummary(s) { summary = Object.assign(summary ?? {}, s); },
      });
    },
    onLeave() {
      if (!this.traced) return;
      Stalker.unfollow(this.threadId);
      Stalker.flush();
      done = true;
      send("trace-calls: traced one call");
    },
  });
}

rpc.exports = {
  init(params) {
    target = at(params.fn);
    if (params.skip) skip = parseInt(params.skip);
    if (params.top) top = parseInt(params.top);
    attach();
    send(`trace-calls: waiting for call ${skip} of ${params.fn}`);
  },
  finish() {
    Stalker.garbageCollect();
    if (!summary) return done ? "traced, but no summary arrived yet" : `only ${calls} calls`;
    const rows = Object.entries(summary)
      .filter(([t]) => inExe(ptr(t)))
      .sort((a, b) => b[1] - a[1]);
    return `${rows.length} distinct targets in Discord.exe\n` +
      rows.slice(0, top).map(([t, n]) => `${String(n).padStart(6)}  ${toVa(t)}`).join("\n");
  },
};
