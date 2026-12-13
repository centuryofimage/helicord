// Find where a sidebar row keeps its page value.
//
// The row click closure (code at 0x1400f7910) reads the page as
// byte [[[rcx]]] and passes it to set_page. Dump the memory around that byte
// and point out anything in it that points into Discord.exe (keys, nodes).

const LINK_BASE = ptr("0x140000000");
const exe = Process.getModuleByName("Discord.exe");
const at = (va) => exe.base.add(ptr(va).sub(LINK_BASE));
const inExe = (p) => p.compare(exe.base) >= 0 && p.compare(exe.base.add(exe.size)) < 0;
const toVa = (p) => "0x" + p.sub(exe.base).add(LINK_BASE).toString(16);

function describe(p) {
  if (!inExe(p)) return "";
  // A &str record or a tree node key: try to show text at the target.
  try {
    const s = p.readUtf8String(48).replace(/[^\x20-\x7e].*$/s, "");
    if (s.length >= 4) return ` -> ${toVa(p)} "${s}"`;
  } catch (e) {}
  return ` -> ${toVa(p)}`;
}

function dump(base, from, to) {
  const lines = [];
  for (let off = from; off < to; off += 8) {
    const q = base.add(off).readPointer();
    lines.push(`  ${off >= 0 ? "+" : "-"}0x${Math.abs(off).toString(16).padStart(2, "0")}  ${q}${describe(q)}`);
  }
  return lines.join("\n");
}

Interceptor.attach(at("0x1400f7910"), {
  onEnter(args) {
    try {
      const env = args[0];
      const pagePtr = env.readPointer().readPointer();
      send(`click: env=${env} page byte at ${pagePtr} = ${pagePtr.readU8()}`);
      send(dump(pagePtr, -0x80, 0x80));
    } catch (e) {
      send(`click: could not read env: ${e}`);
    }
  },
});

send("sidebar-row loaded: open settings and click two different sidebar items");
