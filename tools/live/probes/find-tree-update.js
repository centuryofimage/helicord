// Find which AccessKit function receives each frame's TreeUpdate, by checking
// every argument register of a few candidates for the TreeUpdate shape
// (AccessKit 0.25.2 with Phoenix's compiler, see lab/):
//
//   TreeUpdate (104 bytes): nodes Vec<(NodeId, Node)> at +0, tree at +24,
//                           tree_id at +80, focus NodeId at +96
//   Vec: cap, ptr, len.  (NodeId, Node): 136 bytes, field order unknown.
//   Node (128 bytes): values Vec<PropertyValue> +0, indices [u8; 87] +0x18,
//                     role u8 +0x7c.  PropertyValue: 40 bytes, tag u8 +0.
//
//     uv run --project tools/live tools/live/run.py tools/live/probes/find-tree-update.js --seconds 30
//
// CANDIDATES are the functions of adapter.rs and the consumer's tree.rs on
// 2.0.101321; list them again for another build with anchor-scan.

const LINK_BASE = ptr("0x140000000");
const exe = Process.getModuleByName("Discord.exe");
const at = (va) => exe.base.add(ptr(va).sub(LINK_BASE));

const CANDIDATES = [
  "0x14c071ecf", "0x14fad59b0", "0x14fad5a03", "0x14fad5a8f", "0x14fad82d2",
  "0x14fad9db8", "0x14fad9e82", "0x14c076d30", "0x14c077049", "0x14c077f71", "0x14d3cd6c0",
];
const ENTRY = 136;
const UNSET = 87;

function readable(p, n) {
  try {
    p.readByteArray(n);
    return true;
  } catch (e) {
    return false;
  }
}

// Does a 128-byte Node at p look right? indices are all < values.len or UNSET.
function looksLikeNode(p) {
  if (!readable(p, 128)) return false;
  const len = p.add(16).readU64().toNumber();
  if (len > 87) return false;
  const idx = new Uint8Array(p.add(0x18).readByteArray(87));
  let used = 0;
  for (const i of idx) {
    if (i === UNSET) continue;
    if (i >= len) return false;
    used++;
  }
  return used === len && p.add(0x7c).readU8() < 200;
}

function checkTreeUpdate(p) {
  if (!readable(p, 104)) return null;
  const cap = p.readU64().toNumber();
  const ptrv = p.add(8).readPointer();
  const len = p.add(16).readU64().toNumber();
  if (len === 0 || len > 100000 || cap < len || ptrv.isNull()) return null;
  // Try both tuple orders: NodeId first (node at +8) or Node first (id at +128).
  for (const [nodeOff, idOff] of [[8, 0], [0, 128]]) {
    if (looksLikeNode(ptrv.add(nodeOff)) && (len < 2 || looksLikeNode(ptrv.add(ENTRY + nodeOff))))
      return { len, nodeOff, idOff };
  }
  return null;
}

const found = new Set();
for (const va of CANDIDATES) {
  try {
    Interceptor.attach(at(va), {
      onEnter(args) {
        for (let i = 0; i < 4; i++) {
          const key = `${va} arg${i}`;
          if (found.has(key)) continue;
          let r = null;
          try {
            if (!args[i].isNull()) r = checkTreeUpdate(args[i]);
          } catch (e) {
            // not a pointer to readable memory
          }
          if (r) {
            found.add(key);
            send(`${va} arg${i}: TreeUpdate with ${r.len} nodes, node at entry+${r.nodeOff}, id at +${r.idOff}`);
          }
        }
      },
    });
  } catch (e) {
    send(`could not hook ${va}: ${e.message}`);
  }
}
send(`watching ${CANDIDATES.length} candidates; move the mouse over Discord or switch channels`);
