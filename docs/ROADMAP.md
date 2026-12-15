# Lisa and Macintosh XL upgrades

Consider every capability of the original Lisa and Macintosh XL hardware
for the roadmap, even when implementation is a low priority.

Keep the standard Lisa configuration available for Office System, Workshop
and XENIX. Make each expansion optional and test the stock path after each
change. The Macintosh XL goal is a reproducible MacWorks Plus II Pro boot
into System 7.5.5 with 4 MB, working storage and persistent PRAM. Record the
ROM revisions, MacWorks build, disk image layout, CPU speed and enabled
cards for each successful configuration.

## 1. MacPhail RAM expansion

**RTL implemented, awaiting Quartus and hardware verification.** The design
follows James MacPhail's *Experimental 4Mb X/Lisas* CPU and RAM board notes
of June 5, 1989. The [Lisa FAQ](https://lisafaq.sunder.net/lisafaq-sw-mw-plus2_about.html)
describes 4 MB with two modified boards under MacWorks Plus II.

The MMU still generates A9–A20. MacWorks relies on a linear mapping in the
low 4 MB. On CPU cycles the expansion takes A21 from the processor and
forces it high when CPU A22 is set, including the Macintosh ROM mapping.
Video uses bit 6 of the video page latch. DMA stays in the lower 2 MB.
The two logical boards share one SDRAM interface using row bit 12 for A21.
The 3.875 MB setting suppresses accesses from `$3E0000` through `$3FFFFF`.

| CPU ROM | XL RAM | First check |
| --- | --- | --- |
| H | Any | Verify all four standard sizes in diagnostics and boot Office System with 2 MB. |
| 3A | Off | Verify the existing 2 MB MacWorks baseline at 608×431. |
| 3A | 3.875 MB | Try MacWorks Plus 1.0.15. Check the last usable page and the 128 KiB hole. |
| 3A | 4 MB | Test Plus 1.0.18 and 1.1h separately. Record whether each uses the last 128 KiB without video corruption. Repeat with Plus II when available. |

The 1989 notes describe a conflict through 1.0.15. The first Plus release
that resolves it is unknown. Keep both capacities selectable.

1. Run both modes of [tb_xl_ram](../tests/tb_xl_ram.sv) and the SDRAM
   [video timing test](../tests/tb_video.sv) using their header commands.
2. Check Quartus setup and hold across corners, especially the paths to
   SDRAM address and command pins. Start hardware checks at 1×.
3. Use Apply & Reset, allow the full cold memory test to finish, and check detected capacity. Use a diagnostic to write distinct patterns 2 MB apart, verify both, and check video pages in both banks. Avoid writing live system or framebuffer memory during guest tests.
4. Exercise scrolling and disk I/O, then repeat at higher speeds including
   experimental 4×. Return to H ROM and confirm that stock memory returns.

## 2. Sun 800K floppy drive

**RTL implemented, awaiting Quartus and hardware verification.** The
bundled A8 image identifies itself as `Lisa 2/5 I/O Board SS+DS`. Its
routine at `$1405` probes SIDES (register 12) and reports format `$02` or
`$22`. The code at `$1305` uses bit 5 of `$33` to select `$0409` or
`$0408`. The I/O board inverts the latch output, giving RDDATA0 or
RDDATA1. Keep this ROM for the upgrade. An original single-sided A8
dump is different.

1. Run [the firmware probe](../tests/tb_sony_rom.sv) and
   [the media bench](../tests/tb_sony_media.sv) using their header commands.
   The probe models sense data on D7. The media bench injects decoded
   writes at the cache. Serial timing still needs a guest test.
2. Check Quartus timing, then boot a known 400K Lisa disk at 1× with
   H, A8 and the default drive. Confirm an 800K image appears absent.
3. With 3A and A8 select **Sony Drive → 800K** and **Apply & Reset**. Boot MacWorks Plus from a known 400K disk. Mount an 800K installer, read files across both sides and test a writable copy. Eject, wait for writes to finish, remount and verify the saved contents. Repeat with raw and tagged images and check write protection.

**Separate follow-up** — implement blank-disk formatting and address-field
writes. Use preformatted images for these tests.

### Twiggy and OSD hardware QA

Slot 1 serves the Sony drive with A8 or the lower Twiggy with 40. The same
selection controls the firmware and the wiring of the sense line. Keep them
paired to preserve saved configurations. The upper Twiggy remains empty.
The drive model follows the [ESFloppy interface](https://github.com/alexthecat123/ESFloppy/blob/main/ESFloppy/twiggyInterface.cpp)
and [disk layout](https://github.com/alexthecat123/ESFloppy/blob/main/ESFloppy/diskLib.cpp).

1. Check the normal and TV525 menus. Confirm that Video shows Aspect Ratio
   and Scale on the normal build and CRT Filter on TV525. Check Monitor on both.
2. In Advanced, select H and 40. Confirm XL RAM and Sony Drive are disabled.
   Apply & Reset at 5 MHz. Only Floppy (Twiggy) should appear. Boot a copy
   of Office System I using the lower drive. Try guest eject and remount,
   write protection, then save and reopen a file on a disposable formatted disk.
3. Return to A8, check the Sony tests above, then restore saved settings.
   Check that an active 3A XL RAM override disables standard RAM.
4. Load known CPU and I/O ROMs manually, change banks, then switch back.
   Verify independent overrides and reload the core to restore startup ROMs.
   Formatting and the Twiggy timing track remain unsupported.

### Dual Twiggy drives for Lisa 1

**Low priority, under consideration.** The Lisa 1 had two Twiggy drives.
The core currently exposes one floppy slot, mapped to the lower drive
(DR1) in ROM 40 mode. A single image is enough to boot.

1. Keep slot 1 on DR1 and add a separate mount for the upper drive (DR0).
   Label both drives in the Twiggy menu. Leave the A8 Sony menu unchanged.
2. Keep each drive's head position, disk presence, write protection and
   pending writes independent. Ejecting one disk must leave the other mounted.
3. Test booting from each drive with the other empty, then mount two disks
   and copy a file between them. Remount both and verify the copy and the
   unchanged source.

## 3. MacWorks Plus II and the PFG

Identify how Plus II detects the programmable frequency generator and
accesses its control registers. Determine which hardware it requires at
boot before assuming a particular disk interface. Model floppy timing,
Macintosh serial clocks and the 256-byte EEPROM. Choose a per-machine
backing store after verifying the EEPROM protocol. Check both serial ports,
read known 400K and 800K media, and verify that PRAM settings survive a
power cycle. Try System 7.1 first, then 7.5.5 with Plus II Pro. Record any
SCSI dependency before advancing the storage work.

## 4. Expansion slots and Apple dual parallel card

Document slot address ranges, ROM discovery, interrupt levels and bus
acknowledgements. Extend the existing VPA and DTACK selection in
`rtl/top.sv`. Verify an empty slot, one responder and simultaneous interrupt
requests. Use the dual parallel card to test multiple independent ProFile
images, including port selection, write isolation and boot selection.

## 5. Sun SCSI and QuickBoot

Identify the standalone controller, register layout, driver and boot ROM
versions. Start with one image-backed target and test discovery, block
reads, writes, error handling and persistence. Then verify QuickBoot in
the Lisa startup menu. Keep ProFile bootable with the SCSI card disabled.
Track the XLerator's separate SCSI interface independently.

## 6. Neville and Steel LisaDAC

Modelled in `rtl/lisadac.sv` from the reproduction schematic, the card ROM and the card's driver; see [LISADAC.md](LISADAC.md). It passes a simulation of the driver's own Z80 program. Still to do: verify playback under MacWorks Plus with both drivers and check mixing with the Lisa speaker. Then consider the card's analog low-pass filter as an option, and a patched driver that completes Sound Driver requests correctly (the likely cause of the known hangs).

## 7. XLerator

Start with one documented accelerator revision. Establish local RAM mapping,
CPU and peripheral clock relationships, bus handoff and software detection.
Verify stock fallback, local memory above 4 MB and stable disk and video
timing. Evaluate onboard SCSI and the optional 68881/68882 separately.
The current speed selector accelerates the Lisa clock and does not model
the accelerator's local bus.

The [hardware upgrade inventory](https://lisafaq.sunder.net/lisafaq-hw_upgrades.html)
also lists the Sun parallel drives and Tecmar serial card as future
research candidates. The Priam DataTower's production status is uncertain.
