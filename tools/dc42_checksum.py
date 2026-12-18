#!/usr/bin/env python3
"""Verify or fix the header checksums of Disk Copy 4.2 (.dc42) images.

The core writes sectors and tags straight into the image without updating the
header, so a disk written by the Lisa no longer matches its stored checksums.
"""

import argparse
import struct
import sys
from pathlib import Path


HEADER = 0x54
TAG_SKIP = 12  # Disk Copy leaves the first sector's tag out of its sum.


def checksum(data):
    # Add each big-endian word, then rotate the 32-bit sum right once.
    total = 0
    for (word,) in struct.iter_unpack(">H", data):
        total = (total + word) & 0xffffffff
        total = (total >> 1) | ((total & 1) << 31)
    return total


def check(path, fix):
    image = path.read_bytes()
    if len(image) < HEADER:
        return f"{path}: too short for a DC42 header"
    data_size, tag_size, data_sum, tag_sum = struct.unpack(">4I", image[0x40:0x50])
    if image[0x52:0x54] != b"\x01\x00":
        return f"{path}: no 0x0100 magic at 0x52, not a DC42 image"
    if data_size % 2 or tag_size % 2:
        return f"{path}: odd data or tag size"
    if len(image) < HEADER + data_size + tag_size:
        return f"{path}: {len(image)} bytes, short of the declared {HEADER + data_size + tag_size}"

    tags = image[HEADER + data_size:HEADER + data_size + tag_size]
    new_data = checksum(image[HEADER:HEADER + data_size])
    new_tag = checksum(tags[TAG_SKIP:]) if tag_size else 0
    ok = (data_sum, tag_sum) == (new_data, new_tag)
    print(f"{path}")
    for name, old, new in (("data", data_sum, new_data), ("tag", tag_sum, new_tag)):
        state = "OK" if old == new else "MISMATCH"
        print(f"  {name:4} stored {old:08X} computed {new:08X}  {state}")
    if ok or not fix:
        return None if ok else "mismatch"

    with path.open("r+b") as f:
        f.seek(0x48)
        f.write(struct.pack(">2I", new_data, new_tag))
    print(f"  fixed: 0x48-0x4F now {new_data:08X} {new_tag:08X}")
    return None


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("images", type=Path, nargs="+", help=".dc42 files")
    parser.add_argument("--fix", action="store_true", help="rewrite wrong checksums in place")
    args = parser.parse_args()
    failed = False
    for path in args.images:
        error = check(path, args.fix)
        if error and error != "mismatch":
            print(error, file=sys.stderr)
        failed |= error is not None
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
