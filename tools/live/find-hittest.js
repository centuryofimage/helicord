// Find Frame::hit_test(out *HitTest, &Frame, position): among the functions
// one WM_MOUSEMOVE reaches, those called with a pointer into the Window and
// the cursor position (logical pixels), either packed in a register (Point<Pixels>
// is 8 bytes) or behind a pointer. Reports the pointer's offset in the
// Window (the frame's offset) and the output after return.
//
//     run.py find-hittest.js --seconds 40     then move the mouse over Discord
//
// The Window comes from the first Window::paint_quad call (0x149bb4640), a
// hook that removes itself. Only GPUI's range and functions with a prologue
// are hooked (see find-by-args.js), and a function that hasn't matched after
// 300 calls is let go, so hot functions don't stall Discord.

const LINK_BASE = ptr("0x140000000");
const exe = Process.getModuleByName("Discord.exe");
const at = (va) => exe.base.add(ptr(va).sub(LINK_BASE));
const toVa = (p) => "0x" + ptr(p).sub(exe.base).add(LINK_BASE).toString(16);
const inExe = (p) => p.compare(exe.base) >= 0 && p.compare(exe.base.add(exe.size)) < 0;
const lo = at("0x149900000"), hi = at("0x149f00000");
const inRange = (p) => p.compare(lo) >= 0 && p.compare(hi) < 0;
const core = new Set(["0x149b06ce0", "0x149bbf520"]);
const WINDOW_SIZE = 0x6000;

const user32 = Process.getModuleByName("user32.dll");
const u = (n, r, a) => new NativeFunction(user32.getExportByName(n), r, a, "win64");
const FindWindowExW = u("FindWindowExW", "pointer", ["pointer", "pointer", "pointer", "pointer"]);
const GetWindowThreadProcessId = u("GetWindowThreadProcessId", "uint32", ["pointer", "pointer"]);
const GetClassLongPtrW = u("GetClassLongPtrW", "pointer", ["pointer", "int"]);
const GetClassNameW = u("GetClassNameW", "int", ["pointer", "pointer", "int"]);
const IsWindowVisible = u("IsWindowVisible", "int", ["pointer"]);
const GetDpiForWindow = u("GetDpiForWindow", "uint32", ["pointer"]);

function mainWindow() {
  const pid = Memory.alloc(4), name = Memory.alloc(512);
  let h = ptr(0);
  for (;;) {
    h = FindWindowExW(ptr(0), h, ptr(0), ptr(0));
    if (h.isNull()) return null;
    GetWindowThreadProcessId(h, pid);
    if (pid.readU32() !== Process.id || !IsWindowVisible(h)) continue;
    GetClassNameW(h, name, 256);
    if (name.readUtf16String() === "Zed::Window") return { hwnd: h, proc: GetClassLongPtrW(h, -24) };
  }
}

function hasPrologue(p) {
  const b = new Uint8Array(p.readByteArray(4));
  if (b[0] >= 0x53 && b[0] <= 0x57) return true;
  if (b[0] === 0x41 && b[1] >= 0x54 && b[1] <= 0x57) return true;
  if (b[0] === 0x48 && (b[1] === 0x83 || b[1] === 0x81) && b[2] === 0xec) return true;
  if ((b[0] === 0x48 || b[0] === 0x4c) && b[1] === 0x89 && (b[2] & 0xc7) === 0x44 && b[3] === 0x24) return true;
  return false;
}

let window = null;
let scale = 1;
let pos = null;
let phase = "waiting";
const found = new Set();
const hits = new Map();

const f32 = (w) => new Float32Array(new Uint32Array([w]).buffer)[0];
const near = (x, y) => Math.abs(x - pos[0]) < 0.6 && Math.abs(y - pos[1]) < 0.6;

