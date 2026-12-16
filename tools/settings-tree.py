# Dump the settings node tree under a node: 200-byte records, key @+0x40, children @+0x60,
# translation key @+0x70, label @+0x80, kind @+0xc0. Other non-zero fields are printed raw.
import sys, struct
exe, root = sys.argv[1], int(sys.argv[2], 16)
data = open(exe, 'rb').read()
pe = struct.unpack_from('<I', data, 0x3c)[0]
nsec = struct.unpack_from('<H', data, pe + 6)[0]
optsz = struct.unpack_from('<H', data, pe + 20)[0]
base = struct.unpack_from('<Q', data, pe + 24 + 24)[0]
secs = [struct.unpack_from('<IIII', data, pe + 24 + optsz + i * 40 + 8) for i in range(nsec)]
def off(v):
    r = v - base
    for vs, va, rs, ro in secs:
        if va <= r < va + min(vs, rs): return ro + r - va
def q(v): return struct.unpack_from('<Q', data, off(v))[0]
def s(p, n):
    if n == 0: return ''
    o = off(p)
    if o is None or n > 500: return None
    b = data[o:o + n]
    return b.decode('utf-8', 'replace')
NAMED = {0x40, 0x48, 0x60, 0x68, 0x70, 0x78, 0x80, 0x88, 0xc0}
def show(rec, depth):
    pad = '  ' * depth
    key, label, tkey = s(q(rec+0x40), q(rec+0x48)), s(q(rec+0x80), q(rec+0x88)), s(q(rec+0x70), q(rec+0x78))
    extra = ' '.join(f"+{o:#x}={q(rec+o):#x}" for o in range(0, 0xc8, 8) if o not in NAMED and q(rec+o) not in (0, 8))
    print(f"{pad}{rec:#x} kind={q(rec+0xc0)} {key!r} label={label!r} tkey={tkey!r} {extra}")
    ptr, n = q(rec+0x60), q(rec+0x68)
    if n < 64 and depth < 6:
        for i in range(n): show(ptr + i * 0xc8, depth + 1)
show(root, 0)
