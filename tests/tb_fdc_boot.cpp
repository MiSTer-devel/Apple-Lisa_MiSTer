// See tests/fdc_boot.sh. Exercise the Rev H TWGBOOT / TWGREAD sequence.
#include "Vtb_fdc_boot.h"
#include <cstdio>
#include <cstdlib>
#include <cstring>

static Vtb_fdc_boot dut;
static unsigned char image[892928];
static unsigned cycles;
// cycles wraps at 2^32; the cap counts in 64 bits so a whole-disk format can
// run past it.
static unsigned long long total_cycles, cycle_cap = 4000000000ull;

static int peek(int address) {
    dut.addr = address;
    dut.eval();
    return dut.ram;
}

[[noreturn]] static void fail(const char *reason) {
    fprintf(stderr, "%s at cycle %u MA=%04x cmd=%02x status=%02x int=%02x PB4=%d\n",
            reason, cycles, dut.ma, peek(0), peek(8), peek(0x2f), dut.pb4);
    exit(1);
}

static unsigned writes;
static bool allow_writes;
// Clocks before the bench acks a block write. The HPS takes far longer
// than one clock, which leaves a window where a writeback is still running.
// Reads stay fast: every head step reloads a whole track.
static unsigned sd_delay;
// Clocks before a block read is acked (SD_RDELAY). The HPS takes tens of
// microseconds per block, so a track load is not instant on hardware.
static unsigned sd_rdelay;
// Soft errors ROM 40 reports per RWTS: Lisa OS adds the checksum error count
// ($5D) and the ending-data bitslip count ($5C) and spares the block when the
// sum is nonzero on the re-read after a write.
static unsigned soft_errors;

// Serve hps_io block requests: a read streams a block in through
// sd_buff_dout, a write reads sd_buff_din back one address per clock.
static void tick() {
    static bool prev_req, writing;
    static unsigned base, wait;
    bool req = dut.rd || dut.wr;
    if (req && !prev_req) {
        if (dut.rd && dut.wr) fail("read and write together");
        if (dut.wr && !allow_writes) fail("unexpected media write");
        if (dut.lba > (dut.twiggy ? 1743 : 818)) fail("invalid SD block");
        base = dut.lba * 512;
        writing = dut.wr;
        writes += writing;
        wait = (writing ? sd_delay : sd_rdelay) + 1;
        if (getenv("SD_LOG")) printf("%u SD %s lba %u\n", cycles, writing ? "wr" : "rd", (unsigned)dut.lba);
    }
    if (wait && !--wait) {
        dut.ack = 1;
        dut.idx = 0;
    }
    prev_req = req;
    dut.bwr = dut.ack && !writing;
    if (dut.ack && !writing) {
        unsigned p = base + 2 * dut.idx;
        dut.word_in = image[p] | (image[p + 1] << 8);
    }
    dut.clk = 0;
    dut.eval();
    dut.clk = 1;
    dut.eval();
    if (dut.ack && writing) {
        unsigned p = base + 2 * dut.idx;
        image[p] = dut.word_out & 0xff;
        image[p + 1] = dut.word_out >> 8;
    }
    if (dut.ack && ++dut.idx == 0) dut.ack = 0;
    ++cycles;
    if (++total_cycles > cycle_cap) fail("controller timeout");
}

static void step(int count) {
    while (count--) tick();
}

static void put(int address, int value) {
    dut.addr = address;
    dut.data = value;
    dut.bus = 1;
    do tick(); while (dut.dtack_n);
    step(12);
    dut.bus = 0;
    step(160);
    if (peek(address) != value) fail("shared RAM write");
}
static void command(int arg, int opcode) {
    put(1, arg);
    put(0, opcode);
    while (peek(0)) step(1000);
}

// Twiggy sectors per track: 22 on the outer tracks, one fewer per zone.
static int spt(int track) {
    return 22 - (track >= 4) - (track >= 11) - (track >= 17) - (track >= 23) -
           (track >= 29) - (track >= 35) - (track >= 42);
}

