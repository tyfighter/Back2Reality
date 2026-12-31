// ge.c -- one RealityEngine geometry engine: i860 + 2 MiB DRAM + a GEF model that only
// does what the code has shown so far (all of it INFERRED):
//   0x00000000-0x00007fff  32 KiB of RAM in the GEF (GUESS: the full ucode ge.u keeps variables
//               here with r0-relative addressing - its dispatch table pointer at 0x3824, the X
//               foreground mode at 0x1314 - so it must read back what was stored; its polygon
//               code works at 0x4000-0x42ff, so more than 16 KiB).  The first 256
//               bytes at 0x0000 are the same as 0x2000-0x20ff (canon()); special places there:
//   0x00002000  Command: read = the next packet's command (blocks -> Idle when none is queued);
//               popping a packet writes the slots the CP set in it to 0x2080 + 4n (the others
//               keep what they had: it is the packet buffer, a RAM)
//   0x00002004  Nop: reads 0xa0000000, an i860 nop (the diags' GEFRegs table)
//   0x00002080+4n  packet slot n: the packet buffer, also at 0x80 + 4n (GUESS: the GE8prom
//               bootstrap reads its packet at 0xb8/0xbc/0xc0 = slots 14/15/16, and the diags'
//               packet programs end with `bri r0`).  The GE executes from the window: after a
//               reset it sits at address 0, where a fetch returns the next packet's command as
//               the instruction (blocking like a Command read) and the delay slot at 4 is the
//               Nop.  The CP sends 0x6800001f (`br +0x80`) as the command of a packet-buffer
//               program, so the GE runs slots 0.. from 0x80 and comes back to 0 when done.
//               Fetches are not logged.
//   0xffffff80+4n  packet slot n again, for loads and stores (logged as 0x2080 + 4n), while
//               GEF Mode bit 3 is set (its reset value 8): the diags' PB_PIO Random Packet
//               program loads slot 8 from -96(r0) after a reset; their DRAM tests write Mode 0
//               first and want DRAM there, and ge.u writes 0x10 (GUESS that fetches don't see
//               it: nothing runs there)
//   Accesses to 0x2000-0x20ff (and their 0x00-0xff aliases) are logged like MMIO; ge.u's
//   variables elsewhere in the window are not.
//   0x00002008  the command of the packet last popped (GUESS: the diags' packet-buffer register
//               test ge_pbregs.u expects 0x6800001f there)
//   0x01000000-0x01001fff  GEF control registers (diags GEFRegs table): logged; they read back
//               what was written; reset values are the diags' GEFRegs table's (Mode 8, DRAM
//               Control 0x180, ...; ge_pbregs.u and PB_PIO's Reset test check them)
//   0x02000000+  output stores: addr = 0x2000000 | 0x10000 (MPG side) | fmt[15:10] | reg<<3;
//               MPG-side 0x72 (Output Control) also lands in GEF register 0xc, & 0x77f0f (the
//               diags' GEF_PIO Walk OUTCTL reads it back there)
//   0x03400000-0x037fffff  the lookup tables (SGI's GE_TABLE_BASE): DRAM 0xfffe8000 +
//               (addr & 0xffff), 64 KiB 64 times over, as ge.u's own page tables map it
//               (sub_FFEA9560; docs/re-ge.md).  Its lighting table is there.  The addresses
//               here are ge.u's virtual ones, which its page tables map once, at start.
//   0xffc00000-0xffdfffff  ge.u's eight 256 KiB windows (SGI's GE_HEAP_BASE), the one range that
//               changes: GE_PAGEKEY (p.hi 20) maps pool pages into a window through ge.u's trap
//               (i860.c).  Only this range is translated, through the directory and tables in DRAM
//               (window()); every other address is taken as ge.u's map has it.
// Every MMIO access is recorded in the GE's log as (write flag, size, addr, value): LogEnt.
//
// A blocking access (the Command register with no packet queued, or a pair whose core half would
// read it) longjmps to ge_run's setjmp, leaving the state as an exception would: what ran before
// the access stays done, and the instruction runs again whole when the GE is run next.
#include "repipe.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define NOP 0xa0000000u

