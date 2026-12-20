# Apple Lisa for MiSTer

This port adapts [Alex’s LisaFPGA](https://github.com/alexthecat123/LisaFPGA)
from the Artix-7 to the DE10-Nano's Cyclone V and integrates MiSTer video,
audio, storage, input and SDRAM. The original project documents the hardware.

The core models the 68000, 6504 and COP421, the 6522 VIAs, Z8530 SCC,
AM9512 FPU, MMU and video state machine.

## Development

See the [roadmap](ROADMAP.md), [hardware checklist](TESTING.md) and
[release test plan](RELEASE_TESTS.md). These working notes include earlier
builds and test results. The Sony 400K simulation verified track 0 and checked
data and tags on the first three tracks during initialization.

### Experimental fast boot for development

Run `python tools/fastboot.py local/fastboot` from the repo root with a new
output directory. It generates interleaved 16 KB H and 3A images and their
split CPU ROM files. To build a fast-boot core, copy the four generated
`.mem` files over the matching files in `rtl/` **in a separate project copy**
and compile that copy in Quartus. The CPU ROMs are embedded in the RBF.

Both revisions skip the full RAM pattern and address sweeps on cold and
warm starts, including extended passes. The ROM checksum, RAM sizing,
low-memory and screen checks, and I/O diagnostics still run. The skipped
tests normally leave the tested memory filled with `FF`. Its contents can
now vary or persist across resets. Use the stock build for diagnostics
and to reproduce guest issues. These images target the MiSTer SDRAM core
and have not been verified on hardware.

## Credits

- **[alexthecat123](https://github.com/alexthecat123/LisaFPGA)** — the entire
  Apple Lisa FPGA core, ROM handling, ProFile /
  [ESProFile](https://github.com/alexthecat123/ESProFile) emulation, and the
  original hardware design. This project would not exist without that work.
- **[fx68k](https://github.com/ijor/fx68k)** by Jorge Cwik — cycle‑accurate 68000.
- **T80** Z80 core (Daniel Wallner, MikeJ, Sorgelig and contributors) for the LisaDAC's Z80.
- The **[LisaDAC reproduction](https://github.com/warmech/lisa-lisadac)** project for the card's schematic and ROM dumps, and Daris A. Nevil for the original card.
- The **T400 / COP421** and **6502** cores, and the **6522**, **Z8530**, and
  **AM9512** implementations used by the Lisa core.
- The **[MiSTer](https://github.com/MiSTer-devel/Main_MiSTer)** project and its
  framework (`sys/`, hps_io, ascal scaler) by Sorgelig and contributors, plus
  Sorgelig's SDRAM controller.

## License

Follows the licensing of the upstream LisaFPGA project and the individual cores
it incorporates (see their repositories).
ROMs and disk images belong to their respective owners. The core embeds its
firmware. Supply your own operating system and application disks.
