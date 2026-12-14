// Prototype: a Woycord settings page built from Discord's own components.
//
// Claims the hidden Poggermode page (13) as a sidebar row after Phoenix (same as
// claim-page.js), then replaces its renderer with one that builds:
//
//   div().flex().flex_col().gap(..)
//     .child(heading "Woycord")
//     .child(description text)
//     .child(card(title_row("Plugins", "...", Button "Reload")))
//
// using the builders the Phoenix page uses (system_page.rs). Addresses and what
// each call does are in docs/ui-components.md. Undone on unload.
//
//   uv run --project tools/live tools/live/run.py tools/live/woy-page.js --seconds 120

const exe = Process.getModuleByName("Discord.exe");
const at = (va) => exe.base.add(ptr(va).sub(ptr("0x140000000")));
const fn = (va, ret, args) => new NativeFunction(at(va), ret, args, "win64");
const P = "pointer";

// --- claim page 13 ------------------------------------------------------------
const CLAIMED = 13;
const SLICE = at("0x15163ad60").add(0x30); // Experience section, &[Page]
const origPtr = SLICE.readPointer();
const origLen = SLICE.add(8).readU64();
const orig = Array.from(new Uint8Array(origPtr.readByteArray(origLen.toNumber())));
const pages = [...orig.filter((p) => p !== CLAIMED), CLAIMED];
const pageArr = Memory.alloc(pages.length);
pageArr.writeByteArray(pages);
Memory.protect(SLICE, 16, "rw-");
SLICE.writePointer(pageArr);
SLICE.add(8).writeU64(pages.length);

Interceptor.attach(at("0x14037cef8"), {
  onEnter(args) {
    this.page = args[1].readU8();
  },
  onLeave(retval) {
    if (this.page === CLAIMED) retval.replace(ptr(1));
  },
});

// --- Discord's builders -------------------------------------------------------
const div = fn("0x149df0510", P, [P, P]); // (out Div, &Location)
const flex = fn("0x149e16740", P, [P, P]); // (out, Div)
const flexCol = fn("0x149e16ae0", P, [P, P]);
const spacing = fn("0x14d90866c", "float", ["uint8"]); // design token -> px
const gap = fn("0x1494dd3f0", P, [P, P, "float"]);
const heading = fn("0x1476079bb", P, [P, P]); // (out Text, &SharedString)
const description = fn("0x14d510af4", P, [P, P]);
const childText = fn("0x1494de1a0", P, [P, P, P]); // (out Div, Div, Text)
const childDiv = fn("0x149d6a570", P, [P, P, P]); // (out Div, Div, Div)
const buttonNew = fn("0x1484898bf", "void", [P, P, "uint64", P]); // (out, id ptr, id len, &label)
const titleRow = fn("0x1403217f5", P, [P, P, P, P]); // (out Div, &title, &subtitle, Button)
const card = fn("0x1402555c1", P, [P, P]); // (out Div, Div)
const intoAny = fn("0x149cd5020", P, [P, P]); // (out AnyElement, Div)
const emptyElement = fn("0x148799e70", "void", [P]);
const LOCATION = at("0x151643120"); // a #[track_caller] Location from system_page.rs

const DIV = 0x88;
const TEXT = 0x800; // description writes 0x310; heading goes through 0x149810f30, size unmeasured
const BUTTON = 0x330;

// Static SmolStr: tag 24, &'static str at +8. The text lives for the session.
const keep = [];
function sharedString(s) {
  if (!/^[\x20-\x7e]*$/.test(s)) throw new Error("sharedString: ASCII only for now");
  const text = Memory.allocUtf8String(s);
  const len = s.length;
  const ss = Memory.alloc(24);
  ss.writeU8(24);
  ss.add(8).writePointer(text);
  ss.add(16).writeU64(len);
  keep.push(text, ss);
  return { ss, text, len };
}

const S = {
  title: sharedString("Woycord"),
  about: sharedString("Plugins and tweaks for Discord Phoenix. This page is drawn with Discord's own components."),
  rowTitle: sharedString("Plugins"),
  rowSub: sharedString("Nothing is loaded yet. Plugins will show up here."),
  button: sharedString("Reload"),
  buttonId: sharedString("woycord-reload"),
};

// Builders take their inputs by value (a pointer to a copy we never touch again)
// and write the result to `out`, so each step gets a fresh buffer.
function step(size, f, ...args) {
  const out = Memory.alloc(size);
  f(out, ...args);
  return out;
}

let renders = 0;
let lastError = null;
function render(out) {
  let d = step(DIV, div, LOCATION);
  d = step(DIV, flex, d);
  d = step(DIV, flexCol, d);
  d = step(DIV, gap, d, spacing(8));
  d = step(DIV, childText, d, step(TEXT, heading, S.title.ss));
  d = step(DIV, childText, d, step(TEXT, description, S.about.ss));

  const btn = Memory.alloc(BUTTON);
  buttonNew(btn, S.buttonId.text, S.buttonId.len, S.button.ss);
  const row = step(DIV, titleRow, S.rowTitle.ss, S.rowSub.ss, btn);
  d = step(DIV, childDiv, d, step(DIV, card, row));

  intoAny(out, d);
}

// Sidebar label: page -> SharedString, one match arm per page, each a translation
// lookup with an English fallback ("Party Mode" / POGGERMODE for 13).
const LABEL = at("0x1483260a5");
const labelOrig = new NativeFunction(LABEL, P, [P, "uint8"], "win64");
let labelCalls = 0;
Interceptor.replace(
  LABEL,
  new NativeCallback(
    (out, page) => {
      if ((page & 0xff) !== CLAIMED) return labelOrig(out, page);
      labelCalls++;
      Memory.copy(out, S.title.ss, 24);
      return out;
    },
    P,
    [P, "uint8"],
    "win64",
  ),
);

const RENDERER = at("0x1403217a0"); // page 13's renderer (a jmp to the real one)
Interceptor.replace(
  RENDERER,
  new NativeCallback(
    (out, a1, a2, a3) => {
      renders++;
      try {
        render(out);
      } catch (e) {
        lastError = String(e);
        emptyElement(out);
      }
      return out;
    },
    P,
    [P, P, P, P],
    "win64",
  ),
);

rpc.exports = {
  finish() {
    return `${renders} renders, ${labelCalls} label calls${lastError ? `, last error: ${lastError}` : ""}`;
  },
  dispose() {
    Interceptor.revert(RENDERER);
    Interceptor.revert(LABEL);
    SLICE.writePointer(origPtr);
    SLICE.add(8).writeU64(origLen);
    Memory.protect(SLICE, 16, "r--");
  },
};

send("woy-page loaded: open settings, click the row after Phoenix");