static int twig_index(int side, int track, int sector) {
    int base = side ? 851 : 0;
    for (int t = 0; t < track; ++t) base += spt(t);
    return base + sector;
}

static int pattern(int i, int side, int track, int sector) {
    return (i * 7 + track * 13 + sector * 5 + side * 101 + 0x3c) & 0xff;
}

// Lisa OS pre-seeks: after every completed sector it sends $83 SEEK to the
// next sector's side and track (or the next request's), then sends the $81
// without waiting for the step to finish. With `preseek` set, every RWTS
// is preceded by such a seek.
static bool preseek;
static void seek(int side, int track) {
    put(2, dut.upper ? 0x00 : 0x80);
    put(3, side);
    put(5, track);
    put(1, 0);
    put(0, 0x83);
    while (peek(0)) step(100); // the OS only waits for the command byte
}

// RWTS through ROM 40: op 0 reads, 1 writes; buffer at $1F4 (tags), $200.
static void rwts(int op, int side, int track, int sector) {
    if (preseek) seek(side, track);
    put(2, dut.upper ? 0x00 : 0x80);
    put(3, side);
    put(4, sector);
    put(5, track);
    put(6, 0);
    command(op, 0x81);
    while (!dut.pb4) {
        // A8 drops DISK_DIAG during a normal read. Watch the actual vectors.
        if (dut.ma == 0xfffe || dut.ma == 0xfffc) fail("controller restarted before FDIR");
        tick();
    }
    if (peek(8)) {
        fprintf(stderr, "%s side %d track %d sector %d status %02x\n",
                op ? "write" : "read", side, track, sector, peek(8));
        fail("RWTS error");
    }
    if (int soft = dut.twiggy ? peek(0x5c) + peek(0x5d) : 0) {
        printf("%u %s side %d track %d sector %d soft errors: checksum %d bitslip %d\n",
               cycles, op ? "write" : "read", side, track, sector, peek(0x5d), peek(0x5c));
        soft_errors += soft;
    }
    command(0xcc, 0x85);
    while (dut.pb4) tick();
}

// Find where a written sector actually landed, to name a misplaced write.
static void locate(int side, int track, int sector) {
    for (int k = 0; k < 1702; ++k) {
        int j = 0;
        while (j < 512 && image[84 + 512 * k + j] == pattern(j, side, track, sector)) ++j;
        if (j >= 16)
            fprintf(stderr, "  pattern found at sector index %d (%d matching bytes)\n", k, j);
    }
}

// Load the RWTS buffer with a sector's pattern; salt tells rewrites apart.
static void fill(int salt, const int *s) {
    for (int j = 0; j < 12; ++j) put(0x1f4 + j, pattern(j + 600 + salt, s[0], s[1], s[2]));
    for (int j = 0; j < 512; ++j) put(0x200 + j, pattern(j + salt, s[0], s[1], s[2]));
}

static void expect(int salt, const int *s, const char *what) {
    int k = twig_index(s[0], s[1], s[2]);
    for (int j = 0; j < 512; ++j)
        if (image[84 + 512 * k + j] != pattern(j + salt, s[0], s[1], s[2])) {
            fprintf(stderr, "%s: side %d track %d sector %d data byte %d\n",
                    what, s[0], s[1], s[2], j);
            fail("write during writeback lost");
        }
    for (int j = 0; j < 12; ++j)
        if (image[871508 + 12 * k + j] != pattern(j + 600 + salt, s[0], s[1], s[2])) {
            fprintf(stderr, "%s: side %d track %d sector %d tag byte %d\n",
                    what, s[0], s[1], s[2], j);
            fail("write during writeback lost");
        }
    rwts(0, s[0], s[1], s[2]);
    for (int j = 0; j < 512; ++j)
        if (peek(0x200 + j) != pattern(j + salt, s[0], s[1], s[2])) fail("readback data");
}

