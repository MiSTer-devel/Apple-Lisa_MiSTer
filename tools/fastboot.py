#!/usr/bin/env python3
"""Build experimental Lisa MiSTer CPU ROMs without the full RAM sweeps."""

import argparse
import hashlib
import struct
from pathlib import Path


RTL = Path(__file__).resolve().parents[1] / "rtl"
# Offset of the first BSR.S RUNTESTS and SHA-256 of the interleaved stock ROM.
ROMS = {
    "H": (0x0E3C, "e0669e45242ba8e71abd21ff6780c379327510ff96d1236041ba9b61edc1855c"),
    "3A": (0x0CDC, "f05f2a5dafcfdc6bd602d20d6dfad1b9c617207849f591499e4212e921ea60be"),
}


def checksum(image):
    # ROMTST adds each word, rotates left once, then adds LAST without rotating.
    total = 0
    for (word,) in struct.iter_unpack(">H", image[:-2]):
        total = (total + word) & 0xffff
        total = ((total << 1) & 0xffff) | (total >> 15)
    return (-total) & 0xffff


def patch(revision):
    offset, digest = ROMS[revision]
    image = bytearray(16384)
    for lane, name in enumerate(("HIGH", "LOW")):
        source = RTL / f"CPU_{name}_{revision}.mem"
        image[lane::2] = bytes.fromhex(source.read_text(encoding="ascii"))
    if hashlib.sha256(image).hexdigest() != digest:
        raise ValueError(f"Unrecognized {revision} CPU ROM")

    # Rev H boot source, MEMTST2. Cold starts take the first branch to
    # TST.B PARON, where warm starts already enter. Both then reach TSTDONE
    # with parity enabled, preserving the error check and NMI restoration.
    image[offset:offset + 2] = bytes.fromhex("6002")       # BRA.S PARON access
    image[offset + 10:offset + 12] = bytes.fromhex("6006")  # BRA.S TSTDONE
    image[-2:] = checksum(image).to_bytes(2, "big")
    return image


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path, help="new output directory")
    args = parser.parse_args()
    images = {revision: patch(revision) for revision in ROMS}
    args.output.mkdir(parents=True, exist_ok=False)
    for revision, image in images.items():
        binary = args.output / f"Lisa-{revision}-fastboot.bin"
        binary.write_bytes(image)
        for lane, name in enumerate(("HIGH", "LOW")):
            path = args.output / f"CPU_{name}_{revision}.mem"
            path.write_text("".join(f"{b:02X}\n" for b in image[lane::2]), encoding="ascii")
        print(f"{binary}  checksum word {image[-2:].hex().upper()}")


if __name__ == "__main__":
    main()
