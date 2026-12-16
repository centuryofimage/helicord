// Find Divs by author_id as GPUI lays them out, and add children to them. The
// core does this itself now (core/watch.zig); this is for trying a place out, or
// for checking the method on a new build before the core runs there.
//
//     uv run --project tools/live tools/live/run.py tools/live/probes/dom-watch.js --param dump=settings-footer-version
//         print the Div subtree under that id once (ids, depth, child counts)
//     uv run --project tools/live tools/live/run.py tools/live/probes/dom-watch.js --param "append=#settings-footer-version > 0" --param "text=Helicord 0.0.0"
//         add a text child to every Div the selector matches, every frame
//
// Selectors: `#id` is the Div with that author_id; `#id > N` is its Nth Div
// child (0-based). Only Divs pass through the hooked closure, so N counts Divs,
// not text or other elements.
//
// How (build 2.0.101321):
// - gpui.div_layout_closure 0x149b06ce0 runs once per Div per layout, with
//   &mut Div.children at env+0x280. It lays the children out itself, so a
//   child's call is nested inside its parent's: a stack pushed in onEnter and
//   popped in onLeave gives each Div's ancestry. Children aren't touched yet on
//   entry, so anything pushed there is laid out, painted and hit-tested.
// - author_id: Interactivity pointer 0x38 below &children, id at +0xd0
//   (SharedString). About 15% of calls hold something else there, so ids are
//   only accepted when they look like ids.
// - push: 0x149d664c0(&mut SmallVec<[AnyElement; 2]>, &AnyElement), the tail
//   of Div's ParentElement::extend (0x149d62b30 adds 0x40 and jumps there).
// - our element: 0x1463cf851 text (a Rust String with capacity 0), 0x1499cce90 into an
//   AnyElement, the same calls the footer uses for its version lines.

const LINK_BASE = ptr("0x140000000");
const exe = Process.getModuleByName("Discord.exe");
const at = (va) => exe.base.add(ptr(va).sub(LINK_BASE));
const toVa = (p) => "0x" + p.sub(exe.base).add(LINK_BASE).toString(16);

const CLOSURE = at("0x149b06ce0");
const CHILDREN = 0x280;
const INTERACTIVITY = 0x38;
const AUTHOR_ID = 0xd0;

const pushChild = new NativeFunction(at("0x149d664c0"), "void", ["pointer", "pointer"], "win64");
const text = new NativeFunction(at("0x1463cf851"), "pointer", ["pointer", "pointer"], "win64");
const intoAny = new NativeFunction(at("0x1499cce90"), "pointer", ["pointer", "pointer", "pointer"], "win64");
const LOCATION = at("0x153cc2e60"); // any &'static Location will do (footer.rs:142:40)
// The text builder takes a Rust String {cap, ptr, len}, copies it and drops it.
// Capacity 0 makes that drop free nothing (docs/ui-components.md, String).
const VirtualAlloc = new NativeFunction(Process.getModuleByName("kernel32.dll").getExportByName("VirtualAlloc"), "pointer", ["pointer", "size_t", "uint32", "uint32"], "win64");
const page = VirtualAlloc(NULL, 0x1000, 0x3000, 0x04);
const ss = Memory.alloc(0x18);
const t1 = Memory.alloc(0x400);
const any = Memory.alloc(0x40);

// SharedString (SmolStr) at f: 1..=23 inline, 24 static, 25 Arc<str>.
function readShared(f) {
  const tag = f.readU8();
  let str;
  if (tag >= 1 && tag <= 23) str = f.add(1).readUtf8String(tag);
  else if (tag === 24 || tag === 25) {
    const len = f.add(16).readU64().toNumber();
    if (len === 0 || len > 128) return null;
    const p = f.add(8).readPointer();
    str = (tag === 25 ? p.add(16) : p).readUtf8String(len);
  } else return null;
  return /^[a-z][a-z0-9_-]*$/.test(str) ? str : null;
}