static uint32_t canon(uint32_t a) { return a < 0x100 ? a | 0x2000 : a; }
// the lookup tables (see the map above): the DRAM address under them, any other address as it is
static uint32_t ring(uint32_t a) {
    return a - GE_TABLE_BASE < GE_TABLE_SIZE ? GE_TABLE_DRAM + (a & GE_TABLE_MASK) : a;
}
static uint32_t rd(const uint8_t *p, int n) { uint32_t v = 0; for (int i = 0; i < n; i++) v |= (uint32_t)p[i] << (8 * i); return v; }
static void wr(uint8_t *p, int n, uint32_t v) { for (int i = 0; i < n; i++) p[i] = (uint8_t)(v >> (8 * i)); }

// The windows (GE_HEAP_BASE): the DRAM address ge.u's page tables give a, or a itself.  DIRBASE's
// ATE (bit 0) on, the directory entry for a's 4 MiB, then the table's entry for its page (i860
// Programmer's Reference, May 1991, Figure 4-5: bit 0 present, 0x80 in a directory entry a 4 MiB
// page), each read from DRAM as the hardware would.  A page that isn't present or isn't DRAM stays
// a window address, which reads 0 and is logged, as every one did before 2026-12-03: at start ge.u
// puts every window page on physical page 0 (docs/re-ge.md "ge.u's page tables"), and GE_PAGEKEY's
// unmap puts it back there.  A missing page doesn't trap: ge.u touches a window only once mapped.
static uint32_t window(GE *g, uint32_t a)
{
    uint32_t db = g->cpu.cr[2], e, pa;
    if (a - GE_HEAP_BASE >= GE_HEAP_TOTAL_SIZE || !(db & 1)) return a;
    uint32_t d = (db & ~0xfffu) | (a >> 22) << 2;
    if (d < DRAM_BASE || !((e = rd(g->mem + (d - DRAM_BASE), 4)) & 1)) return a;
    if (e & 0x80) pa = (e & 0xffc00000u) | (a & 0x3fffff);
    else {
        uint32_t t = (e & ~0xfffu) | ((a >> 12) & 0x3ff) << 2;
        if (t < DRAM_BASE || !((e = rd(g->mem + (t - DRAM_BASE), 4)) & 1)) return a;
        pa = (e & ~0xfffu) | (a & 0xfff);
    }
    return pa >= DRAM_BASE ? pa : a;
}

GE *ge_new(void)
{
    GE *g = calloc(1, sizeof *g);
    g->mem = calloc(1, DRAM_SIZE);
    i860_init(&g->cpu, g);
    static const uint32_t reset[][2] = {{0x8, 8}, {0x18, 0x180}, {0x24, 1}, {0x1024, 0x3000000}};
    for (int i = 0; i < 4; i++) wr(g->gef + reset[i][0], 4, reset[i][1]);
    return g;
}

void ge_free(GE *g) { free(g->mem); free(g->q); free(g->log); free(g); }

// REPIPE_PACKETS set: the last packets sent to the GEs (with the FIFO command being replayed),
// printed when the model halts
long repipe_cmd;
#define PK_RING 64
static struct { GE *g; long cmd; Packet p; } pk_ring[PK_RING];
static unsigned pk_n; static int pk_on = -1;
static void pk_dump(void)
{
    for (unsigned k = pk_n > PK_RING ? pk_n - PK_RING : 0; k < pk_n; k++) {
        Packet *p = &pk_ring[k % PK_RING].p;
        fprintf(stderr, "  cmd %ld  ge %p  %08x mask %08x:", pk_ring[k % PK_RING].cmd, (void *)pk_ring[k % PK_RING].g, p->cmd, p->mask);
        for (int i = 0; i < 32; i++) if (p->mask >> i & 1) fprintf(stderr, " %d=%08x", i, p->w[i]);
        fprintf(stderr, "%c", 10);
    }
}

void ge_send(GE *g, const Packet *p)
{
    if (pk_on < 0) { pk_on = getenv("REPIPE_PACKETS") != NULL; if (pk_on) atexit(pk_dump); }
    if (pk_on) { unsigned k = pk_n++ % PK_RING; pk_ring[k].g = g; pk_ring[k].cmd = repipe_cmd; pk_ring[k].p = *p; }
    if (g->qn == g->qcap) {                     // (grow the ring, unrolled)
        size_t nc = g->qcap ? 2 * g->qcap : 64;
        Packet *nq = malloc(nc * sizeof *nq);
        for (size_t i = 0; i < g->qn; i++) nq[i] = g->q[(g->qhead + i) % (g->qcap ? g->qcap : 1)];
        free(g->q); g->q = nq; g->qcap = nc; g->qhead = 0;
    }
    g->q[(g->qhead + g->qn) % g->qcap] = *p;
    g->qn++;
}