// The drive starts writing a dirty sector back ~10 ms after the last write
// burst. With a slow SD side (the HPS), the guest can write again while that
// writeback is still running: a rewrite of the same sector, or another
// sector on the same track. Both must reach the image.
static void race_test() {
    const int a[3] = {1, 6, 2}, b[3] = {1, 6, 14};
    allow_writes = true;
    rwts(0, a[0], a[1], a[2]);
    // Slow enough that one writeback (three block writes) spans more than
    // a revolution, so the next write is sure to land inside it.
    sd_delay = getenv("SD_DELAY") ? atoi(getenv("SD_DELAY")) : 15000000;
    fill(0, a);
    rwts(1, a[0], a[1], a[2]);
    printf("%u wrote side 1 track 6 sector 2\n", cycles);
    fill(1, a);
    step(900000); // past the settle time: the writeback of A starts
    rwts(1, a[0], a[1], a[2]);
    printf("%u rewrote it during its writeback\n", cycles);
    fill(0, b);
    rwts(1, b[0], b[1], b[2]);
    printf("%u wrote side 1 track 6 sector 14\n", cycles);
    sd_delay = 0;
    rwts(0, 0, 20, 0);
    step(2000000);
    expect(1, a, "rewrite during writeback");
    expect(0, b, "second sector during writeback");
    printf("PASS %u writes during a slow writeback reach the image\n", cycles);
}

// What Lisa OS does for a multi-block write with verify: write the blocks
// one RWTS at a time in 2:1 interleave order, then re-read every one at
// once. Any soft error on the re-read makes the OS spare the block.
static void verify_run(const char *what, const int (*s)[3], int n, int salt) {
    for (int i = 0; i < n; ++i) {
        fill(salt, s[i]);
        rwts(1, s[i][0], s[i][1], s[i][2]);
    }
    for (int i = 0; i < n; ++i) {
        rwts(0, s[i][0], s[i][1], s[i][2]);
        for (int j = 0; j < 12; ++j)
            if (peek(0x1f4 + j) != pattern(j + 600 + salt, s[i][0], s[i][1], s[i][2])) {
                fprintf(stderr, "%s: side %d track %d sector %d\n", what, s[i][0], s[i][1], s[i][2]);
                fail("verify tag");
            }
        for (int j = 0; j < 512; ++j)
            if (peek(0x200 + j) != pattern(j + salt, s[i][0], s[i][1], s[i][2])) {
                fprintf(stderr, "%s: side %d track %d sector %d\n", what, s[i][0], s[i][1], s[i][2]);
                fail("verify data");
            }
    }
    printf("%u %s: %d sectors written and re-read, soft errors so far %u\n",
           cycles, what, n, soft_errors);
}

static void verify_test() {
    allow_writes = true;
    sd_delay = getenv("SD_DELAY") ? atoi(getenv("SD_DELAY")) : 15000000;
    // The spare track (side 1 track 23) and a run inside one track.
    static const int one[][3] = {{1, 23, 0}, {1, 23, 2}, {1, 23, 4}, {1, 23, 6},
                                 {1, 23, 8}, {1, 23, 10}, {1, 23, 12}, {1, 23, 14}};
    // A run that crosses from track 9 to track 10 (21 sectors each).
    static const int cross[][3] = {{0, 9, 16}, {0, 9, 18}, {0, 9, 20}, {0, 9, 1},
                                   {0, 10, 0}, {0, 10, 2}, {0, 10, 4}, {0, 10, 6}};
    // Header block then the next one, written again straight away.
    static const int again[][3] = {{1, 10, 12}, {1, 10, 14}, {1, 10, 12}};
    unsigned before = soft_errors;
    rwts(0, 1, 23, 0);
    verify_run("one track", one, 8, 3);
    verify_run("one track again", one, 8, 4);
    verify_run("across tracks", cross, 8, 5);
    verify_run("rewrite", again, 3, 6);
    sd_delay = 0;
    rwts(0, 0, 20, 0);
    step(2000000);
    if (soft_errors != before) fail("soft errors on re-read after write (Lisa OS spares these)");
    printf("PASS %u written sectors re-read with no soft errors\n", cycles);
}

