// Sample the Style values GPUI lays out, for a template our own elements can
// copy and for how fields like Style.size are encoded.
//
//     uv run --project tools/live tools/live/run.py tools/live/probes/style-sample.js \
//         --seconds 15 --param out=C:/absolute/style.bin     (make Discord repaint meanwhile)
//
// Hooks gpui.window_request_layout 0x149aa5e10(window, &Style, children..., cx),
// which the core doesn't hook. Style is 0x278 bytes; offsets from
// lab/offsets.py: size +0x1d8, min_size +0x1e8, background +0x170,
// padding +0x140, display +0x271, flex_direction +0x272.
// Writes the most common pointer-free style to `out`, absolute because relative
// paths land in Discord's working directory.

const LINK_BASE = ptr("0x140000000");
const exe = Process.getModuleByName("Discord.exe");
const at = (va) => exe.base.add(ptr(va).sub(LINK_BASE));
const SIZE = 0x278;

const counts = new Map(); // hex -> { n, bytes }
const sizes = new Map(); // hex of Style.size -> n
let calls = 0;
let outPath = null;

function hex(buf) {
  return Array.from(new Uint8Array(buf), (b) => b.toString(16).padStart(2, "0")).join("");
}

// A heap or module pointer on 64-bit Windows: 0x0000_01xx_xxxx_xxxx to 0x7fff...
function hasPointer(buf) {
  const v = new BigUint64Array(buf);
  for (const w of v) if (w > 0x10000000000n && w < 0x800000000000n) return true;
  return false;
}

Interceptor.attach(at("0x149aa5e10"), {
  onEnter(args) {
    if (++calls % 3 !== 0 || counts.size > 400) return;
    const buf = args[1].readByteArray(SIZE);
    const s = hex(args[1].add(0x1d8).readByteArray(16));
    sizes.set(s, (sizes.get(s) ?? 0) + 1);
    if (hasPointer(buf)) return;
    const h = hex(buf);
    const c = counts.get(h);
    if (c) c.n++; else counts.set(h, { n: 1, bytes: buf });
  },
});

rpc.exports = {
  init(params) {
    if (!params.out) throw new Error("pass --param out=<absolute path>");
    outPath = params.out;
    send("style-sample: sampling styles");
  },
  finish() {
    const best = [...counts.values()].sort((a, b) => b.n - a.n);
    if (best.length === 0) return `${calls} calls, no pointer-free style`;
    const f = new File(outPath, "wb");
    f.write(best[0].bytes);
    f.close();
    const top = [...sizes].sort((a, b) => b[1] - a[1]).slice(0, 12);
    return `${calls} calls, ${counts.size} distinct pointer-free styles; most common seen ${best[0].n}x, written to ${outPath}\n` +
      `Style.size encodings (w then h, 8 bytes each):\n` + top.map(([s, n]) => `  ${s.slice(0, 16)} ${s.slice(16)}  x${n}`).join("\n");
  },
};
