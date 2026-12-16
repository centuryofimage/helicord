// The shape of everything plugins can see, without its contents: for each
// gateway event the JSON key paths and value types, and for each element id
// its tree path and whether it carries a number (ElementId::NamedInteger).
// Values are never printed: payloads hold other people's messages.
//
//   uv run --project tools/live tools/live/run.py tools/live/probes/shapes.js --spawn <Discord.exe>
//       [--param only=READY,VOICE_STATE_UPDATE] [--param max=3000000]
//
// Attach with --spawn to see READY. `max` skips the shape of larger payloads.

const exe = Process.getModuleByName("Discord.exe");
const at = (va) => exe.base.add(ptr(va).sub(ptr("0x140000000")));
const APPLY = at("0x14b514350"); // events.dispatch_apply
const CLOSURE = at("0x149b06ce0"); // gpui.div_layout_closure
const CHILDREN = 0x280, INTERACTIVITY = 0x38, AUTHOR_ID = 0xd0, ELEMENT_ID = 0x390;

const events = {};
const errors = {};
let only = null;
let max = 60000000;

// Ids and other map keys are collapsed, so a map has one entry.
const keyName = (k) => (/^\d+$/.test(k) ? "<id>" : k.length > 40 ? "<key>" : k);
function shape(v, path, out, depth) {
  if (depth > 6) return;
  if (Array.isArray(v)) {
    out[path + "[]"] = "array";
    for (const x of v.slice(0, 20)) shape(x, path + "[]", out, depth + 1);
  } else if (v && typeof v === "object") {
    for (const k of Object.keys(v)) shape(v[k], path + "." + keyName(k), out, depth + 1);
  } else if (!out[path] || out[path] === "null") {
    out[path] = v === null ? "null" : typeof v;
  }
}

function readShared(f) {
  const tag = f.readU8();
  let s;
  if (tag >= 1 && tag <= 23) s = f.add(1).readUtf8String(tag);
  else if (tag === 24 || tag === 25) {
    const len = f.add(16).readU64().toNumber();
    if (len === 0 || len > 128) return null;
    const p = f.add(8).readPointer();
    s = (tag === 25 ? p.add(16) : p).readUtf8String(len);
  } else return null;
  return /^[a-z][a-z0-9_-]*$/.test(s) ? s : null;
}

const ids = {};
const stack = [];
rpc.exports = {
  init(params) {
    if (params.only) only = new Set(params.only.split(","));
    if (params.max) max = Number(params.max);
    Interceptor.attach(APPLY, {
      onEnter(args) {
        const n = args[1].add(0x10).readU64().toNumber(); // a batch
        for (let i = 0; i < n && i < 256; i++) try {
          const ev = args[1].add(8).readPointer().add(i * 0xb0);
          const name = ev.add(0x18).readPointer().readUtf8String(ev.add(0x20).readU64().toNumber());
          const len = ev.add(0x40).readU64().toNumber();
          const e = (events[name] = events[name] || { n: 0, bytes: 0, threads: {}, keys: {} });
          e.n++;
          e.bytes = Math.max(e.bytes, len);
          e.threads[Process.getCurrentThreadId()] = 1;
          if (e.n > 8 || len > max || (only && !only.has(name))) continue;
          shape(JSON.parse(ev.add(0x38).readPointer().readUtf8String(len)), "", e.keys, 0);
        } catch (err) { errors[String(err).slice(0, 80)] = 1; }
      },
    });
    Interceptor.attach(CLOSURE, {
      onEnter(args) {
        let id = null;
        try {
          const inter = args[0].add(CHILDREN).readPointer().sub(INTERACTIVITY).readPointer();
          const author = readShared(inter.add(AUTHOR_ID));
          const e = inter.add(ELEMENT_ID);
          const tag = e.readU8();
          const own = readShared(e.add(8)) || readShared(e.add(0x10));
          if (author || own) {
            id = (author || own).replace(/\d{6,}/g, "<id>");
            const n = e.add(8).readU64();
            const parent = stack.filter(Boolean).slice(-2).join(" / ");
            const key = `${parent} / ${id}  author=${author ? 1 : 0} element=${own ? own.replace(/\d{6,}/g, "<id>") : "-"} tag=${tag} num=${n.compare(uint64("1000000000000000")) > 0 && n.compare(uint64("0x1fffffffffffffff")) < 0 ? "snowflake" : "-"}`;
            ids[key] = (ids[key] || 0) + 1;
          }
        } catch (err) {}
        stack.push(id);
      },
      onLeave() { stack.pop(); },
    });
  },
  finish() {
    const ev = Object.entries(events).sort().map(([k, e]) =>
      `== ${k} x${e.n} max ${e.bytes}b threads ${Object.keys(e.threads).length}\n` +
      Object.entries(e.keys).map(([p, t]) => `  ${p}: ${t}`).join("\n"));
    return `errors ${Object.keys(errors).join(' | ')}\nui thread ${Process.enumerateThreads()[0].id}\n` + ev.join("\n") + "\n\n== ids\n" +
      Object.entries(ids).sort((a, b) => b[1] - a[1]).map(([k, v]) => `${v}\t${k}`).join("\n");
  },
};
