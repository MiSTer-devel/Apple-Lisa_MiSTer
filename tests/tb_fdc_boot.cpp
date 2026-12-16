// See tests/fdc_boot.sh. Exercise the Rev H TWGBOOT / TWGREAD sequence.
#include "Vtb_fdc_boot.h"
#include <cstdio>
#include <cstdlib>
#include <cstring>

static Vtb_fdc_boot dut;
static unsigned char image[892928];
static unsigned cycles;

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

static void tick() {
    static bool prev_rd;
    static unsigned base;
    if (dut.wr) fail("unexpected media write");
    if (dut.rd && !prev_rd) {
        if (dut.lba > (dut.twiggy ? 1743 : 818)) fail("invalid SD block");
        base = dut.lba * 512;
        dut.ack = 1;
        dut.idx = 0;
    }
    prev_rd = dut.rd;
    if (dut.ack) {
        unsigned p = base + 2 * dut.idx;
        dut.word_in = image[p] | (image[p + 1] << 8);
    }
    dut.clk = 0;
    dut.eval();
    dut.clk = 1;
    dut.eval();
    if (dut.ack && ++dut.idx == 0) dut.ack = 0;
    if (++cycles > 480000000) fail("controller timeout");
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
    printf("%u accepted %02x\n", cycles, opcode);
}

int main(int argc, char **argv) {
    setbuf(stdout, nullptr);
    if (argc > 1 && !strcmp(argv[1], "upper")) { dut.upper = 1; --argc; ++argv; }
    dut.twiggy = !(argc > 1 && !strcmp(argv[1], "sony"));
    if (dut.upper && !dut.twiggy) fail("the upper drive is Twiggy only");
    if (argc > 1 && dut.twiggy) {
        FILE *f = fopen(argv[1], "rb");
        if (!f || fread(image, 1, sizeof image, f) != sizeof image || fgetc(f) != EOF)
            fail("expected a padded Twiggy DC42");
        fclose(f);
    } else {
        for (unsigned j = 0; j < sizeof image; ++j)
            image[j] = j ^ (j >> 8) ^ (j >> 16);
    }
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
    put(2, dut.upper ? 0x00 : 0x80); // DRV1 upper, DRV2 lower
    for (int j = 3; j <= 6; ++j) put(j, 0); // side, sector, track, speed
    command(0, 0x81);
    while (!dut.pb4) {
        // A8 drops DISK_DIAG during a normal read. Watch the actual vectors.
        if (dut.ma == 0xfffe || dut.ma == 0xfffc) fail("controller restarted before FDIR");
        tick();
    }
    if (peek(8)) fail("read error");
    command(0xcc, 0x85);
    while (dut.pb4) tick();
    for (int j = 0; j < 12; ++j)
        if (peek(0x1f4 + j) != image[(dut.twiggy ? 871508 : 409684) + j]) fail("tag mismatch");
    for (int j = 0; j < 512; ++j)
        if (peek(0x200 + j) != image[84 + j]) fail("data mismatch");
    printf("PASS %u %s sector zero, FDIR/PB4, tags and data\n", cycles, dut.upper ? "upper DR0" : "DR1");
}
