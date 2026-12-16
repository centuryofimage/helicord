// Find Div's request_layout by sampling who calls GPUI's taffy wrapper.
//
//   uv run --project tools/live tools/live/run.py tools/live/probes/find-div-layout.js --seconds 15
//
// Every element's layout ends in TaffyLayoutEngine::request_layout (or a
// request_keyed_measure copy for text and other measured leaves). Div is by
// far the most common element, so the call chain seen most often above the
// busiest function should run through Interactivity::request_layout,
// Div::request_layout and the Drawable<Div> vtable method. Move the mouse or
// scroll in Discord while this runs so frames get laid out. This is how
// gpui.div_layout_closure was found.

const exe = Process.getModuleByName("Discord.exe");
const LINK = ptr("0x140000000");
const at = (va) => exe.base.add(ptr(va).sub(LINK));
const toVa = (p) => "0x" + p.sub(exe.base).add(LINK).toString(16).replace(/^0x/, "");

// Functions that use taffy.rs's EXPECT_MESSAGE (anchor-scan, 2.0.101321).
const CANDIDATES = [
  "0x14d4f3d12", "0x1484883ad", "0x14f1417b4", "0x1484c19a0", "0x1484c1720", "0x1484c1bc0",
  "0x1484c1e60", "0x1484c28a0", "0x1493c66f0", "0x1484c2390", "0x14940c1c0", "0x149cd1ff0",
  "0x1484c2610", "0x1493c6990", "0x1493c6c20", "0x1484c2100", "0x1484fef80", "0x1484ff240",
  "0x1484fea30", "0x1484fecd0", "0x1484fe770", "0x149d84770",
];
const DEPTH = 6;
const SAMPLE_EVERY = 25;

const counts = {};
const chains = {};
for (const va of CANDIDATES) {
  counts[va] = 0;
  chains[va] = {};
  try {
    Interceptor.attach(at(va), {
      onEnter() {
        const n = ++counts[va];
        if (n % SAMPLE_EVERY !== 1) return;
        const frames = Thread.backtrace(this.context, Backtracer.ACCURATE)
          .slice(0, DEPTH)
          .filter((p) => p.compare(exe.base) >= 0 && p.compare(exe.base.add(exe.size)) < 0)
          .map(toVa);
        const key = frames.join(" < ");
        chains[va][key] = (chains[va][key] || 0) + 1;
      },
    });
  } catch (e) {
    send(`could not hook ${va}: ${e.message}`);
  }
}

rpc.exports = {
  finish() {
    const out = [];
    const busy = Object.entries(counts).filter(([, n]) => n > 0).sort((a, b) => b[1] - a[1]);
    out.push("calls: " + busy.map(([va, n]) => `${va} ${n}`).join(", "));
    for (const [va] of busy.slice(0, 3)) {
      out.push(`\n${va}: return-address chains (sampled 1/${SAMPLE_EVERY})`);
      const top = Object.entries(chains[va]).sort((a, b) => b[1] - a[1]).slice(0, 12);
      for (const [chain, n] of top) out.push(`  ${String(n).padStart(4)}  ${chain}`);
    }
    return out.join("\n");
  },
};
send(`hooked ${CANDIDATES.length} taffy callers; move the mouse over Discord`);
