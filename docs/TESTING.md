# Lisa hardware test checklist

**Start with the two floppy failures below.** Hardware reports confirm that
4× worked during floppy loads and all ProFiles tried booted, including
UniPlus+, Workshop and Office System. A complete five-disk Office System
installation also succeeded. The exact build, ROM overrides and speed for
each guest were not recorded.

## Open hardware failures

### 1. Twiggy starts reading Office System I, then displays 39

The reported delay was roughly two minutes. Rev H allows about 15 seconds
for command acceptance and two minutes for the floppy interrupt (FDIR) at
stock speed. The timing suggests checking completion first. Insertion also
has a two-minute limit, so elapsed time alone cannot identify the failing step.

- [ ] Retest `t001_Office_System_I.dc42` in the lower drive at H/40,
      5 MHz with the stack fix. Record whether boot gets past sector zero
      and reaches the installer or a disk prompt. If 39 returns, record
      the elapsed time and the last visible drive activity.

[Apple’s boot ROM manual, Appendix A](https://mirrors.apple2.org.za/www.bitsavers.org/pdf/apple/lisa/Lisa_Boot_ROM_Manual_V1.3_Feb84.pdf#page=22)
lists 39 as a disk controller timeout. In simulation ROM 40 took the
read command and decoded sector zero, but its checksum bytes overwrote
the return address on the misplaced page-zero stack. The 6504 restarted
before raising FDIR. Restoring the stack to page one let the read finish.

Run `bash tests/fdc_boot.sh /path/to/t001_Office_System_I.dc42` from the
repository root with Verilator. The [controller test](../tests/tb_fdc_boot.cpp)
replays Rev H's commands, checks FDIR at VIA PB4 and compares all 12 tag
and 512 data bytes. It reads the padded image without modifying it.
Use `bash tests/fdc_boot.sh sony` for the synthetic 400K control. These
tests stop after the first sector. A full guest boot still needs hardware QA.

### 2. LisaWrite Dictionary fails on the second disk

The application and paper example copied successfully from a matching set.
The Dictionary copy started but the second disk was rejected. The failure
recurred. The exact message is unknown. The five-disk LOS install already
demonstrated successful disk changes, so focus on this copy operation.

- [ ] If the error appears again, capture the dialog and whether LOS
      recognized disk 2 before rejecting it. Include the disk filenames.
- [ ] After a fix, complete the copy and use the Dictionary after
      restarting LisaWrite.

## Remaining regression tests

Use the [HDD-only checks](#hdd-only-checks) for quick boot comparisons.
Then use the following order for persistence and installation tests.

| Section | Test | What to report |
| --- | --- | --- |
| 1 | Office System on a known 5 MB ProFile, then 10 MB if available | Can you still read both saved copies after a cold boot? |
| 3 | XENIX 3.0 | Does the kernel start from ProFile and unpack all seven system disks? |
| 4 | UniPlus+ System V, if you have matching media | Does the kernel get past the root floppy and swap selection to a shell? |
| 5 | Twiggy, Sony 800K and display variants | Which configuration first changes the result? |
| Optional (§2) | Pascal Workshop 3.0 fresh install | Does disk 1 work again after disk 6? Does the installed system retain a file? |

If testing a **capacity fix**, move the 50 MB check immediately after 1.
If testing **Twiggy**, do 1, then go straight to 5.

## Set up once

- Record the RBF filename and build date. Use the standard core, stock ROMs
  (check for automatic overrides such as `boot0.rom`, `boot1.rom` and
  `boot.rom`), **5 MHz**, **1 MB** RAM and **Advanced →
  CPU ROM H, I/O ROM A8 (Sony), Sony Drive 400K**. Leave XL RAM off.
  Choose **Apply & Reset**. If a listed option is missing, note the build.
- Keep originals offline. Put writable copies in separate guest folders under
  `/media/fat/games/Apple-Lisa/`. **For fresh installs only**, extract a new target
  from [ProFile-blanks.zip](../media/ProFile/ProFile-blanks.zip), rename it
  for the guest and select the extracted image under **HDD**. Installation
  can erase the entire mounted disk. Check any auto-mounted disk before proceeding.
- For floppy boot, select the first disk under **Floppy (Sony)**. Use tagged 400K DC42
  copies (419,284 bytes). Choose **Apply & Reset** with the media mounted.
  During self-test press **Alt+2** (top row, Lisa Apple+2) to boot floppy.
  If the startup menu appears, select the floppy icon. If you missed it,
  use **Alt+3** at the retry screen to return to the menu, then **Alt+2**.
- Wait for the guest to eject or ask for the next disk, then mount it in
  the same slot. Leave **HDD** alone. For a cold check, shut down the guest
  cleanly, wait for writes to finish, then reload the core and boot the same
  HDD without a floppy. **F11** is the Lisa power button. Follow Unix shutdown
  instructions before leaving the core. Never reset during a write.

## HDD-only checks

Use working copies of existing images. Leave the floppy empty. Mount one
copy under **HDD** before guest startup, choose **Apply & Reset**, and
let the Lisa boot from the ProFile. Shut down cleanly between tests.
These example filenames identify candidates, not verified working disks.

| Image | Action and checkpoint |
| --- | --- |
| `Lisa Office System 3.1 5MB.image` | Reach the desktop. Save a document and reopen after shutdown and restart. Repeat with the 10 MB `Lisa Office System 3.1.image`. |
| `UniPlus ProFile 10M.image` | At the standalone colon prompt enter `w(0,2501)unix` and press Return. At a shell try `ls /` and `cat /READ.THIS`. Expect the Lisa UNIX System V introduction. Repeat with `UniPlus.image` if needed. |
| `Xenix 3.0 5MB.image` | At the boot colon prompt enter `pf(0,0)xenix` and press Return. Record whether you reach maintenance mode or login. Try `Xenix 3.0.image` for comparison. |
| `Workshop 3.0.image` | Reach the Workshop command line, set the clock if prompted and try the Editor save and reopen test in section 2. |

For Unix, capture the boot prompt, last kernel line and whether the keyboard
responds. A login prompt is a useful result even without credentials. If an
installer offers to initialize the disk, stop. Reserve `copy`, `hdinit` and
installation commands for fresh targets. Sections 3 and 4 link the guest manuals.

## 1. Office System control

- [ ] Boot a copy of a working ProFile. Create a document containing a unique
      line of text. Save it on the HDD and copy it to an already formatted,
      writable Lisa floppy. Blank floppy formatting is unsupported.
- [ ] Eject through the desktop, remount and open the floppy copy. Edit the HDD
      copy to add a second line. Shut down with **F11**, wait for a dark screen,
      then cold boot. Verify two lines on the HDD and one on the remounted floppy.
      Repeat on 10 MB with a different marker. Report any disk repair prompt.
- [ ] **Capacity builds only** — use a separate 50 MB copy (50,118,656 bytes)
      with a [patched Office System driver](https://github.com/alexthecat123/LisaSourceCompilation#readme).
      Record the reported space before and after a floppy swap. If possible,
      copy more than 10 MB of distinct files and reopen the last ones after
      reboot. Capture the exact operation and screen if error 658 appears.
      Stock Office System can report 5 MB here. Defer 250 MB until 50 MB works.

## 2. Pascal Workshop 3.0

Use a fresh 10 MB ProFile and the nine numbered Workshop Pascal disks
in the Bitsavers archive under `bits/Apple/Lisa/workshop_3.0/`.
The same disks may be named `Lisa Pascal Workshop 3.0 Disk 1.dc42` through
`Disk 9.dc42`. Use **writable** copies, including disk 1. Skip the Mac supplements and 3.9 update.

1. Boot `688-0036_Pascal_Workshop_3.0_1.dc42`. Click **Install** and choose
   the disposable ProFile as the startup disk. Accept initialization only
   for that disk.
2. Mount **2 → 3 → 4 → 5 → 6 → 1** as requested. After the completion message
   choose **OK → Finished → Start Up**. Disks 7–9 contain optional files
   for the Workshop File Manager. The base installer stops after revisiting 1.
3. At the Workshop command line, open the Editor, create `TEST.TEXT` with
   a distinctive line, save and quit the Editor. Check the File Manager
   listing, shut down with **F11**, cold boot and reopen the file.

See the [Workshop User’s Guide, §1.2.3](https://bitsavers.org/pdf/apple/lisa/workshop_3.0/Lisa_Workshop_3.0_Users_Guide_1984.pdf#page=16).

## 3. XENIX 3.0 release 1

Use a fresh **5 MB** ProFile. Use the Bitsavers set
`bits/Apple/Lisa/xenix_3.0_rel1.0/Xenix_Sys_#7118/` throughout.
The equivalent `Xenix System Disks #7118` folder uses `Boot Disk.dc42` and
`OS Disk 1.dc42` through `OS Disk 7.dc42`. Keep the other numbered set,
development tools and text processing disks separate.

1. Boot `boot.dc42`. At the floppy prompt enter `hdinit` and press Return.
   Confirm the disposable target and answer **5** for its capacity in MB.
   Watch for filesystem creation, the filesystem check and boot block installation.
   If a drive is offline, photograph the device name and stop.
2. Wait for **Normal System Shutdown**. Remove the floppy, power off with
   **F11**, wait 5–10 seconds and power on again. At the hard-disk boot
   prompt type `pf(0,0)xenix` and press Return.
3. Expect maintenance mode and the first-time installer. Answer **n** for a
   second ProFile and **y** to install the OS. Mount `os_01.dc42` through
   `os_07.dc42` in order, answering **y** for each and **n** after the last.
   If tar asks for another volume, mount the next disk and press Return.
4. Complete the account prompts. Follow the guide’s shutdown procedure,
   reboot from the HDD and log in. Run `date`, `ls /` and `df`. Record
   any read errors or unexpected filesystem checks. Keep credentials private.

See the [XENIX Installation Guide, §§1.5.1–1.5.6](https://www.compu85.net/stuff/Lisa/Software/xenix_3.0_rel1.0/XENIX_Installation_Guide_for_the_Apple_Lisa_2_May84.pdf#page=7).

## 4. UniPlus+ System V

Use a fresh **10 MB** ProFile and a matching Lisa distribution with **A**
(boot) and **B** (root). These steps follow the [July 1985 UniPress instructions,
pages 4–6](https://www.bitsavers.org/pdf/unisoft/UniPlus%2B_System_V_Installation_Instructions.html).
If A rejects the machine or requests activation, record the message and stop.
[Serialized media](https://lisalist2.com/index.php?topic=93.0) can prevent a valid test.

1. Boot A. At the standalone `:` prompt enter `copy`. Press Return for the
   source. After A ejects, enter `w(0,0)` for the destination.
2. Remount A at the boot file prompt and enter `sunix`. When asked for root,
   mount B and press Return. Choose `p` for ProFile swap and `0` for the
   built-in port. **First milestone** — reach `#`. If it hangs, capture
   the last line, especially if it stops at `2 serial ports`.
3. At that shell run `./install` and answer for the mounted disk. When it
   finishes, run `eject`, then `sync` twice. Wait for idle and use **Apply &
   Reset** at the installer’s reboot step.
4. At standalone boot enter `eject`, mount A, then enter `unix`. At the
   shell run `./install` again, then `./install_it` and supply the requested
   disks. Follow the guide for shutdown (two `sync` commands then **F11**).
5. Boot the HDD alone, enter `w(0,2501)unix` at `:` and verify a shell.
   Run `init 2` to check multi-user login. Record this separately from the
   limited shell reached with B.

## 5. Drive and display follow-ups

- [ ] **H + 40 (Twiggy), 5 MHz** — boot a copy of Office System I in the
      lower drive. Check guest eject and remount, then return to A8 and
      repeat the Sony boot. See [drive checks](ROADMAP.md#twiggy-and-osd-hardware-qa).
- [ ] **3A + A8 + 800K** — boot MacWorks Plus from 400K and copy enough
      data to exceed 400K on a formatted 800K disk. Remount and verify the
      last file. Check that the 400K setting rejects the 800K image.
- [ ] **TV525 only** — compare [H and 3A framing](../README.md#experimental-480i-crt-build),
      OSD readability and sync during disk activity. Try higher CPU speeds
      only after recording a 5 MHz result.

## 6. LisaDAC

- [ ] **3A + A8 + LisaDAC Slot 2** — boot MacWorks Plus without the INIT and confirm the core behaves as with the card off. Then install **LisaDAC Startup** v1.0, restart and check the beep from the Sound control panel at volumes 1, 3 and 7, and the Lisa's own speaker tone alongside.
- [ ] Play a ConcertWare song from the "1a" disk with its own driver, still in slot 2. Note whether pitch and tempo are right.
- [ ] Try v1.0 in slots 1 and 3. Report any program that hangs, with what it was doing.

## Report one result per configuration

```text
RBF filename/date, ROM overrides, RAM, speed, drive:
Guest version, disk set, HDD byte size:
Last successful step and first unexpected result:
Exact message/photo, floppy mounted, drive activity, elapsed wait:
Cold boot result and whether it repeats on a fresh copy:
```