// verify_run's patterns with the OS's pre-seeks, plus the moves the
// scheduler makes between requests: flip to the other side of the same
// cylinder, and jump to a far track and back, each right after a write
// while that sector is still waiting to be written back.
static void seek_test() {
    allow_writes = true;
    sd_delay = getenv("SD_DELAY") ? atoi(getenv("SD_DELAY")) : 400000;
    if (!getenv("SD_RDELAY")) sd_rdelay = 8000;
    preseek = true;
    unsigned before = soft_errors;
    static const int one[][3] = {{1, 23, 0}, {1, 23, 2}, {1, 23, 4}, {1, 23, 6}};
    static const int cross[][3] = {{0, 9, 18}, {0, 9, 20}, {0, 9, 1}, {0, 10, 0}, {0, 10, 2}};
    static const int flip[][3] = {{1, 10, 12}, {0, 10, 12}, {1, 10, 14}, {0, 10, 14}};
    static const int jump[][3] = {{0, 12, 3}, {0, 30, 3}, {0, 12, 5}, {1, 40, 1}, {0, 12, 7}};
    // SEEK_CASE=jump (etc.) runs one case only.
    const char *only = getenv("SEEK_CASE");
    auto want = [&](const char *c) { return !only || !strcmp(only, c); };
    if (want("one")) verify_run("pre-seek one track", one, 4, 7);
    if (want("cross")) verify_run("pre-seek across tracks", cross, 5, 8);
    if (want("flip")) verify_run("pre-seek side flips", flip, 4, 9);
    if (want("jump")) verify_run("pre-seek far jumps", jump, 5, 10);
    // Write, then read straight back after a far pre-seek that the OS
    // abandons for this track (the seek is overtaken by the next RWTS).
    const int a[3] = {0, 15, 6};
    fill(11, a);
    rwts(1, a[0], a[1], a[2]);
    preseek = false;
    seek(0, 44);
    rwts(0, a[0], a[1], a[2]);
    for (int j = 0; j < 512; ++j)
        if (peek(0x200 + j) != pattern(j + 11, a[0], a[1], a[2])) fail("overtaken seek readback");
    sd_delay = 0;
    rwts(0, 0, 20, 0);
    step(2000000);
    if (soft_errors != before) fail("soft errors with pre-seeks (Lisa OS spares these)");
    printf("PASS %u writes and re-reads with OS pre-seeks, no soft errors\n", cycles);
}

static void write_test() {
    static const int targets[][3] = {{0, 2, 7}, {1, 30, 3}, {0, 45, 0}, {1, 0, 21}};
    allow_writes = true;
    unsigned before = writes;
    for (auto &t : targets) {
        for (int j = 0; j < 12; ++j) put(0x1f4 + j, pattern(j + 600, t[0], t[1], t[2]));
        for (int j = 0; j < 512; ++j) put(0x200 + j, pattern(j, t[0], t[1], t[2]));
        rwts(1, t[0], t[1], t[2]);
        printf("%u wrote side %d track %d sector %d\n", cycles, t[0], t[1], t[2]);
    }
    rwts(0, 0, 20, 0); // a far track, so any cached dirty sector is flushed
    step(2000000);
    printf("%u media writes %u\n", cycles, writes - before);
    for (auto &t : targets) {
        int k = twig_index(t[0], t[1], t[2]);
        for (int j = 0; j < 512; ++j)
            if (image[84 + 512 * k + j] != pattern(j, t[0], t[1], t[2])) {
                fprintf(stderr, "image data side %d track %d sector %d (index %d) byte %d\n",
                        t[0], t[1], t[2], k, j);
                locate(t[0], t[1], t[2]);
                fail("written data not in the image");
            }
        for (int j = 0; j < 12; ++j)
            if (image[871508 + 12 * k + j] != pattern(j + 600, t[0], t[1], t[2])) {
                fprintf(stderr, "image tag side %d track %d sector %d byte %d\n",
                        t[0], t[1], t[2], j);
                fail("written tag not in the image");
            }
    }
    for (auto &t : targets) {
        rwts(0, t[0], t[1], t[2]);
        for (int j = 0; j < 12; ++j)
            if (peek(0x1f4 + j) != pattern(j + 600, t[0], t[1], t[2])) fail("readback tag");
        for (int j = 0; j < 512; ++j)
            if (peek(0x200 + j) != pattern(j, t[0], t[1], t[2])) fail("readback data");
    }
    printf("PASS %u firmware writes reach the image and read back\n", cycles);
    race_test();

    // Lisa OS writes its last metadata and ejects at once. The pending sector
    // must reach the image even though no other track is read first.
    const int last[3] = {0, 10, 4};
    for (int j = 0; j < 12; ++j) put(0x1f4 + j, pattern(j + 600, last[0], last[1], last[2]));
    for (int j = 0; j < 512; ++j) put(0x200 + j, pattern(j, last[0], last[1], last[2]));
    rwts(1, last[0], last[1], last[2]);
    printf("%u wrote side 0 track 10 sector 4, ejecting\n", cycles);
    rwts(2, 0, 0, 0); // UNCLAMP
    step(20000000);
    int k = twig_index(last[0], last[1], last[2]);
    for (int j = 0; j < 512; ++j)
        if (image[84 + 512 * k + j] != pattern(j, last[0], last[1], last[2]))
            fail("sector written before eject was lost");
    printf("PASS %u sector written just before eject reached the image\n", cycles);
}

