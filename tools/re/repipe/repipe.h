// repipe.h -- the RealityEngine reference model: the CP (cp.c), the GEs (ge.c, i860.c), the GEF
// output conversion (gefconv.c), the replay of an MPG trace (pipe.c: repipe.exe) and the raster
// and display (raster.c: rerast.exe).  The emulator's translated pipe (gfx/) is checked against
// it record for record and pixel for pixel (tools/re/regress.py).  Slow and explicit: a rule, its
// evidence and its label (GUESS, INFERRED, FITTED ...) are written next to the code that applies
// it.  A change to the model goes here first, then into the emulator.
#pragma once
#include <stdint.h>
#include <stddef.h>
#include <setjmp.h>
#include <stdio.h>

typedef unsigned __int128 u128;
#define M32 0xffffffffu

// ---- i860.c ----
typedef struct {                // Val: a floating value in flight, a double or raw bits
    double x;
    uint8_t dbl, israw;
    uint64_t raw;
} Val;

typedef struct {                // a pfld result in the load pipeline (n words; n = 0: None)
    int n;
    uint32_t w[4];
} LoadSlot;

struct GE;

typedef struct I860 {
    uint32_t r[32], f[32], cr[12];
    int cc, lcc, sc;
    Val KR, KI, T;
    Val apipe[3], mpipe[3], gpipe;
    LoadSlot lpipe[3];
    uint64_t merge;
    uint32_t pc;
    int dual, enter_dual, leave_dual;
    int pend;                   // a delayed branch's delay unit blocked (i860_step): when run again
    uint32_t pend_t;            //   it is that unit, then the branch to pend_t, not the branch again
    uint64_t icount;
    int snap;                   // executing a pair: register reads see the snapshot
    uint32_t snap_r[32], snap_f[32];
    int snap_cc;
    struct GE *ge;              // memory: ge.c
    void (*trace)(void *ctx, uint32_t pc, uint32_t w);   // each instruction before it runs (--steps)
    void *trace_ctx;
} I860;

void i860_init(I860 *c, struct GE *ge);
void i860_step(I860 *c);        // may longjmp to the GE's idle point (ge.c)
uint64_t i860_val_bits(Val v);
_Noreturn void halt(const char *fmt, ...);

// ---- ge.c ----
#define DRAM_BASE 0xFFE00000u
#define PB_TOP 0xFFFFFF80u
#define DRAM_SIZE 0x200000u
#define GRAM_SIZE 0x8000u
#define GEF_BASE 0x01000000u
#define GEF_SIZE 0x2000u
#define GE_TABLE_BASE 0x03400000u       // SGI's lookup tables (gemem.h; ge.c): 4 MiB of virtual
#define GE_TABLE_SIZE 0x400000u         // addresses over the 64 KiB of DRAM at GE_TABLE_DRAM, 64
#define GE_TABLE_DRAM 0xFFFE8000u       // times (gfx/gfx.inc has the same; RING_* until
#define GE_TABLE_MASK 0xFFFFu           // 2026-11-30, the base SGI's name, the rest ours)
#define GE_HEAP_BASE 0xFFC00000u        // the eight 256 KiB windows (gemem.h's heap segments):
#define GE_HEAP_TOTAL_SIZE 0x200000u    // the one range translated through ge.u's page tables
                                        // (ge.c window(); gfx/gfx.inc has the same; SGI's names)
#define GE_TRAP_HANDLER 0xFFFFFF00u     // where a trap goes (i860.c; i860jit.asm BR_TRAP)

extern long repipe_cmd;         // the FIFO command being replayed (ge.c's REPIPE_PACKETS log)
typedef struct {                // a packet: the slots the CP set (mask) and their words; its
    uint32_t cmd, mask;         // stream entries, and the CP's default command (ge.c pop)
    uint32_t entries, defcmd;
    uint32_t w[32];
} Packet;

typedef struct {                // GE log entry: an MMIO access
    uint8_t w, n;
    uint32_t a, v;
} LogEnt;