function isPos(a) {
  // Packed in the register?
  const lo32 = a.and(0xffffffff).toUInt32(), hi32 = a.shr(32).and(0xffffffff).toUInt32();
  if (near(f32(lo32), f32(hi32))) return "reg";
  try { if (near(a.readFloat(), a.add(4).readFloat())) return "ptr"; } catch (_) {}
  return null;
}

function inWindow(a) {
  return a.compare(window) >= 0 && a.compare(window.add(WINDOW_SIZE)) < 0;
}

function words(p, n) {
  const out = [];
  for (let k = 0; k < n; k += 8) out.push(p.add(k).readU64().toString(16));
  return out.join(" ");
}

function watch(targets) {
  phase = "watching";
  let n = 0;
  for (const t of targets) {
    const va = toVa(t);
    if (core.has(va)) continue;
    try { if (!hasPrologue(ptr(t))) continue; } catch (_) { continue; }
    const rec = { calls: 0, matched: 0, sample: null };
    hits.set(va, rec);
    let listener = null;
    try {
      listener = Interceptor.attach(ptr(t), {
        onEnter(args) {
          rec.calls++;
          if (rec.matched === 0 && rec.calls > 300) { listener.detach(); return; }
          if (!pos || rec.matched >= 20) return;
          const a = [args[0], args[1], args[2], args[3]];
          let w = -1, p = -1, how = null;
          for (let i = 0; i < 4; i++) {
            if (w < 0 && inWindow(a[i])) { w = i; continue; }
            if (p < 0) { const k = isPos(a[i]); if (k) { p = i; how = k; } }
          }
          if (w < 0 || p < 0) return;
          rec.matched++;
          if (!rec.sample) {
            this.dump = true;
            this.out = a[0];
            rec.sample = `arg${w} = window+0x${a[w].sub(window).toString(16)}, position in arg${p} (${how})`;
          }
        },
        onLeave(retval) {
          if (!this.dump) return;
          try { rec.sample += `\n    out arg0 after: ${words(this.out, 0x60)}\n    ret ${retval}`; } catch (_) {}
        },
      });
      n++;
    } catch (_) {}
  }
  send(`find-hittest: watching ${n} functions; keep moving the mouse`);
}

const w = mainWindow();
if (!w) throw new Error("no Zed::Window");
scale = GetDpiForWindow(w.hwnd) / 96;

const grab = Interceptor.attach(at("0x149bb4640"), {
  onEnter(args) {
    if (window) return;
    window = args[0];
    send(`find-hittest: window ${window}`);
  },
});

Interceptor.attach(w.proc, {
  onEnter(args) {
    if (args[1].toUInt32() !== 0x200) return; // WM_MOUSEMOVE
    const l = args[3].toUInt32();
    pos = [((l & 0xffff) << 16 >> 16) / scale, (l >> 16 << 16 >> 16) / scale];
    if (phase !== "waiting" || !window) return;
    grab.detach();
    phase = "tracing";
    this.traced = true;
    Stalker.follow(this.threadId, {
      events: { call: true },
      onCallSummary(s) { for (const t of Object.keys(s)) if (inRange(ptr(t))) found.add(t); },
    });
  },
  onLeave() {
    if (!this.traced) return;
    Stalker.unfollow(this.threadId);
    Stalker.flush();
    phase = "traced";
  },
});

const timer = setInterval(() => {
  if (phase === "traced" && found.size > 0) {
    clearInterval(timer);
    send(`find-hittest: one WM_MOUSEMOVE reached ${found.size} GPUI functions`);
    watch([...found]);
  }
}, 200);

rpc.exports = {
  finish() {
    const rows = [...hits].filter(([, r]) => r.matched > 0).sort((a, b) => b[1].matched - a[1].matched);
    return `phase ${phase}, window ${window}; ${rows.length} candidates\n` +
      rows.map(([va, r]) => `${va}  ${r.matched}/${r.calls}  ${r.sample}`).join("\n");
  },
  dispose() { Interceptor.detachAll(); },
};
