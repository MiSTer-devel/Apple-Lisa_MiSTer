# Lisa settings

Press **F12** to open the MiSTer menu. **Changes pending** means a ROM,
memory, drive or LisaDAC change needs **Apply & Reset**. If you're already
running software, shut down with **F11** first. The power button alone
doesn't apply new settings.

## Standard Lisa

| Setting | What to choose |
| --- | --- |
| CPU ROM | **H (Lisa)** for the standard 720×364 display |
| I/O ROM | **A8 (Sony)** for Lisa 2/5 or **40 (Twiggy)** for Lisa 1. See [Disks](DISKS.md). |
| Memory | 512 KB for ROM diagnostics, 1 MB, 1.5 MB or 2 MB for Lisa Office System |
| CPU Speed | 5 MHz for original speed, 10 or 15 MHz for faster operation, 20 MHz for experimental 4× speed |

Higher CPU speeds also increase the refresh rate. Try 15 MHz if you see
display problems at 20 MHz.

## Video

Under **Video**, choose a white, green or amber **Monitor**. **Aspect Ratio**
set to **Original** gives the standard Lisa a roughly 4:3 picture and the XL
Screen Kit square pixels. **Scale** controls integer scaling.

HDMI and analog VGA share the scaled output. The optional [tv525 branch](../../../tree/tv525)
has an experimental 480i version for 15 kHz CRTs.

## Keyboard, mouse and clock

Use a USB keyboard and mouse. **Alt** acts as the Apple key and the keyboard's
Caps Lock light follows the Lisa. The Lisa takes the time from MiSTer at power-on.
Its calendar repeats every 16 years from 1980 to 1995, so 2026 appears as 1994.

## Serial ports

For LisaTerminal at 19200 baud, choose **Serial B**. Set **Serial speed** in
MiSTer to match the Lisa application. Available rates are 300, 1200, 2400,
4800, 9600 and 19200 baud. A mismatch can cause repeated or garbled characters.

Choose the host connection in **UART mode** (console, modem, MIDI or another
bridge). Serial A and B share one MiSTer UART. Transmit on only one at a time.

## Macintosh XL (experimental)

For MacWorks XL or Plus, select **CPU ROM → 3A (XL)** and **I/O ROM → A8 (Sony)**.
The Screen Kit uses a 608×431 display. Choose any extras under **Advanced**,
then select **Apply & Reset** and let the memory test finish.

- **XL RAM** overrides **Memory** with 3.875 or 4 MB. Try 3.875 MB for
  MacWorks Plus 1.0.15. Choose **Off** or return to the H ROM for standard memory.
- **Sony Drive → 800K** accepts both 400K and 800K disks. Use writable copies.
- **LisaDAC → Slot 2** adds sound for MacWorks Plus. Follow the
  [LisaDAC driver instructions](LISADAC.md) before installing the INIT.

## Custom ROMs

Select the target revision on the main menu, then open **Advanced**.
Use **Load CPU ROM** for a combined 16 KiB image in 68000 byte order or
**Load I/O ROM** for a 4 KiB image. Both accept `.rom` and `.bin`.

Loading resets the Lisa and replaces the selected bank until you reload the core.
The loader checks length in 16-bit words. It cannot identify the revision or
detect a missing last byte if the host pads the transfer.