// RWTS op 3 with $FF at offset 7 confirms a whole-disk format.
// ROM 40 formats the timing track first, then every track. On A8, test
// one track and then the first track changes of a whole-disk format.
static void format_test() {
    allow_writes = true;
    cycle_cap = ~0ull;
    put(2, dut.upper ? 0x00 : 0x80);
    put(3, 0);
    put(4, 0);
    put(5, 0);
    put(6, 0);
    put(7, 0xff);
    if (!dut.twiggy) {
        // A8 ops 3 and 5 enter $1BDD. Op 5 verifies just this track ($1BF8).
        cycle_cap = total_cycles + 380000000;
        command(5, 0x81);
        unsigned last = 0;
        while (!dut.pb4) {
            tick();
            unsigned pc = dut.ma & 0x1fff;
            if (pc == last) continue;
            last = pc;
            if (pc == 0x1cb0 || pc == 0x1cfa || pc == 0x1d12)
                printf("%u A8 %04x sector=%d gap=%d count=%02x%02x retries=%d/%d bad=%d writes=%u\n",
                       cycles, pc, peek(0x34), peek(0x2b), peek(0x5d), peek(0x5c),
                       peek(0x26), peek(0x19), peek(0x1d0), writes);
        }
        printf("A8 format status %02x bad sectors %d\n", peek(8), peek(0x1d0));
        // Compare the entire synthetic tagged DC42, including bytes sharing
        // an SD block with a formatted sector. Zone 0 has 12 sectors/track.
        auto check_tracks = [](int tracks) {
            for (int i = 0; i < 419284; ++i) {
                bool cleared = (i >= 84 && i < 84 + tracks * 12 * 512) ||
                               (i >= 409684 && i < 409684 + tracks * 12 * 12);
                unsigned char expected = cleared ? 0 : (i ^ (i >> 8) ^ (i >> 16));
                if (image[i] != expected) {
                    printf("image offset %d expected %02x got %02x\n", i, expected, image[i]);
                    fail("Sony format image mismatch");
                }
            }
            printf("PASS Sony tracks 0 through %d blank, remaining image unchanged\n", tracks - 1);
        };
        check_tracks(1);
        if (peek(8) || peek(0x1d0)) fail("Sony track format failed");
        command(0xcc, 0x85);
        while (dut.pb4) tick();
        put(7, 0xff);
        command(3, 0x81);
        // At entry to the track 3 write routine, track 2 should be flushed.
        while (!dut.pb4) {
            tick();
            if (dut.ma == 0x1c78 && peek(0x35) == 3) break;
        }
        if (dut.pb4) fail("Sony disk format stopped early");
        check_tracks(3);
        return;
    }
    command(3, 0x81);
    // S1f7f stores each revolution count at D9a:D99 (ROM wants $494F-$49E6)
    // and counts its speed retries down in D9b.
    // Progress: iiob_side ($33) and iiob_trk ($35) as the ROM walks the disk.
    int tries = -1, where = -1;
    for (unsigned n = 0; !dut.pb4; n++) {
        if (dut.ma == 0xfffe || dut.ma == 0xfffc) fail("controller restarted before FDIR");
        tick();
        if ((n & 4095) != 0) continue;
        if (peek(0x9b) != tries) {
            tries = peek(0x9b);
            printf("%u revolution count %02x%02x, retries left %02x\n",
                   cycles, peek(0x9a), peek(0x99), tries);
        }
        if ((peek(0x33) << 8 | peek(0x35)) != where) {
            where = peek(0x33) << 8 | peek(0x35);
            printf("%llu formatting side %d track %d\n", total_cycles, where >> 8,
                   where & 0xff);
            fflush(stdout);
        }
    }
    printf("%u revolution count %02x%02x\n", cycles, peek(0x9a), peek(0x99));
    printf("%u format status %02x\n", cycles, peek(8));
    if (peek(8)) fail("format failed");
    printf("PASS %u ROM 40 formatted the disk\n", cycles);
    command(0xcc, 0x85);
    while (dut.pb4) tick();

    // Format writes zeroed tags and data (clr_data_buf). Read a sector in
    // several zones on both sides, then let the last writeback finish and
    // check the whole image.
    static const int probe[][3] = {{0, 0, 21}, {0, 22, 7}, {0, 45, 14},
                                   {1, 0, 0}, {1, 23, 5}, {1, 45, 9}};
    for (const auto &s : probe) {
        rwts(0, s[0], s[1], s[2]);
        for (int j = 0; j < 524; ++j)
            if (peek(0x1f4 + j)) {
                fprintf(stderr, "side %d track %d sector %d byte %d = %02x\n",
                        s[0], s[1], s[2], j, peek(0x1f4 + j));
                fail("formatted sector not blank");
            }
    }
    step(2000000);
    for (int k = 0; k < 1702; ++k) {
        for (int j = 0; j < 512; ++j)
            if (image[84 + 512 * k + j]) {
                fprintf(stderr, "image sector index %d data byte %d\n", k, j);
                fail("formatted image not blank");
            }
        for (int j = 0; j < 12; ++j)
            if (image[871508 + 12 * k + j]) {
                fprintf(stderr, "image sector index %d tag byte %d\n", k, j);
                fail("formatted image not blank");
            }
    }
    printf("%u formatted disk reads back blank, image all zero\n", cycles);

    // Lisa OS then writes the bad-block directory on the spare track (side 1
    // track 23): sector 13, then sector 0. Both must read back and reach
    // the image.
    static const int bbdir[][3] = {{1, 23, 13}, {1, 23, 0}};
    for (const auto &s : bbdir) {
        fill(0, s);
        rwts(1, s[0], s[1], s[2]);
    }
    rwts(0, 0, 20, 0);
    step(2000000);
    for (const auto &s : bbdir) expect(0, s, "bad-block directory");
    printf("PASS %u formatted disk reads back and takes the bad-block directory\n", cycles);
}

