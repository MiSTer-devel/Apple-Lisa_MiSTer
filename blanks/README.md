# Blank ProFile disks

[ProFile-blanks.zip](ProFile-blanks.zip) is the canonical set. Extract a fresh copy for each test. Mount the extracted `.image` using **Mount Hard Disk**, boot the Lisa installer from floppy and initialize the disk there. These images have no filesystem or boot software.

| Image | 532-byte blocks | File bytes | Spare table bytes 18–20 |
| --- | ---: | ---: | --- |
| ProFile-5MB-blank.image | 9,728 | 5,175,296 | `00 26 00` |
| ProFile-10MB-blank.image | 19,456 | 10,350,592 | `00 4C 00` |
| ProFile-15MB-blank.image | 29,184 | 15,525,888 | `00 72 00` |

Each raw block contains 20 zero tag bytes followed by 512 zero data bytes. There is no file header or extra spare sector. The drive supplies the [spare table](https://mirrors.apple2.org.za/www.bitsavers.org/pdf/apple/disk/profile/Profile_Communication_Protocol.pdf#page=5) separately.

All three stay under the stock Lisa OS ProFile driver's 30,000-block limit, so no driver patch is needed.
