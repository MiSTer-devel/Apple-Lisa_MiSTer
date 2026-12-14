# Blank ProFile disks

[ProFile-blanks.zip](ProFile-blanks.zip) is the canonical set. Extract a fresh
copy for each test. Mount the extracted `.image` using **Mount Hard Disk**,
boot the Lisa installer from floppy and initialize the disk there. These
images have no filesystem or boot software.

| Image | 532-byte blocks | File bytes | Spare table bytes 18–20 |
| --- | ---: | ---: | --- |
| ProFile-5MB-blank.image | 9,728 | 5,175,296 | `00 26 00` |
| ProFile-10MB-blank.image | 19,456 | 10,350,592 | `00 4C 00` |
| ProFile-50MB-blank.image | 94,208 | 50,118,656 | `01 70 00` |
| ProFile-250MB-blank.image | 471,040 | 250,593,280 | `07 30 00` |

Each raw block contains 20 zero tag bytes followed by 512 zero data bytes.
There is no file header or extra spare sector. The drive supplies the
[spare table](https://mirrors.apple2.org.za/www.bitsavers.org/pdf/apple/disk/profile/Profile_Communication_Protocol.pdf#page=5)
separately. The 250 MB test disk uses five times the 50 MB geometry.

For 50 and 250 MB, use a core that reports capacity from image length and
an installer and system with the [patched Lisa OS ProFile driver](https://github.com/alexthecat123/LisaSourceCompilation).
The stock driver treats more than 30,000 blocks as 5 MB. A threshold of
500,000 covers both sizes. Guest formatting at 250 MB remains unverified.
