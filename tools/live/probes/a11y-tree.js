// Feed Phoenix's per-frame accessibility updates into the helicord core and
// print the element tree it keeps.
//
//   zig build -Doptimize=ReleaseSafe
//   uv run --project tools/live tools/live/run.py tools/live/probes/a11y-tree.js \
//       --param dll=C:/path/to/zig-out/bin/helicord.dll --seconds 30
//
// The tree is printed every `every` seconds (default 10) and at the end. Labels
// are included, and those are people's names and messages: test account only.
// Windows can't unload the DLL from under Discord, so each run loads a copy named
// helicord-live-<time>.dll;
// that keeps zig-out writable for the next build. Delete the copies once
// Discord has exited.

const LINK_BASE = ptr("0x140000000");
const exe = Process.getModuleByName("Discord.exe");
const at = (va) => exe.base.add(ptr(va).sub(LINK_BASE));

// Third argument is the accesskit::TreeUpdate (builds/2.0.101321.toml, a11y_send_update).
const SEND_UPDATE = at("0x14d3cd6c0");

let core = null;
let hook = null;
let timer = null;
const dumpBuf = Memory.alloc(4 << 20);

function dumpText(label) {
  const updates = Memory.alloc(8);
  const elements = Memory.alloc(8);
  core.stats(updates, elements);
  const n = core.dump(dumpBuf, 4 << 20).toNumber();
  return `--- ${label}: ${updates.readU64()} updates, ${elements.readU64()} elements ---\n${dumpBuf.readUtf8String(n)}`;
}

rpc.exports = {
  init(params) {
    if (!params.dll) throw new Error("pass --param dll=<path to helicord.dll>");
    const copy = params.dll.replace(/\.dll$/i, `-live-${Date.now()}.dll`);
    File.writeAllBytes(copy, File.readAllBytes(params.dll));
    const mod = Module.load(copy);
    core = {
      onUpdate: new NativeFunction(mod.getExportByName("heli_a11y_on_update"), "void", ["pointer"]),
      dump: new NativeFunction(mod.getExportByName("heli_a11y_dump"), "size_t", ["pointer", "size_t"]),
      stats: new NativeFunction(mod.getExportByName("heli_a11y_stats"), "void", ["pointer", "pointer"]),
    };
    let first = true;
    hook = Interceptor.attach(SEND_UPDATE, {
      onEnter(args) {
        const u = args[2];
        if (first) {
          // Checks the Option<TreeInfo> niche that a11y.zig assumes.
          first = false;
          send(`first update: tree[0]=${u.add(24).readU64().toString(16)} root=${u.add(72).readU64().toString(16)} nodes=${u.add(16).readU64()}`);
        }
        core.onUpdate(u);
      },
    });
    const every = Number(params.every || 10) * 1000;
    timer = setInterval(() => send(dumpText("tree")), every);
    send(`loaded ${params.dll}, hooked ${SEND_UPDATE}`);
  },
  finish() {
    return core ? dumpText("final") : "core not loaded";
  },
  dispose() {
    if (timer) clearInterval(timer);
    if (hook) hook.detach();
  },
};
