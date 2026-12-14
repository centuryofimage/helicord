// List the author ids of divs as they are laid out.
//
// Hooks the closure inside Div::request_layout (gpui.div_layout_closure). From its
// environment: &mut Div.children at +0x280; the InteractivityBox's pointer sits
// 0x38 below that; Interactivity.aria.author_id is an Option<SharedString> at +0xd0.
// SharedString is a SmolStr, keyed by its first byte (lab/probe smol_* functions):
// 0..=23 inline length with the text right after, 24 Static (&str at +8),
// 25 Heap (Arc<str> at +8, text 16 bytes in), 0xff None.
// Only three reads per call, so this is safe to leave running.
//
//   uv run --project tools/live tools/live/run.py tools/live/div-ids.js --seconds 30

const exe = Process.getModuleByName("Discord.exe");
const at = (va) => exe.base.add(ptr(va).sub(ptr("0x140000000")));
const CLOSURE = at("0x149b06ce0");
const CHILDREN = 0x280;
const INTERACTIVITY = 0x38;
const AUTHOR_ID = 0xd0;

const seen = {};
const tags = {};
let calls = 0;
Interceptor.attach(CLOSURE, {
  onEnter(args) {
    calls++;
    try {
      const inter = args[0].add(CHILDREN).readPointer().sub(INTERACTIVITY).readPointer();
      const f = inter.add(AUTHOR_ID);
      const tag = f.readU8();
      const kind = tag <= 23 ? "inline" : tag === 24 ? "static" : tag === 25 ? "heap" : tag === 0xff ? "none" : `?${tag}`;
      tags[kind] = (tags[kind] || 0) + 1;
      let s;
      if (tag <= 23) {
        if (tag === 0) return;
        s = f.add(1).readUtf8String(tag);
      } else if (tag === 24 || tag === 25) {
        const len = f.add(16).readU64().toNumber();
        if (len === 0 || len > 128) return;
        const p = f.add(8).readPointer();
        s = (tag === 25 ? p.add(16) : p).readUtf8String(len);
      } else {
        return;
      }
      // Some calls hold something other than an Interactivity in that slot (about
      // 15% decode to nonsense), so keep only plausible ids.
      if (!/^[a-z][a-z0-9_-]*$/.test(s)) {
        tags.junk = (tags.junk || 0) + 1;
        return;
      }
      // Message and channel ids differ per row; group them.
      const key = s.replace(/\d{6,}/g, "<id>");
      seen[key] = (seen[key] || 0) + 1;
    } catch (e) {}
  },
});

rpc.exports = {
  finish() {
    const ids = Object.entries(seen).sort((a, b) => b[1] - a[1]).map(([k, v]) => `${v}\t${k}`);
    return `${calls} divs, tags ${JSON.stringify(tags)}\n` + ids.join("\n");
  },
};
send("watching div author ids");
