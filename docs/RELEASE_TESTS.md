# Pre-release test plan (bedroom MiSTer)

A short pass, one or two disks per group in `/media/fat/games/Apple-Lisa`, so each result covers its whole group. Every disk below is a scratch copy in `~Test/`, so nothing in the library or the live `1 ProFile/profile.image` gets written. Fresh copies can be made at any time.

## Before you start

- Core: `_Alt-II/Apple-Lisa_A24_20261215.rbf` (or the release candidate). Note the build in the results.
- **Defaults** unless a row says otherwise: RAM 1MB, CPU 5 MHz, Advanced → CPU ROM H, I/O ROM A8 (Sony), XL RAM Off, Sony Drive 400K, LisaDAC Off. After any change, choose **Apply & Reset**.
- `F11` = Lisa power button. Always power off with `F11` before you change the ProFile or leave the core. `F12` = OSD.
- **Boot from floppy:** mount the disk, Apply & Reset, then press **Alt+2** during the self-test (or pick the floppy icon in the startup menu).
- **Report:** test number, ✅/❌, and on ❌ the error number or dialog text plus a `screenshot` if handy. One line per test is enough.

## Tests

| # | Settings (vs defaults) | HDD | Floppy | Do | Expect |
| --- | --- | --- | --- | --- | --- |
| 1 | — | `t-los31.image` | — | Boot from the ProFile. | LOS 3.1 desktop, no repair prompt. |
| 2 | (same session) | ″ | `t-lisacalc.dc42` | Insert the disk, open its icon, then eject it. | Disk icon with LisaCalc inside. Ejects cleanly. |
| 3 | (same session) | ″ | `t-cobol1.dc42` | Insert the disk. | Alert "not in the standard Lisa Office System format". Click **Cancel**: the disk ejects. This is real LOS behaviour, not a bug. |
| 4 | (same session) | ″ | — | `F11`, wait for power-off, then press `F11` again. | Shuts down cleanly. Boots back to the desktop with no repair prompt. |
| 5 | — | none | `t-lisatest1.image` | Boot from floppy (Alt+2). | LisaTest 3.0 menu. Run one quick test (e.g. memory) if it offers one. |
| 6 | I/O ROM 40 (Twiggy) | none | `t-twiggy-os1.dc42` (Floppy (Twiggy), lower drive) | Boot from floppy. | Office System 1.0 installer or desktop. ❌ = error 39: note roughly how long it read first. Return to A8 afterwards. |
| 7 | — | `t-xenix.image` | — | Boot from the ProFile. | XENIX kernel banner, then a login or shell prompt. |
| 8 | CPU ROM 3A | `t-mwxl30.image` | — | Boot from the ProFile. | MacWorks XL loads a Mac desktop (square-pixel 608×431 screen). |
| 9 | CPU ROM 3A | `t-mwplus5.image` | — | Boot from the ProFile. | MacWorks Plus Mac desktop. |
| 10 | CPU ROM 3A, Sony Drive 800K | `t-mwplus5.image` | `t-mwp-800k.dc42` | Boot from the ProFile, then insert the floppy once the desktop is up. **Don't run the installer.** | 800K disk icon "MacWorks Plus Install Disk 1" mounts, and its window opens. |
| 11 | (same session) | ″ | `t-systools-800k.dc42` | Eject #10, insert this one. | Mounts as "System Tools". This image fails its Disk Copy data checksum: ❌ here with ✅ in #10 means the image is bad, not the core. |

If you have time, try **#12 MacWorks Plus fresh install** (has never worked so far): CPU ROM 3A, I/O ROM A8, Sony Drive 400K, XL RAM Off. Set HDD `t-blank10.image` and floppy `t-mwp-boot.dc42`, then boot from floppy. When MacWorks Plus asks for a Macintosh startup disk, eject and insert `t-mwp-install.dc42` (it is a Mac disk, so the Lisa boot ROM can't start from it directly: booting it gives error 38). Run **MW+ Installer**, choose **ProFile Hard Disk**, accept the initialize, then copy the System Folder to the new disk and reboot from the ProFile. Report how far it gets. Don't use the 800K installers, and don't let anything format a floppy.

**Retests after A24:** #6 with a fresh `t-twiggy-os1.dc42` on a build with the no-ProFile fix. #8b: as #8 with `t-mwxl30-s41.image` (MacWorks XL 3.0, System 4.1) to tell a bad image from a core problem.

## Results

| # | Result | Notes |
| --- | --- | --- |
| 1 | ✅ A24 | |
| 2 | ✅ A24 | |
| 3 | ✅ A24 | |
| 4 | ✅ A24 | |
| 5 | ✅ A24 | |
| 6 | ❌ A24 | Got past the boot ROM (no error 39) and OS 1.0 wrote to the disk, then "technical difficulties", number 2/654. 654 = hard error status from the ProFile: with no HDD mounted the core still answered as a ProFile and reported failure. Fix committed after A24, not yet built: no image now reads as no drive (OCD open, no handshake). Retest. |
| 7 | ✅ A24 | |
| 8 | ❌ A24 | Sad Mac 0F0064 (Mac ROM: System file couldn't be read into memory). MacWorks ran; the image was never written. Source `1 ProFile/MacWorks XL 3.0.image`. Try #8b. |
| 9 | ✅ A24 | |
| 10 | ✅ A24 | |
| 11 | ✅ A24 | |
| 12 | ❌ A24 | Boot ROM error 38 (bad boot header) on the floppy. Not a core bug: the installer is a Mac disk (Mac boot blocks, tag file ID FFFF, not the Lisa boot ID AAAA). The plan was wrong: boot `t-mwp-boot.dc42` first (procedure above now fixed). |
