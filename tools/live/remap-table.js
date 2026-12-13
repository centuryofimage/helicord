// Experiment: feed the sidebar a modified copy of the sidebar key -> page table.
//
// The table (24-byte entries: &str key, page byte) has its begin and end baked
// into code, in the iterator constructor at 0x14834715d:
//     out.begin = table; out.end = table_end; out.flag = dl; ret
// Replacing that function lets us hand out a copy with extra or changed
// entries. Here phoenix_sidebar_item maps to Language & Time's page (15).
// Reopen settings after loading, since rows capture their page when built.

const LINK_BASE = ptr("0x140000000");
const exe = Process.getModuleByName("Discord.exe");
const at = (va) => exe.base.add(ptr(va).sub(LINK_BASE));
const toVa = (p) =>
  p.compare(exe.base) >= 0 && p.compare(exe.base.add(exe.size)) < 0
    ? "0x" + p.sub(exe.base).add(LINK_BASE).toString(16)
    : p.toString();

const TABLE = at("0x154d63270");
const TABLE_END = at("0x154d63510");
const ENTRY = 24;
const size = TABLE_END.sub(TABLE).toInt32();

const copy = Memory.alloc(size);
Memory.copy(copy, TABLE, size);
for (let off = 0; off < size; off += ENTRY) {
  const e = copy.add(off);
  const key = e.readPointer().readUtf8String(e.add(8).readU64().toNumber());
  if (key === "phoenix_sidebar_item") {
    e.add(16).writeU8(15);
    send(`copy: ${key} now maps to 15`);
  }
}

const seen = new Set();
Interceptor.replace(
  at("0x14834715d"),
  new NativeCallback(
    function (out, flag) {
      const caller = toVa(this.returnAddress);
      if (!seen.has(caller)) {
        seen.add(caller);
        send(`table iterator called from ${caller}`);
      }
      out.writePointer(copy);
      out.add(8).writePointer(copy.add(size));
      out.add(16).writeU8(flag & 0xff);
      return out;
    },
    "pointer",
    ["pointer", "uint32"],
  ),
);

Interceptor.attach(at("0x1402bda41"), {
  onEnter(args) {
    send(`set_page page=${args[1].toUInt32() & 0xff}`);
  },
});

Interceptor.attach(at("0x1402be16a"), {
  onEnter(args) {
    send(`page_to_key -> ${args[1].readUtf8String(args[2].toInt32())}`);
  },
});

send("remap-table loaded: close and reopen settings, click Phoenix, another item, Phoenix");