_Noreturn void ge_idle(GE *g) { longjmp(g->idle, 1); }

static uint32_t pop(GE *g)
{
    if (!g->qn) ge_idle(g);
    Packet *p = &g->q[g->qhead];
    g->qhead = (g->qhead + 1) % g->qcap; g->qn--;
    g->cmd = p->cmd;
    for (int i = 0; i < 32; i++)
        if (p->mask >> i & 1) wr(g->gram + 0x2080 + 4 * i, 4, p->w[i]);
    wr(g->gram + 0x2008, 4, p->cmd);
    wr(g->gram + 0x2010, 4, p->entries);        // GEF_PBPIXCNT: the pixels (64-bit entries) the CP's stream
    wr(g->gef + 0x1000, 4, p->defcmd);          // writes put into it, and GEF_PBDEFCMD: its default command.
                                                // ge.u's context save reads both (cp.c suspend)
    if (p->cmd == 0x220) {                      // a copy into texture memory: GE 0 of one that is made
        uint32_t s[32];                         // tells the raster stage its kind and place, before
        memcpy(s, g->gram + 0x2080, sizeof s);  // anything it sends for it (gfx/i860jit.asm tc_info:
        if (!s[0] && !s[0x0f]) {                // the slots; raster.c tex_copy)
            g->tci[0] = (s[8] & 15) | (s[0x10] & 15) << 4 | (s[6] & 0xfff) << 8 | (s[7] & 0xfff) << 20;
            g->tci[1] = (s[9] & 0xffff) | s[0x0a] << 16;
            g->tci[2] = (s[0x0b] & 0xffff) | s[0x0c] << 16;
            g->tci_at = g->nlog; g->tci_on = 1;
        }
    }
    return p->cmd;
}

int ge_would_block(GE *g, uint32_t a, int n)
{
    return n == 4 && canon(a) == 0x2000 && !g->qn && !(a >= PB_TOP && (g->gef[8] & 8));
}

static void logit(GE *g, int w, uint32_t a, int n, uint32_t v)
{
    if (g->nlog == g->logcap) {
        g->logcap = g->logcap ? 2 * g->logcap : 4096;
        g->log = realloc(g->log, g->logcap * sizeof *g->log);
    }
    LogEnt *e = &g->log[g->nlog++];
    e->w = (uint8_t)w; e->n = (uint8_t)n; e->a = a; e->v = v;
}

uint32_t ge_fetch(GE *g, uint32_t a)
{
    if (a >= DRAM_BASE) return rd(g->mem + (a - DRAM_BASE), 4);
    if (a < GRAM_SIZE) {
        uint32_t o = canon(a);
        if (o == 0x2000) return pop(g);
        if (o == 0x2004) return NOP;
        return rd(g->gram + o, 4);
    }
    halt("fetch outside memory at %08x", a);
}

uint32_t ge_read(GE *g, uint32_t a, int n)
{
    uint32_t v;
    a = ring(window(g, a));
    if (a >= PB_TOP && (g->gef[8] & 8)) a = a - PB_TOP + 0x2080;
    if (a >= DRAM_BASE) {
        uint32_t o = a - DRAM_BASE;
        return o + n <= DRAM_SIZE ? rd(g->mem + o, n) : 0;
    }
    if (a < GRAM_SIZE) {
        uint32_t o = canon(a);
        if (o == 0x2000 && n == 4) v = pop(g);
        else if (o == 0x2004 && n == 4) v = NOP;
        else v = rd(g->gram + o, n);
        if (!(o >= 0x2000 && o < 0x2100)) return v;
    } else if (a >= GEF_BASE && a < GEF_BASE + GEF_SIZE) v = rd(g->gef + (a - GEF_BASE), n);
    else v = 0;
    logit(g, 0, a, n, v);
    return v;
}

