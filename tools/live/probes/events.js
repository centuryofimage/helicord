// Log gateway events as Phoenix applies them: the Flux-style action stream.
//
//   uv run --project tools/live tools/live/run.py tools/live/probes/events.js
//       [--param only=MESSAGE_CREATE,TYPING_START] [--param payload=200]
//
// Every dispatched event passes through dispatch_apply (builds/2.0.101321.toml)
// before Discord's reducers and observers run. Its second argument is a batch,
// a Vec (cap, ptr at +0x08, len at +0x10) of 0xb0-byte event records:
//   +0x08 u64     gateway sequence number
//   +0x10 String  event name (cap, ptr, len)
//   +0x38 ptr, +0x40 len  raw JSON payload
// `payload=N` prints the first N bytes of each payload. Payloads hold other
// people's messages; keep them out of logs you share.

const exe = Process.getModuleByName("Discord.exe");
const at = (va) => exe.base.add(ptr(va).sub(ptr("0x140000000")));
const APPLY = at("0x14b514350");

let only = null;
let payloadBytes = 0;
const counts = {};

function readEvent(arg1, i) {
  const ev = arg1.add(8).readPointer().add(i * 0xb0);
  const name = ev.add(0x18).readPointer().readUtf8String(ev.add(0x20).readU64().toNumber());
  const seq = ev.add(0x08).readU64();
  const len = ev.add(0x40).readU64().toNumber();
  return { name, seq, ptr: ev.add(0x38).readPointer(), len };
}

rpc.exports = {
  init(params) {
    if (params.only) only = new Set(params.only.split(","));
    payloadBytes = Number(params.payload || 0);
    Interceptor.attach(APPLY, {
      onEnter(args) {
        const batch = args[1].add(0x10).readU64().toNumber();
        for (let i = 0; i < batch; i++) {
          let e;
          try {
            e = readEvent(args[1], i);
          } catch (err) {
            continue;
          }
          counts[e.name] = (counts[e.name] || 0) + 1;
          if (only && !only.has(e.name)) continue;
          let line = `${e.seq} ${e.name} ${e.len}b`;
          if (payloadBytes && e.len) line += `  ${e.ptr.readUtf8String(Math.min(e.len, payloadBytes))}`;
          send(line);
        }
      },
    });
  },
  finish() {
    const sorted = Object.entries(counts).sort((a, b) => b[1] - a[1]);
    return `counts: ${sorted.map(([k, v]) => `${k} ${v}`).join(", ")}`;
  },
};