// The Div's id: aria author_id if set, else the string in its element_id
// (Interactivity +0x390, ElementId: tag byte, then the SharedString at +8 for
// Name or +0x10 for NamedInteger/NamedChild; layouts from lab/gpui-ref).
// Leyline components like Button set only the element_id.
const ELEMENT_ID = 0x390;
function readId(env) {
  try {
    const inter = env.add(CHILDREN).readPointer().sub(INTERACTIVITY).readPointer();
    return readShared(inter.add(AUTHOR_ID)) ?? readShared(inter.add(ELEMENT_ID + 8)) ?? readShared(inter.add(ELEMENT_ID + 0x10));
  } catch (e) {
    return null;
  }
}

// Each frame on the stack: { id, divChildren } where divChildren counts the
// Div children laid out so far (the index the next child gets).
const stack = [];
let mode = null;
let dumpId = null;
let dumpLines = null; // collecting while inside the dumped subtree
let dumpDepth = -1;
let dumped = null;
let selector = null; // { id, child: number | null }
let added = 0;
let failed = null;

function parseSelector(s) {
  const m = /^#([a-z0-9_-]+)(?:\s*>\s*(\d+))?$/.exec(s.trim());
  if (!m) throw new Error(`selector "${s}": use #id or #id > N`);
  return { id: m[1], child: m[2] === undefined ? null : parseInt(m[2], 10) };
}

function matches(id, parent, index) {
  if (selector.child === null) return id === selector.id;
  return parent !== undefined && parent.id === selector.id && index === selector.child;
}

function append(env) {
  const s = ss;
  s.writeByteArray(new Array(0x18).fill(0));
  s.add(8).writePointer(page);
  s.add(16).writeU64(labelLen);
  text(t1, s);
  intoAny(any, t1, LOCATION);
  pushChild(env.add(CHILDREN).readPointer(), any);
}

let labelLen = 0;
function setLabel(s) {
  if (!/^[\x20-\x7e]{1,200}$/.test(s)) throw new Error("text: 1-200 ASCII characters");
  page.writeUtf8String(s);
  labelLen = s.length;
}

Interceptor.attach(CLOSURE, {
  onEnter(args) {
    const env = args[0];
    const id = readId(env);
    const parent = stack[stack.length - 1];
    const index = parent ? parent.divChildren++ : 0;
    stack.push({ id, divChildren: 0 });
    this.pushed = true;

    if (mode === "dump") {
      if (dumpLines === null && dumped === null && id === dumpId) {
        dumpLines = [];
        dumpDepth = stack.length;
      }
      if (dumpLines !== null) {
        const n = env.add(CHILDREN).readPointer();
        dumpLines.push(`${"  ".repeat(stack.length - dumpDepth)}[${index}] ${id ? "#" + id : "div"}  (children vec ${n})`);
      }
    } else if (mode === "append" && !failed && matches(id, parent, index)) {
      try {
        append(env);
        if (added++ === 0) send(`dom-watch: appended to a match (parent #${parent ? parent.id : "-"}, index ${index})`);
      } catch (e) {
        failed = String(e);
        send(`dom-watch: giving up: ${failed}`);
      }
    }
  },
  onLeave() {
    if (!this.pushed) return;
    stack.pop();
    if (dumpLines !== null && stack.length < dumpDepth) {
      dumped = dumpLines.join("\n");
      dumpLines = null;
      send("dom-watch: subtree captured\n" + dumped);
    }
  },
});

rpc.exports = {
  init(params) {
    if (params.dump) {
      mode = "dump";
      dumpId = params.dump;
      send(`dom-watch: waiting for #${dumpId}`);
    } else if (params.append) {
      mode = "append";
      selector = parseSelector(params.append);
      setLabel(params.text ?? "Helicord 0.0.0");
      send(`dom-watch: appending to ${params.append}`);
    } else {
      send("dom-watch: pass --param dump=<id> or --param append=<selector>");
    }
  },
  finish() {
    if (mode === "dump") return dumped ?? "the id never came up";
    return failed ? `failed: ${failed}` : `appended ${added} times`;
  },
};
