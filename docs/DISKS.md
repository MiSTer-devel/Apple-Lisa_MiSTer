# Disk images

Press **F12** to open the MiSTer menu. Keep writable copies in
`/media/fat/games/Apple-Lisa/`. The Lisa saves changes directly to these files.

## ProFile hard disks

Choose **ProFile HDD** and select a raw `.img`, `.image` or `.vhd` file.
To install an operating system, extract a [blank 5, 10 or 15 MB ProFile](../blanks/README.md),
mount it, boot the installer from floppy and initialize the blank disk there.

Each block contains 20 tag bytes followed by 512 data bytes. The core reports
the image's block count and rejects empty files, incomplete blocks and counts
above 16,777,214. The file can end partway through a 512-byte SD card sector.

Stock Lisa Office System sees drives over 30,000 blocks (about 16 MB) as 5 MB.
For larger images, use the [large-drive driver patch](https://github.com/alexthecat123/LisaSourceCompilation#readme).

### Mount a ProFile at launch

Save this as an `.mgl` file and adjust the path to match your image.
Launch the `.mgl` from MiSTer.

```xml
<mistergamedescription>
	<rbf>Apple-Lisa</rbf>
	<file delay="2" type="s" index="0" path="games/Apple-Lisa/Lisa Office System 3.0.img"/>
</mistergamedescription>
```

## Floppy disks

Choose **I/O ROM** on the main menu and use **Apply & Reset** after changing it.
Open `.dc42`, `.dc`, `.image`, `.img` or `.dsk` files from the matching drive menu.

- **A8 (Sony)** uses **Floppy (Sony)** in slot S1. To save documents from the
  Lisa desktop, mount a 400K disk formatted for Lisa Office System.
- **40 (Twiggy)** lets you boot from either drive and copy between them.
  **Twiggy 1** is the upper drive (S2, Apple-1), **Twiggy 2** the lower
  (S1, Apple-2). The ProFile is boot choice 3. Use a spare copy for formatting.

### Which image should I use?

Prefer **tagged Disk Copy 4.2** for Lisa software. Raw and tagless images
cannot store the Lisa's sector metadata. All sizes below are in bytes.

| Drive | Tagged Disk Copy 4.2 | Tagless Disk Copy 4.2 | Raw |
| --- | ---: | ---: | ---: |
| Sony 400K | 419,284 | 409,684 | 409,600 |
| Twiggy | 891,932 | 871,508 | 871,424 |
| [Sony 800K (experimental)](SETTINGS.md#macintosh-xl-experimental) | 838,484 | 819,284 | 819,200 |

Twiggy images store 851 sectors on side 0 followed by 851 on side 1.
The core also accepts padded 892,928-byte tagged images.

### Ejecting and switching disks

Wait for disk activity to stop before changing images. Switching too early
can cancel pending writes. For Twiggy, press **F1** for drive 1 or **F2**
for drive 2. The corresponding **Eject Twiggy** menu entry appears while
a disk is inserted. Lisa software can defer ejection until it finishes.

Press **F11** before switching cores or turning off MiSTer. Wait for the
screen to go dark so the Lisa can finish saving and park the ProFile.

### Disk Copy reports a checksum mismatch

The core updates sectors and tags but leaves the header checksums unchanged.
After ejecting the image, check a copy from the repository root.

```sh
python3 tools/dc42_checksum.py image.dc42
```

If you have verified the contents, run `python3 tools/dc42_checksum.py --fix image.dc42`
to update the checksums in place. This cannot restore lost writes. The 20261220
release fixes a problem in 20261216 that could drop writes while the core was
saving a sector to the SD card.
