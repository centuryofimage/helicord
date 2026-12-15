// Find Window::insert_hitbox(out *Hitbox, window, &Bounds, behavior): among
// the functions one Div prepaint reaches, the ones that write a copy of the
// bounds they were given into the struct their first argument points at.
//
//     run.py find-hitbox.js --seconds 40      then hover over Discord
//
// Same method and safety rules as find-by-args.js: GPUI's range only, and
// only functions with a normal prologue.

const LINK_BASE = ptr("0x140000000");
const exe = Process.getModuleByName("Discord.exe");
const at = (va) => exe.base.add(ptr(va).sub(LINK_BASE));
const toVa = (p) => "0x" + ptr(p).sub(exe.base).add(LINK_BASE).toString(16);
const lo = at("0x149900000"), hi = at("0x149f00000");
const inRange = (p) => p.compare(lo) >= 0 && p.compare(hi) < 0;
const core = new Set(["0x149b06ce0", "0x149bbf520"]); // hooked by the core

function hasPrologue(p) {
  const u = new Uint8Array(p.readByteArray(4));
  if (u[0] >= 0x53 && u[0] <= 0x57) return true;
  if (u[0] === 0x41 && u[1] >= 0x54 && u[1] <= 0x57) return true;
  if (u[0] === 0x48 && (u[1] === 0x83 || u[1] === 0x81) && u[2] === 0xec) return true;
  if ((u[0] === 0x48 || u[0] === 0x4c) && u[1] === 0x89 && (u[2] & 0xc7) === 0x44 && u[3] === 0x24) return true;
  return false;
}

function bounds(p) {
  const v = [0, 4, 8, 12].map((o) => p.add(o).readFloat());
  const ok = v.every((x) => Number.isFinite(x) && Math.abs(x) < 20000) && v[2] > 0 && v[3] > 0;
  return ok ? v : null;
}

let phase = "waiting";
const found = new Set();
const hits = new Map();

function watch(targets) {
  phase = "watching";
  let n = 0;
  for (const t of targets) {
    const va = toVa(t);
    if (core.has(va)) continue;
    try { if (!hasPrologue(ptr(t))) continue; } catch (_) { continue; }
    const rec = { calls: 0, matched: 0, sample: null };
    hits.set(va, rec);
    try {
      Interceptor.attach(ptr(t), {
        onEnter(args) {
          rec.calls++;
          this.a = [args[0], args[1], args[2], args[3]];
          this.b = null;
          if (rec.matched > 100) return;
          for (let i = 0; i < 4 && !this.b; i++) {
            try { const b = bounds(args[i]); if (b) { this.b = b; this.bi = i; } } catch (_) {}
          }
        },
        onLeave(retval) {
          if (!this.b) return;
          // Hitbox: u64 id, then the bounds at +8. Out is any other argument,
          // or the returned pointer.
          const outs = this.a.map((p, i) => [p, `arg${i}`]).filter((_, i) => i !== this.bi);
          outs.push([retval, "ret"]);
          for (const [p, name] of outs) {
            try {
              const id = p.readU64();
              if (id.compare(uint64(0)) <= 0 || id.compare(uint64(10000000)) > 0) continue;
              const v = [8, 12, 16, 20].map((k) => p.add(k).readFloat());
              if (!v.every((x, i) => Math.abs(x - this.b[i]) < 0.01)) continue;
              rec.matched++;
              if (!rec.sample) {
                const words = [];
                for (let k = 0; k < 0x30; k += 4) words.push(p.add(k).readU32().toString(16));
                rec.sample = `bounds in arg${this.bi}, hitbox in ${name}; args ${this.a.join(" ")}: ${words.join(" ")}`;
              }
              return;
            } catch (_) {}
          }
        },
      });
      n++;
    } catch (_) {}
  }
  send(`find-hitbox: watching ${n} functions; keep hovering`);
}

Interceptor.attach(at("0x149db07b0"), {
  onEnter() {
    if (phase !== "waiting") return;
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
    send(`find-hitbox: one Div prepaint reached ${found.size} functions`);
    watch([...found]);
  }
}, 200);

rpc.exports = {
  finish() {
    const rows = [...hits].filter(([, r]) => r.matched > 0).sort((a, b) => b[1].matched - a[1].matched);
    return `phase ${phase}; ${rows.length} candidates\n` + rows.map(([va, r]) => `${va}  ${r.matched}/${r.calls}  ${r.sample}`).join("\n");
  },
  dispose() { Interceptor.detachAll(); },
};
