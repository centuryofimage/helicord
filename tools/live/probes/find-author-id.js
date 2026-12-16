// Locate Interactivity.aria.author_id in Discord's GPUI fork.
//
// Hooks the closure inside Div::request_layout (0x149b06ce0, gpui.div_layout_closure
// in builds/2.0.101321.toml). Its first argument is the closure environment: the
// Style by value at +0, then &mut child_layout_ids at +0x278 and &mut self.children
// at +0x280. self.children is the last field of Div, so the Div and its
// InteractivityBox sit just below that pointer.
//
// For a sample of calls, the words in SLOTS below the children pointer are read
// as candidate pointers and followed one level, looking for a SharedString
// (Borrowed &str, or Owned Arc<str> with the text 16 bytes into the allocation)
// that names a kebab-case id. Ids we already know from the a11y tree are starred.
// The offset pair that keeps matching is the Interactivity pointer and author_id.
//
//     uv run --project tools/live tools/live/run.py tools/live/probes/find-author-id.js --seconds 30
//
// SLOTS holds only the answer for 2.0.101321. If nothing matches on a new build,
// try other slots a few at a time.

const exe = Process.getModuleByName("Discord.exe");
const B = ptr("0x140000000");
const at = (va) => exe.base.add(ptr(va).sub(B));
const toVa = (p) => p.sub(exe.base).add(B).toString();
const CLOSURE = at("0x149b06ce0");

const KNOWN = new Set([
  "rail-guild", "rail-folder", "sidebar-channel", "chat-composer", "user-panels",
  "user-panel-settings", "user-panel-mute", "user-panel-deafen", "user-panel-account",
  "win-close", "win-minimize", "win-maximize",
]);
// Scanning every slot below the children pointer stalled Discord's UI thread
// (thousands of guarded reads per call). The first run singled out this one.
const SLOTS = [0x38];
const INNER_SCAN = 0x600;
const ID = /^[a-z][a-z0-9]*(-[a-z0-9]+)+$/;

function readStr(p, len) {
  if (len < 3 || len > 64 || p.isNull()) return null;
  try {
    return p.readUtf8String(len);
  } catch (e) {
    return null;
  }
}

function idAt(base, off) {
  try {
    const p = base.add(off).readPointer();
    const len = base.add(off + 8).readU64().toNumber();
    for (const [s, arc] of [[readStr(p, len), false], [readStr(p.add(16), len), true]]) {
      if (s && ID.test(s)) return { s, arc };
    }
  } catch (e) {}
  return null;
}

const hits = {};
const callers = {};
let calls = 0;
let sampled = 0;
Interceptor.attach(CLOSURE, {
  onEnter(args) {
    calls++;
    const r = toVa(this.returnAddress);
    callers[r] = (callers[r] || 0) + 1;
    if (sampled >= 300 || calls % 20 !== 0) return;
    sampled++;
    let children;
    try {
      children = args[0].add(0x280).readPointer();
    } catch (e) {
      return;
    }
    for (const i of SLOTS) {
      let p;
      try {
        p = children.sub(i).readPointer();
      } catch (e) {
        continue;
      }
      if (p.compare(ptr(0x10000)) < 0) continue;
      for (let j = 0; j < INNER_SCAN; j += 8) {
        const m = idAt(p, j);
        if (!m) continue;
        const key = `[children-0x${i.toString(16)}]+0x${j.toString(16)} ${m.arc ? "Arc" : "&str"}`;
        const h = (hits[key] = hits[key] || { n: 0, ids: new Set() });
        h.n++;
        h.ids.add(KNOWN.has(m.s) ? `*${m.s}` : m.s);
      }
    }
  },
});

rpc.exports = {
  finish() {
    const top = Object.entries(callers).sort((a, b) => b[1] - a[1]).slice(0, 8)
      .map(([k, v]) => `  ${v}\t${k}`).join("\n");
    const lines = Object.entries(hits)
      .sort((a, b) => b[1].n - a[1].n)
      .slice(0, 30)
      .map(([k, h]) => `${h.n}\t${k}: ${[...h.ids].slice(0, 10).join(", ")}`);
    return `${calls} calls, ${sampled} sampled\ncallers:\n${top}\n` + lines.join("\n");
  },
};
send("probing; scroll the channel list and hover the user panel");
