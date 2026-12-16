// Find Window.next_hitbox_id and Window.mouse_hit_test by their values.
//
//     uv run --project tools/live tools/live/run.py tools/live/probes/find-hitbox-fields.js \
//         --seconds 30 [--param counter=0x3ff0]     then move the mouse
//
// Reads the Window (from the first Window::paint_quad call) twice a second:
// - counters: u64s that only ever grow, by 1 to 100000 per read. One of them
//   is next_hitbox_id (never reset, grows by the hitboxes of each frame).
// - hit tests: 80-byte HitTest { ids: SmallVec<[HitboxId; 8]>, hover_hitbox_count }.
//   SmallVec puts its 64 bytes of inline data first, then the length
//   (lab/gpui-ref types). So: 8 id slots, a length 1..8, a hover count no
//   larger than it, and the ids just below next_hitbox_id.
// The first answers the second: on a new build, run it once for the counters,
// then again with `counter` set to next_hitbox_id's offset (the default is
// 2.0.101321's).
// Reading while the UI thread writes can tear a value; the counts over many
// reads sort that out.

const exe = Process.getModuleByName("Discord.exe");
const at = (va) => exe.base.add(ptr(va).sub(ptr("0x140000000")));
const SIZE = 0x6000;

let counter = 0x3ff0;
let window = null;
const grab = Interceptor.attach(at("0x149bb4640"), {
  onEnter(args) { if (!window) window = args[0]; },
});

let prev = null;
const grows = new Map(); // offset -> times it grew
const shrinks = new Map();
const hitTests = new Map(); // "counter@hit" -> count, sample

function tick() {
  if (!window) return;
  grab.detach();
  const cur = new BigUint64Array(window.readByteArray(SIZE));
  if (prev) {
    for (let i = 0; i < cur.length; i++) {
      const d = cur[i] - prev[i];
      if (d > 0n && d <= 100000n && cur[i] < (1n << 40n)) grows.set(i * 8, (grows.get(i * 8) || 0) + 1);
      else if (d < 0n) shrinks.set(i * 8, (shrinks.get(i * 8) || 0) + 1);
    }
    // Look for hit tests below each counter that has grown.
    for (const [off] of grows) {
      const n = cur[off / 8];
      if (off !== counter) continue;
      for (let i = 0; i + 10 <= cur.length; i++) {
        const len = cur[i + 8];
        if (len < 1n || len > 8n) continue;
        const hover = cur[i + 9];
        if (hover > len) continue;
        let ok = true;
        for (let k = 0n; k < len; k++) {
          const id = cur[i + Number(k)];
          if (!(id < n && id + 50000n > n)) { ok = false; break; }
        }
        if (!ok) continue;
        const key = `next_hitbox_id +0x${off.toString(16)}, mouse_hit_test +0x${(i * 8).toString(16)}`;
        const r = hitTests.get(key) || { n: 0, sample: null };
        r.n++;
        if (!r.sample) r.sample = `counter ${n}, len ${len}, ids ${[...cur.slice(i, i + Number(len))].join(",")}, hover ${hover}`;
        hitTests.set(key, r);
      }
    }
  }
  prev = cur;
}

const timer = setInterval(() => { try { tick(); } catch (e) { send(`tick: ${e}`); } }, 500);

rpc.exports = {
  init(params) {
    if (params.counter) counter = Number(params.counter);
  },
  finish() {
    clearInterval(timer);
    const steady = [...grows].filter(([o]) => !shrinks.has(o)).sort((a, b) => b[1] - a[1]).slice(0, 15);
    const ht = [...hitTests].sort((a, b) => b[1].n - a[1].n).slice(0, 15);
    return `window ${window}\ncounters that grew and never shrank (offset: times):\n` +
      steady.map(([o, n]) => `  +0x${o.toString(16)}: ${n}  now ${window.add(o).readU64()}`).join("\n") +
      `\nhit test candidates:\n` + ht.map(([k, r]) => `  ${k}: ${r.n}  ${r.sample}`).join("\n");
  },
  dispose() { Interceptor.detachAll(); },
};
