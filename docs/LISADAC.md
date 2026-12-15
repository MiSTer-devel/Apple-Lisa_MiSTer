# LisaDAC sound card

The core can fit a Neville & Steele LisaDAC in any expansion slot. Under MacWorks Plus, the card's driver replaces the Macintosh Sound Driver, so Mac programs that use the Sound Driver (SysBeep, StartSound: square-wave, four-tone and free-form sound) play through the card instead of staying silent.

The model follows the KiCad reproduction schematic in [warmech/lisa-lisadac](https://github.com/warmech/lisa-lisadac), with the card's 68000 driver and Z80 program as the reference for how the parts are used. The bundled card ROM is the 1989 Neville & Steele v1.0 dump from that repository.

## Using it

1. In **Advanced**, set **LisaDAC** to **Slot 2** and use **Apply & Reset**. Slot 2 suits both known drivers: the older "1a" driver only looks in slot 2, while v1.0 searches all three.
2. Boot MacWorks Plus (CPU ROM 3A, I/O ROM A8).
3. Put **LisaDAC Startup** from the LisaDAC driver disk in the System Folder and restart MacWorks. The INIT installs its driver when it finds the Mac Plus ROM (version $75), which MacWorks Plus provides. Do not install it under MacWorks XL: there it takes another path that needs an 'LDAC' resource the INIT file does not contain.

The card keeps its real sample rate and pitch at every **CPU Speed** setting. **Off** removes it: the slot then answers nothing, as an empty slot does.

## What the card is

| Part | Role |
| --- | --- |
| Z80 (U10) | Runs a 56-byte program from the SRAM, clocked from the Lisa's CPUCK (5.09 MHz). |
| 6116 SRAM (U2) | 2 KB shared between the Z80 and the 68000. Holds the Z80 program and the 370-sample sound buffer. |
| 2716 ROM (U9) | Card ID and name ("LisaDAC" at bytes $0A-$10), read by the driver to find the card. |
| 74LS193 pair (U3, U4) | Divides CPUCK by 224: one sample tick every 44 µs (22.74 kHz; the Macintosh uses 22.25 kHz). |
| AD7224 DAC (U19) | 8-bit, 0-5 V, double-buffered. The tick loads its output register, so samples come out without jitter. |
| LM324 (U20) | Three Sallen-Key low-pass stages (about 3.4 kHz, 3.4 kHz and 5 kHz), then a gain stage switched by three volume bits. |

The second 2716 position (U17, "AUX ROM") and the DMA lines (/BR, /BGACK, /LDMA) are not used. Despite the designer's recollection, the Z80 never takes the Lisa bus: the 68000 borrows the Z80's bus instead.

## 68000 interface

Offsets are within the slot's low decode, which MacWorks sees at $FC0000 (slot 1), $FC4000 (slot 2) or $FC8000 (slot 3). The high decode is not answered (jumper J5 in position B). Slot 1 interrupts at level 5, slot 2 at level 4, slot 3 at level 3, all autovectored: the card answers its interrupt acknowledge with VPA.

| Offset | Access |
| --- | --- |
| $0000-$0FFF | Any access holds the Z80 in reset and stops the sample clock. Reads give the ROM on D7-D0 (with LDS) and the SRAM on D15-D8. Writes with UDS store D15-D8 in the SRAM. |
| $1000-$1FFF | Any access releases the Z80. The card asks the Z80 for its bus (BUSRQ) and answers DTACK once it is granted. Same byte lanes. |

ROM and SRAM addresses are BA11-BA1, so each half repeats every 4 KB. The driver uses:

- $0000: Z80 program upload (one byte per word, high byte).
- $0014: ROM name check.
- $1028: SRAM $014, the immediate operand of the program's `LD A,n`. This is the volume (0-7). With 0 the Z80 stops in a loop and the output holds still.
- $1800: SRAM $400-$571, the 370-sample buffer (high byte of each word, as on a Macintosh). The driver points SoundBase here.

## The Z80 program

The driver copies it to SRAM $000, with the interrupt handler at $038. Interrupt mode 1:

```
00  IM 1 / LD SP,$07FF / LD BC,$02B9 / LD HL,$02B9 / LD DE,$04B9
0E  DI
0F  LD A,(DE)          ; next sample
10  OUT ($00),A        ; any OUT loads the DAC input register
12  EXX
13  LD A,vol           ; operand patched by the 68000 at $1028
15  OR A / JR Z,$13    ; volume 0: wait
18  CP B / JR Z,$1F    ; B' = last volume written
1B  LD B,A
1C  LD ($8000),A       ; any A15 cycle latches D2-D0 as the volume
1F  EXX
20  INC DE / DEC C / JR NZ,$32
24  LD C,L / DEC B / JR NZ,$2E
28  LD B,H / LD DE,$0400 / JR $32
2E  EI / HALT / JR $0E ; half way: leaving HALT interrupts the Lisa
32  AND A / EI / JR NC,$34 / JR $0E
38  SCF / RETI         ; sample tick
```

Each tick interrupts the Z80, which outputs the next byte of the ring at SRAM $400. After 185 samples it halts. The next tick wakes it, and leaving HALT raises the card's Lisa interrupt, which the 68000's acknowledge clears. The driver's interrupt handler then refills all 370 samples (square-wave, four-tone or free-form synthesis) while the Z80 plays the second half.

## Volume

The three volume bits switch legs of the feedback ladder through open-collector 7406 gates. By the schematic, the gain for codes 0 to 7 is 1, 2, 3, 5, 2.5, 4.5, 5.5 and 9: code 4 is quieter than code 3. The core keeps these gains. It omits the low-pass filter and the analog clipping (the stage runs from a single 12 V supply, so the higher settings would clip on the real card), and replaces the speaker coupling with a DC-blocking high-pass near 30 Hz. The output mixes with the Lisa's own speaker tone.

## Drivers

Two versions are known, both in the "Neville & Steele" MFS disk images:

- **LisaDAC Startup v1.0** ("LisaDAC Driver_V1.0"): INIT 31 "LDACINIT" and DRVR 3 ".Sound". Searches slots 1-3 for "LisaDAC" in the card ROM, catching the bus error from empty slots.
- **LisaDAC Startup "1a"** (the disk with ConcertWare): the same Z80 program, but fixed to slot 2.

### Likely cause of the known hangs

The driver's Prime routine, when called while a sound is still playing, returns without calling IODone. An asynchronous Write completes at once (the driver calls IODone as soon as the sound starts), so a second asynchronous Write that arrives before the first sound ends reaches Prime while the card is busy. That request is then never completed, the driver's queue stops, and the next synchronous Sound Driver call waits forever. The interrupt routine also never completes a request when a sound ends. This matches the reported StuntCopter hang on the victory chime, but it has not been traced in a running program. A patched driver is the natural fix; the card itself behaves as designed.

## Verification

`tests/tb_lisadac.sv` runs the real Z80 program on the T80 core through the card's slot interface: ROM discovery, upload with the Z80 held, buffer writes through the bus request, sample order and rate (224 CPUCK per sample), the volume latch, and one Lisa interrupt per pass at sample 185, cleared by IAK with VPA. The header gives the commands. Hardware tests under MacWorks Plus are still to do: see [TESTING.md](TESTING.md).
