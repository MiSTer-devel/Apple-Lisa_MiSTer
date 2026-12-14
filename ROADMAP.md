# Lisa and Macintosh XL upgrades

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

1. Run both modes of [tb_xl_ram](tests/tb_xl_ram.sv) and the SDRAM
   [video timing test](tests/tb_video.sv) using their header commands.
2. Check Quartus setup and hold across corners, especially the paths to
   SDRAM address and command pins. Start hardware checks at 1×.
3. Use Reset & Apply, allow the full cold memory test to finish, and check
   detected capacity. Use a diagnostic to write distinct patterns 2 MB
   apart, verify both, and check video pages in both banks. Avoid writing
   live system or framebuffer memory during guest tests.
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

1. Run [the firmware probe](tests/tb_sony_rom.sv) and
   [the media bench](tests/tb_sony_media.sv) using their header commands.
   The probe models sense data on D7. The media bench injects decoded
   writes at the cache. Serial timing still needs a guest test.
2. Check Quartus timing, then boot a known 400K Lisa disk at 1× with
   H, A8 and the default drive. Confirm an 800K image appears absent.
3. With 3A and A8 select **Sony Drive → 800K** and **Reset & Apply**.
   Boot MacWorks Plus from a known 400K disk. Mount an 800K installer,
   read files across both sides and test a writable copy. Eject, wait
   for writes to finish, remount and verify the saved contents.
   Repeat with raw and tagged images and check write protection.

**Separate follow-up** — implement blank-disk formatting and address-field
writes. Use preformatted images for these tests.

### OSD cleanup after Twiggy

**Deferred until Twiggy image support is implemented.** Follow the
Macintosh cores' menu layout while keeping Lisa firmware and drive
controls accessible. Preserve existing status bits and mount slots so
saved configurations continue to work.

| Page | Controls in order |
| --- | --- |
| Main | HDD, Floppy (Sony) or Floppy (Twiggy), then RAM and CPU Speed (5, 10, 15, 20 MHz), then Video, Advanced and Reset & Apply |
| Video | Aspect Ratio, Scale, Monitor (Paper White, Green CRT, Amber CRT). On TV525, replace Aspect Ratio and Scale with CRT Filter. |
| Advanced | CPU ROM (H, 3A) and Load CPU ROM, then I/O ROM (A8, 40) and Load I/O ROM, then XL RAM, Floppy Type (Sony, Twiggy) and Sony Drive (400K, 800K) |

Show only the active floppy mount. Disable Sony Drive for Twiggy, XL RAM
for H, and standard RAM while an XL override is active. Check how Twiggy
selects the drive interface before separating Floppy Type from I/O ROM.
Implement manual ROM loading for both selectors and verify which bank
each load replaces. Test saved settings, media mounts and Reset & Apply
with both drive types and both video builds.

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

Find a schematic, driver or bus trace establishing the interface, sample
format and timing. Verify playback against a known sound and check mixing
with the Lisa speaker. Keep this exploratory until the interface is known.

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
