"""Print Discord's settings tree below one node (docs/settings.md).

    python tools/settings-tree.py <Discord.exe> <node address>
    python tools/settings-tree.py Discord.exe 0x155ed0970

Per node: its address, kind, key, English label and translation key, then any
other non-zero fields by offset, since we don't know what they all mean.
"""

import struct
import sys

NODE_SIZE = 0xC8
# Each &str and slice is a pointer, then a length.
KEY, CHILDREN, TRANSLATION_KEY, LABEL, KIND = 0x40, 0x60, 0x70, 0x80, 0xC0
NAMED = {KIND} | {field + half for field in (KEY, CHILDREN, TRANSLATION_KEY, LABEL) for half in (0, 8)}
# Past these it isn't a node any more, just bytes that looked like one.
MAX_DEPTH, MAX_CHILDREN, MAX_TEXT = 6, 63, 500


class Image:
    """A PE file, read by link-time address."""

    def __init__(self, path):
        with open(path, "rb") as f:
            self.data = f.read()
        pe = self.unpack("<I", 0x3C)[0]
        section_count = self.unpack("<H", pe + 6)[0]
        optional_size = self.unpack("<H", pe + 20)[0]
        self.base = self.unpack("<Q", pe + 24 + 24)[0]
        table = pe + 24 + optional_size
        # VirtualSize, VirtualAddress, SizeOfRawData, PointerToRawData
        self.sections = [self.unpack("<IIII", table + i * 40 + 8) for i in range(section_count)]

    def unpack(self, fmt, offset):
        return struct.unpack_from(fmt, self.data, offset)

    def offset(self, va):
        rva = va - self.base
        for virtual_size, start, raw_size, raw in self.sections:
            if start <= rva < start + min(virtual_size, raw_size):
                return raw + rva - start
        return None

    def u64(self, va):
        offset = self.offset(va)
        if offset is None:
            sys.exit(f"{va:#x} isn't in the file")
        return self.unpack("<Q", offset)[0]

    def text(self, field):
        start, length = self.u64(field), self.u64(field + 8)
        if length == 0:
            return ""
        offset = self.offset(start)
        if offset is None or length > MAX_TEXT:
            return None
        return self.data[offset : offset + length].decode("utf-8", "replace")


def show(image, node, depth=0):
    others = []
    for field in range(0, NODE_SIZE, 8):
        value = image.u64(node + field)
        # 8 is Rust's pointer for an empty slice.
        if field not in NAMED and value not in (0, 8):
            others.append(f"+{field:#x}={value:#x}")
    print(
        f"{'  ' * depth}{node:#x} kind={image.u64(node + KIND)} {image.text(node + KEY)!r}"
        f" label={image.text(node + LABEL)!r} tkey={image.text(node + TRANSLATION_KEY)!r} {' '.join(others)}"
    )
    children, count = image.u64(node + CHILDREN), image.u64(node + CHILDREN + 8)
    if count <= MAX_CHILDREN and depth < MAX_DEPTH:
        for i in range(count):
            show(image, children + i * NODE_SIZE, depth + 1)


if len(sys.argv) != 3:
    sys.exit(__doc__)
show(Image(sys.argv[1]), int(sys.argv[2], 16))