void ge_write(GE *g, uint32_t a, int n, uint32_t v)
{
    a = ring(window(g, a));
    if (a >= PB_TOP && (g->gef[8] & 8)) a = a - PB_TOP + 0x2080;
    if (a >= DRAM_BASE) {
        uint32_t o = a - DRAM_BASE;
        if (o + n <= DRAM_SIZE) wr(g->mem + o, n, v);
        if (cmdlog_on) cmdlog_gemem(a);
        return;
    }
    if (a < GRAM_SIZE) {
        uint32_t o = canon(a);
        wr(g->gram + o, n, v);
        if (!(o >= 0x2000 && o < 0x2100)) { if (cmdlog_on) cmdlog_gemem(o); return; }
    } else if (a >= GEF_BASE && a < GEF_BASE + GEF_SIZE) wr(g->gef + (a - GEF_BASE), n, v);
    else if ((a & 0xff010000) == 0x02010000 && ((a >> 3) & 0x7f) == 0x72)
        wr(g->gef + 0xc, 4, v & 0x77f0f);       // (Output Control reads back)
    if (cmdlog_on) cmdlog_mmio(a);
    static int watch = -2;                      // REPIPE_WATCHOUT=RR (hex): each output store to
    if (watch == -2) watch = getenv("REPIPE_WATCHOUT") ? (int)strtol(getenv("REPIPE_WATCHOUT"), NULL, 16) : -1;
    if (watch >= 0 && (a & 0xff000000) == 0x02000000 && ((a >> 3) & 0x7f) == (uint32_t)watch)   // raster register RR,
        fprintf(stderr, "watch pc %08x a %08x v %08x r16 %08x r1 %08x\n", g->cpu.pc, a, v, g->cpu.r[16], g->cpu.r[1]);   // with the GE's pc (debugging)
    logit(g, 1, a, n, v);
}

// run until the GE blocks on an empty command queue; returns the instructions run
uint64_t ge_run(GE *g, uint64_t limit)
{
    I860 *c = &g->cpu;
    volatile uint64_t start = c->icount;
    if (setjmp(g->idle)) return c->icount - start;
    static int tr = -1, trr; static uint32_t tlo, thi; static long tleft, tfrom;   // REPIPE_TRACEPC=
    if (tr < 0) {                               // lo,hi[,n[,K]]: each instruction in [lo, hi)
        char *e = getenv("REPIPE_TRACEPC");     // with the f registers and pipes, the first n
        tr = e != NULL;                         // (400) from FIFO command K on (debugging)
        trr = getenv("REPIPE_TRACER") != NULL;
        if (e) {
            tlo = (uint32_t)strtoul(e, &e, 16); thi = (uint32_t)strtoul(e + 1, &e, 16);
            tleft = *e ? strtol(e + 1, &e, 10) : 400; tfrom = *e ? atol(e + 1) : 0;
        }
    }
    while (c->icount - start < limit) {
        if (tr && tleft > 0 && c->pc >= tlo && c->pc < thi && repipe_cmd >= tfrom) {
            tleft--;
            fprintf(stderr, "pc %08x %08x KR %08x T %08x A %08x %08x %08x M %08x %08x %08x |", c->pc, ge_fetch(g, c->pc),
                    (uint32_t)i860_val_bits(c->KR), (uint32_t)i860_val_bits(c->T),
                    (uint32_t)i860_val_bits(c->apipe[0]), (uint32_t)i860_val_bits(c->apipe[1]), (uint32_t)i860_val_bits(c->apipe[2]),
                    (uint32_t)i860_val_bits(c->mpipe[0]), (uint32_t)i860_val_bits(c->mpipe[1]), (uint32_t)i860_val_bits(c->mpipe[2]));
            if (trr) {                          // REPIPE_TRACER: the integer registers too, before
                fprintf(stderr, " R %ld %08x", repipe_cmd, (uint32_t)(uintptr_t)g);   // the '|', after
                                                // the FIFO command and the GE (debugging)
                for (int k = 0; k < 32; k++) fprintf(stderr, " %08x", c->r[k]);
                fprintf(stderr, " |");
            }
            for (int k = 0; k < 32; k++) fprintf(stderr, " %08x", c->f[k]);
            fprintf(stderr, "\n");
        }
        i860_step(c);
    }
    halt("limit at %08x", c->pc);
}
