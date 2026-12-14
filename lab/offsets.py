"""Field offsets from -Zprint-type-sizes output.

    uv run --no-project python lab/offsets.py <types.txt> <type> [field.path]

print-type-size lists fields in memory order with their sizes and padding, but
no offsets. This adds them up. With a dotted path such as `aria.author_id`, it
follows each field's type (looked up by the `field` names of the next type
down) and prints the total offset. Variants of enums aren't followed.
"""

import re
import sys

HEAD = re.compile(r"^print-type-size type: `(.+)`: (\d+) bytes, alignment: (\d+) bytes")
FIELD = re.compile(r"^print-type-size\s+field `\.([^`]+)`: (\d+) bytes(?:, alignment: (\d+) bytes)?")
PAD = re.compile(r"^print-type-size\s+padding: (\d+) bytes")
VARIANT = re.compile(r"^print-type-size\s+variant ")


def load(path: str) -> dict[str, list[tuple[str, int, int]]]:
    """type -> [(field, offset, size)] for structs (enums are skipped)."""
    types: dict[str, list[tuple[str, int, int]]] = {}
    cur, off, is_enum = None, 0, False
    with open(path, encoding="utf-8", errors="replace") as f:
        for line in f:
            if m := HEAD.match(line):
                cur, off, is_enum = m.group(1), 0, False
                types.setdefault(cur, [])
            elif cur is None:
                continue
            elif VARIANT.match(line) or "discriminant" in line:
                is_enum = True
            elif is_enum:
                continue
            elif m := PAD.match(line):
                off += int(m.group(1))
            elif m := FIELD.match(line):
                size = int(m.group(2))
                align = int(m.group(3) or 1)
                off = (off + align - 1) // align * align
                types[cur].append((m.group(1), off, size))
                off += size
    return types


def find_type(types, name: str) -> str:
    if name in types:
        return name
    hits = [t for t in types if t.endswith("::" + name) or t == name]
    if len(hits) != 1:
        sys.exit(f"{name}: {len(hits)} matches {hits[:5]}")
    return hits[0]


def main() -> None:
    path, tname = sys.argv[1], sys.argv[2]
    types = load(path)
    t = find_type(types, tname)
    if len(sys.argv) < 4:
        for field, off, size in types[t]:
            print(f"+0x{off:03x}  {size:5d}  {field}")
        return
    # Follow a dotted path: find, for each step, a type with the next field.
    total, cur = 0, t
    steps = sys.argv[3].split(".")
    for i, step in enumerate(steps):
        entry = next((f for f in types[cur] if f[0] == step), None)
        if entry is None:
            sys.exit(f"{cur} has no field {step}")
        total += entry[1]
        print(f"{cur}.{step} at +0x{entry[1]:x} ({entry[2]} bytes), total +0x{total:x}")
        if i + 1 < len(steps):
            nxt = steps[i + 1]
            cands = [k for k, v in types.items() if any(f[0] == nxt for f in v) and sum(f[2] for f in v) <= entry[2]
                     and max((f[1] + f[2] for f in v), default=0) <= entry[2]]
            # Prefer a type whose size equals the field's size.
            exact = [k for k in cands if max((f[1] + f[2] for f in types[k]), default=0) <= entry[2]]
            if not exact:
                sys.exit(f"no type of size {entry[2]} has field {nxt}")
            if len(exact) > 1:
                print(f"  (ambiguous: {exact[:4]}, using first)")
            cur = exact[0]


if __name__ == "__main__":
    main()
