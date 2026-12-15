// Add a "Woycord <version>" line under Discord's version in the settings
// footer. Prototype for the core; build 2.0.101321 only.
//
//     run.py footer-version.js [--param text="Woycord 0.0.0"]
//
// The footer is built by 0x14644d1c0 (discord-desktop/src/nav/settings/user/
// footer.rs). Its version button holds a row Div with one text child per line,
// each made by the same four calls:
//
//   0x1463cf851(out 0x310, &SharedString)        text (leyline variant 0x18)
//   0x1499cce90(out 0x20, text, &Location)       into an element
//   0x1463cf89b(out, &f32, element)              wrapper div with spacing
//   0x149a432b0(out Div, row Div, child)         row.child(...)
//
// Line 2's .child() returns at 0x14644d75f with the new row Div at rbp+0xe40
// and the spacing value at rbp+0x1750. We stop there, make our line the same
// way and attach it to that Div in place.

const LINK_BASE = ptr("0x140000000");
const exe = Process.getModuleByName("Discord.exe");
const at = (va) => exe.base.add(ptr(va).sub(LINK_BASE));

const AFTER_LINE2 = at("0x14644d75f");
const LINE2_LOCATION = at("0x153cc2e60"); // footer.rs:142:40, reused for our line

const text = new NativeFunction(at("0x1463cf851"), "pointer", ["pointer", "pointer"], "win64");
const intoElement = new NativeFunction(at("0x1499cce90"), "pointer", ["pointer", "pointer", "pointer"], "win64");
const spaced = new NativeFunction(at("0x1463cf89b"), "pointer", ["pointer", "pointer", "pointer"], "win64");
const child = new NativeFunction(at("0x149a432b0"), "pointer", ["pointer", "pointer", "pointer"], "win64");

const DIV_SIZE = 0x88;
// Scratch for each step. Every call moves out of its input, so reusing these
// across frames is fine.
const ss = Memory.alloc(0x18);
const t1 = Memory.alloc(0x400);
const t2 = Memory.alloc(0x400);
const t3 = Memory.alloc(0x400);
const row = Memory.alloc(DIV_SIZE);

let label = "Woycord 0.0.0";
let added = 0;
let failed = null;

// The builder takes a Rust String {cap, ptr, len} by value, copies the text
// and drops the String. Capacity 0 makes the drop free nothing. (Writing a
// SharedString here was wrong: its tag byte read as capacity 24, and Rust
// freed our page. That went unnoticed under frida and crashed in the core.)
const VirtualAlloc = new NativeFunction(Process.getModuleByName("kernel32.dll").getExportByName("VirtualAlloc"), "pointer", ["pointer", "size_t", "uint32", "uint32"], "win64");
const page = VirtualAlloc(NULL, 0x1000, 0x3000, 0x04); // MEM_COMMIT|MEM_RESERVE, PAGE_READWRITE
let labelLen = 0;

function setLabel(s) {
  if (!/^[\x20-\x7e]{1,200}$/.test(s)) throw new Error("label: 1-200 ASCII characters");
  page.writeUtf8String(s);
  labelLen = s.length;
}

function writeStatic(p) {
  p.writeByteArray(new Array(0x18).fill(0));
  p.add(8).writePointer(page);
  p.add(16).writeU64(labelLen);
}

setLabel(label);

Interceptor.attach(AFTER_LINE2, {
  onEnter() {
    if (failed) return;
    try {
      const rbp = this.context.rbp;
      const div = rbp.add(0xe40);
      writeStatic(ss);
      text(t1, ss);
      intoElement(t2, t1, LINE2_LOCATION);
      spaced(t3, rbp.add(0x1750), t2);
      child(row, div, t3);
      Memory.copy(div, row, DIV_SIZE);
      if (added++ === 0) send(`footer-version: added the line (row Div at ${div})`);
    } catch (e) {
      failed = String(e);
      send(`footer-version: giving up: ${failed}`);
    }
  },
});

rpc.exports = {
  init(params) {
    if (params.text) {
      label = params.text;
      setLabel(label);
    }
    send(`footer-version: will add "${label}"; open settings (or close and reopen it)`);
  },
  finish() {
    return failed ? `failed: ${failed}` : `added the line ${added} times`;
  },
  dispose() {},
};
