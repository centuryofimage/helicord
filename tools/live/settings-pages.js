// Log the settings page enum as it changes (docs/settings.md, build 2.0.101321).
//
// Open user settings and click through the sidebar. For each click this shows
// the panel key Discord looks up, the page value it gets back, the value the
// setter stores, and the key Discord reports back for the page.

const LINK_BASE = ptr("0x140000000");
const exe = Process.getModuleByName("Discord.exe");
const at = (va) => exe.base.add(ptr(va).sub(LINK_BASE));

// Repeated identical lines are folded, since some of these run every frame.
let last = "";
let repeats = 0;
function log(line) {
  if (line === last) {
    repeats++;
    return;
  }
  if (repeats) send(`  (x${repeats + 1})`);
  last = line;
  repeats = 0;
  send(line);
}

function str(p, len) {
  try {
    return p.readUtf8String(len.toInt32());
  } catch (e) {
    return `<unreadable ${p}>`;
  }
}

// key_to_page(out, state, key, len, cx)
Interceptor.attach(at("0x1402bf805"), {
  onEnter(args) {
    this.out = args[0];
    this.key = str(args[2], args[3]);
  },
  onLeave() {
    const page = this.out.readU8();
    const tag = this.out.add(8).readS64();
    log(`key_to_page ${this.key} -> page ${page} (out+8 = ${tag})`);
  },
});

// set_page(state, page, ...)
Interceptor.attach(at("0x1402bda41"), {
  onEnter(args) {
    log(`set_page state=${args[0]} page=${args[1].toUInt32() & 0xff}`);
  },
});

// Called from page_to_key with the panel key of the current page.
Interceptor.attach(at("0x1402be16a"), {
  onEnter(args) {
    log(`page_to_key -> ${str(args[1], args[2])}`);
  },
});

send(`Discord.exe at ${exe.base}, hooks installed`);