typedef struct GE {
    I860 cpu;
    uint8_t *mem;               // DRAM_SIZE
    uint8_t gram[GRAM_SIZE];
    uint8_t gef[GEF_SIZE];
    Packet *q; size_t qhead, qn, qcap;   // the packet queue (ring)
    uint32_t cmd;
    LogEnt *log; size_t nlog, logcap;
    jmp_buf idle;               // where a blocking access returns to (ge_run's setjmp)
    uint32_t tci[3]; size_t tci_at; int tci_on;   // a copy's RW_TC_KIND, _ORG and _END, told at its
                                // 0x220 by GE 0 before its log entry tci_at (ge.c pop; pipe.c run_ge)
} GE;

GE *ge_new(void);
void ge_free(GE *g);
void ge_send(GE *g, const Packet *p);
uint64_t ge_run(GE *g, uint64_t limit);
uint32_t ge_fetch(GE *g, uint32_t a);
uint32_t ge_read(GE *g, uint32_t a, int n);
void ge_write(GE *g, uint32_t a, int n, uint32_t v);
int ge_would_block(GE *g, uint32_t a, int n);
_Noreturn void ge_idle(GE *g);

// ---- gefconv.c ----
typedef void (*GefSink)(void *ctx, int side, int reg, uint64_t w48);
typedef struct {
    GefSink sink; void *ctx;
    uint64_t reg;
    int pend; uint32_t pa, pv;
} GEFOut;
void gef_feed(GEFOut *o, uint32_t a, uint32_t v);
void gef_flush(GEFOut *o);
int gef_convert(uint64_t *reg, int code, double x, uint64_t bits, int mask);   // 0: a code not modelled

// ---- cp.c ----
typedef struct CP CP;
CP *cp_new(const uint32_t *image, size_t nwords, GE **ges, int nge);
void cp_free(CP *c);
void cp_store(CP *c, uint32_t offset, uint32_t data);
uint64_t cp_run(CP *c);
void cp_readback(CP *c, int64_t x0, int64_t x1, int64_t y0, int64_t y1, int kind);
int ms_samples(const uint32_t *pt, int *c8);      // util.c: a pixel's samples, by the passthroughs
uint32_t rd_prog(const uint32_t *pt);             // a read's program (its first word)
int rdkind(const uint32_t *pt);                   // what a read returns (cp.c rbentry)
int cp_fifo_empty(CP *c);
void cp_set_on_send(CP *c, void (*f)(void *ctx, int g), void *ctx);

// ---- pipe.c: the GEs' output bus (gfx/pipe.asm has the same) ----
extern int repipe_bus;          // 1: the GEs take turns on the output bus; 0: their output goes out
                                // as it comes (--nobus, getest's GETEST_NOBUS), and the CP's hold
int bus_unstick(void);          // the CP needs a read's pixels and none have come: every queue
                                // goes out (1: one had output waiting)

// ---- cmdlog.c: per-command relationships, CP -> GE -> GEF -> raster (repipe --cmdlog) ----
extern int cmdlog_on;           // the hooks below are called only when set
extern int cmdlog_feeding;      // the CP's entries come from the GEs' FeedCP
extern FILE *cmdlog_seq;        // --cmdseq: every command, in order (needs stdio.h)
void cmdlog_dispatch(uint32_t tag, int inband, uint32_t state, uint32_t idx, int pc, uint32_t first, const uint32_t *reg);
void cmdlog_word(uint32_t v);   // the handler consumed a FIFO word
void cmdlog_packet(uint32_t cmd, uint32_t mask, int all);
void cmdlog_gemem(uint32_t a);  // a GE wrote its DRAM or GEF RAM
void cmdlog_mmio(uint32_t a);   // a GE wrote its MMIO window (GEF registers, output stores)
void cmdlog_tb(int side, int reg, uint64_t w48);   // a converted word reached the raster / MPG side
void cmdlog_flush(const uint32_t *reg);
void cmdlog_image(const uint32_t *w, size_t n);   // the CP starts with this ucode
void cmdlog_write(const char *path, const uint32_t *reg);
const uint32_t *cp_regs(CP *c);