// The Twiggy eject button only asks. With the drive enabled, ROM 40 raises
// the drive's button interrupt and Lisa OS answers with an UNCLAMP; with the
// drive disabled, ROM 40 unclamps the disk by itself.
static void press_eject() {
    dut.eject = 1;
    step(200000);
    dut.eject = 0;
}
static void eject_test() {
    const int flag = dut.upper ? 0x02 : 0x20, clamped = dut.upper ? 0x25 : 0x27;
    press_eject();
    unsigned start = cycles;
    while (!(peek(0x2f) & flag)) {
        if (cycles - start > 100000000u) fail("no eject-button interrupt");
        step(10000);
    }
    printf("%u eject button interrupt %02x\n", cycles, peek(0x2f));
    command(0xff, 0x85);
    while (dut.pb4) tick();
    rwts(2, 0, 0, 0); // UNCLAMP, as Lisa OS does
    start = cycles;
    while (dut.present) {
        if (cycles - start > 200000000u) fail("unclamp did not eject");
        step(10000);
    }
    printf("PASS %u button, interrupt, unclamp: the disk is out\n", cycles);

    dut.mount = 1;
    tick();
    dut.mount = 0;
    // An enabled drive reports the insertion and waits for the OS's CLAMP.
    const int inserted = dut.upper ? 0x01 : 0x10;
    start = cycles;
    while (!(peek(0x2f) & inserted)) {
        if (cycles - start > 100000000u) fail("no disk-inserted interrupt");
        step(10000);
    }
    command(0xff, 0x85);
    while (dut.pb4) tick();
    rwts(9, 0, 0, 0); // CLAMP
    if (!peek(clamped)) fail("reinserted disk not clamped");
    printf("%u reinserted and clamped\n", cycles);
    command(dut.upper ? 0x08 : 0x80, 0x87); // disable the drive
    press_eject();
    start = cycles;
    while (dut.present) {
        if (cycles - start > 300000000u) fail("disabled drive did not eject");
        step(10000);
    }
    printf("PASS %u button on a disabled drive: ROM 40 ejected it\n", cycles);
}

