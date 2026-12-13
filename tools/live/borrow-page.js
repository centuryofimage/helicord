// Experiment: what happens when a sidebar item resolves to another item's page?
//
// Clicking Phoenix makes the sidebar key lookup return Language & Time's page
// value (15). Watch which sidebar item stays highlighted and which body is
// drawn. This is the "borrow a page" plan from docs/settings.md, tested on an
// existing item before we add our own.

const LINK_BASE = ptr("0x140000000");
const exe = Process.getModuleByName("Discord.exe");
const at = (va) => exe.base.add(ptr(va).sub(LINK_BASE));

const BORROWER = "phoenix_sidebar_item";
const BORROWED_PAGE = 15;

function str(p, len) {
  try {
    return p.readUtf8String(len.toInt32());
  } catch (e) {
    return `<unreadable ${p}>`;
  }
}

// sidebar_key_to_page(key, len) -> u8 in al, 0xff when unknown
Interceptor.attach(at("0x148347113"), {
  onEnter(args) {
    this.key = str(args[0], args[1]);
  },
  onLeave(retval) {
    const page = retval.toUInt32() & 0xff;
    if (this.key === BORROWER) {
      retval.replace(ptr(BORROWED_PAGE));
      send(`sidebar_key_to_page ${this.key} -> ${page}, replaced with ${BORROWED_PAGE}`);
    } else {
      send(`sidebar_key_to_page ${this.key} -> ${page}`);
    }
  },
});

// Return addresses as link-time VAs, so they match the docs and rizin.
const toVa = (p) =>
  p.compare(exe.base) >= 0 && p.compare(exe.base.add(exe.size)) < 0 ? "0x" + p.sub(exe.base).add(LINK_BASE).toString(16) : p.toString();

Interceptor.attach(at("0x1402bda41"), {
  onEnter(args) {
    const stack = Thread.backtrace(this.context, Backtracer.ACCURATE).slice(0, 6).map(toVa).join(" < ");
    send(`set_page page=${args[1].toUInt32() & 0xff}  from ${stack}`);
  },
});

Interceptor.attach(at("0x1402be16a"), {
  onEnter(args) {
    send(`page_to_key -> ${str(args[1], args[2])}`);
  },
});

send("borrow-page loaded: close settings, reopen them, then click Phoenix, another item, Phoenix");
