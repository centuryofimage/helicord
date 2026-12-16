// Find where GPUI receives mouse input (Window::dispatch_event and friends):
// the functions that get the cursor position, in logical pixels, as two f32s.
//
//     uv run --project tools/live tools/live/run.py tools/live/probes/find-input.js --seconds 60      then move the mouse over Discord
//
// 1. Reads the main window's window procedure (the class procedure of
//    `Zed::Window`: comctl32 subclasses the window itself) and follows
//    one WM_MOUSEMOVE through it with Stalker, collecting the functions in
//    Discord.exe it calls.
// 2. Attaches to each (only those with a normal prologue; see find-by-args.js)
//    and counts calls where one of the first four arguments points at the
//    last cursor position divided by the DPI scale. Reports the argument and
//    the offset the position sits at, and the words before it (enum tag).
// Moving the mouse is enough; nothing needs clicking.

const LINK_BASE = ptr("0x140000000");
const exe = Process.getModuleByName("Discord.exe");
const inExe = (p) => p.compare(exe.base) >= 0 && p.compare(exe.base.add(exe.size)) < 0;
const toVa = (p) => "0x" + ptr(p).sub(exe.base).add(LINK_BASE).toString(16);
const at = (va) => exe.base.add(ptr(va).sub(LINK_BASE));

// Functions the core hooks or replaces: never touch those from here.
const core = new Set(["0x149b06ce0", "0x14037cef8", "0x1483260a5", "0x1403217a0"]);

const user32 = Process.getModuleByName("user32.dll");
const u = (name, ret, args) => new NativeFunction(user32.getExportByName(name), ret, args, "win64");
const GetClassLongPtrW = u("GetClassLongPtrW", "pointer", ["pointer", "int"]);
const GetClassNameW = u("GetClassNameW", "int", ["pointer", "pointer", "int"]);
const GetWindowThreadProcessId = u("GetWindowThreadProcessId", "uint32", ["pointer", "pointer"]);
const IsWindowVisible = u("IsWindowVisible", "int", ["pointer"]);
const FindWindowExW = u("FindWindowExW", "pointer", ["pointer", "pointer", "pointer", "pointer"]);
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
    if (name.readUtf16String() !== "Zed::Window") continue;
    const proc = GetClassLongPtrW(h, -24); // GCLP_WNDPROC
    if (inExe(proc)) return { hwnd: h, proc };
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

let scale = 1;
let pos = null; // logical cursor position of the message being handled
let phase = "waiting";
const found = new Set();
const hits = new Map();

function onMove(lparam) {
  const l = lparam.toUInt32();
  const x = (l & 0xffff) << 16 >> 16, y = l >> 16 << 16 >> 16; // signed words
  pos = [x / scale, y / scale];
}

function scan(p) {
  // Look for the position as two f32s in the first 0x60 bytes.
  for (let o = 0; o <= 0x58; o += 4) {
    const x = p.add(o).readFloat(), y = p.add(o + 4).readFloat();
    if (Math.abs(x - pos[0]) < 0.6 && Math.abs(y - pos[1]) < 0.6) return o;
  }
  return -1;
}

function watch(targets) {
  phase = "watching";
  let n = 0;
  for (const t of targets) {
    const va = toVa(t);
    if (core.has(va)) continue;
    try { if (!hasPrologue(ptr(t))) continue; } catch (_) { continue; }
    const rec = { calls: 0, matched: 0, where: null, head: null };
    hits.set(va, rec);
    try {
      Interceptor.attach(ptr(t), {
        onEnter(args) {
          rec.calls++;
          if (!pos || rec.matched > 200) return;
          for (let i = 0; i < 4; i++) {
            try {
              const o = scan(args[i]);
              if (o < 0) continue;
              rec.matched++;
              if (!rec.where) {
                rec.where = `arg${i}+0x${o.toString(16)}`;
                const words = [];
                for (let k = 0; k < 0x30; k += 4) words.push(args[i].add(k).readU32().toString(16));
                rec.head = words.join(" ");
              }
              return;
            } catch (_) {}
          }
        },
      });
      n++;
    } catch (_) {}
  }
  send(`find-input: watching ${n} functions; keep moving the mouse`);
}

const w = mainWindow();
if (!w) throw new Error("no visible Zed::Window with its class procedure in Discord.exe");
scale = GetDpiForWindow(w.hwnd) / 96;
send(`find-input: window procedure ${toVa(w.proc)}, scale ${scale}`);

Interceptor.attach(w.proc, {
  onEnter(args) {
    if (args[1].toUInt32() !== 0x200) return; // WM_MOUSEMOVE
    onMove(args[3]);
    if (phase !== "waiting") return;
    phase = "tracing";
    this.traced = true;
    Stalker.follow(this.threadId, {
      events: { call: true },
      onCallSummary(s) {
        for (const t of Object.keys(s)) if (inExe(ptr(t))) found.add(t);
      },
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
    send(`find-input: one WM_MOUSEMOVE reached ${found.size} functions`);
    watch([...found]);
  }
}, 200);

rpc.exports = {
  finish() {
    if (phase !== "watching") return `stopped in phase ${phase}`;
    const rows = [...hits].filter(([, r]) => r.matched > 0).sort((a, b) => b[1].matched - a[1].matched);
    return `${rows.length} functions saw the cursor position:\n` +
      rows.map(([va, r]) => `${va}  ${r.matched}/${r.calls}  ${r.where}\n    ${r.head}`).join("\n");
  },
  dispose() { Interceptor.detachAll(); },
};