int main(int argc, char **argv) {
    setbuf(stdout, nullptr);
    if (argc > 1 && !strcmp(argv[1], "upper")) { dut.upper = 1; --argc; ++argv; }
    bool race = argc > 1 && !strcmp(argv[1], "race");
    bool verify = argc > 1 && !strcmp(argv[1], "verify");
    bool seeks = argc > 1 && !strcmp(argv[1], "seek");
    bool format = argc > 1 && !strcmp(argv[1], "format");
    bool eject = argc > 1 && !strcmp(argv[1], "eject");
    bool write = race || verify || seeks || format || eject || (argc > 1 && !strcmp(argv[1], "write"));
    if (write) { --argc; ++argv; }
    dut.twiggy = !(argc > 1 && !strcmp(argv[1], "sony"));
    if ((dut.upper || (write && !format)) && !dut.twiggy) fail("upper and write are Twiggy only");
    if (argc > 1 && dut.twiggy) {
        FILE *f = fopen(argv[1], "rb");
        if (!f || fread(image, 1, sizeof image, f) != sizeof image || fgetc(f) != EOF)
            fail("expected a padded Twiggy DC42");
        fclose(f);
    } else {
        for (unsigned j = 0; j < sizeof image; ++j)
            image[j] = j ^ (j >> 8) ^ (j >> 16);
    }
    dut.dtrace = getenv("DRIVE_TRACE") != nullptr;
    if (getenv("SD_RDELAY")) sd_rdelay = atoi(getenv("SD_RDELAY"));
    dut.reset = 1;
    step(400);
    dut.reset = 0;
    dut.mount = 1;
    tick();
    dut.mount = 0;
    // ROM 40 sets $27 when the lower disk has been clamped, $25 for the upper.
    const int clamped = dut.upper ? 0x25 : 0x27;
    while (!dut.ready || (dut.twiggy && !peek(clamped))) step(10000);
    printf("%u ready ROM %02x\n", cycles, peek(0x18));
    step(100000);
    command(dut.upper ? 0x08 : 0x80, 0x86); // TWGBOOT: enable the boot drive
    command(0xff, 0x85);
    while (dut.pb4) tick();
    rwts(0, 0, 0, 0);
    for (int j = 0; j < 12; ++j)
        if (peek(0x1f4 + j) != image[(dut.twiggy ? 871508 : 409684) + j]) fail("tag mismatch");
    for (int j = 0; j < 512; ++j)
        if (peek(0x200 + j) != image[84 + j]) fail("data mismatch");
    printf("PASS %u %s sector zero, FDIR/PB4, tags and data\n", cycles, dut.upper ? "upper DR0" : "DR1");
    if (race) race_test();
    else if (verify) verify_test();
    else if (seeks) seek_test();
    else if (format) format_test();
    else if (eject) eject_test();
    else if (write) write_test();
    if (soft_errors) printf("soft errors reported: %u\n", soft_errors);
}
