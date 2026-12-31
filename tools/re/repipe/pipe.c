// pipe.c -- repipe.exe: replay an emulator MPG trace through the CP and
// GE models and write the golden result file (and the raster stream); the injection experiments;
// the state comparisons that find where the emulator's pipe parts from the model; the GEF
// conversion vectors.
//
//   repipe trace.mpgtrace golden.bin [--rast out.rast] [--nobus]
//       every GEF access of every GE as 16-byte records (kind | size << 8, address, value, GE),
//       then GE 0's final state (marker, icount, pc, mode; r[32]; f[32]; cc, lcc, sc); getest -t
//       must write the same.  golden.bin "-" writes none.  The .rast: the GEs'
//       output stores (address | GE << 28, value) in the output bus's order (below) and the VC
//       writes (0x0F000000 | address, value).  --nobus: no output bus, as getest's GETEST_NOBUS.
//   repipe trace.mpgtrace - --inject K script.txt [--rast out.rast] [--prim V] [--tag T] [--whole]
//       replay up to the trace's K-th polygon (u.lo 04 = V, default 1: bgnpolygon; newtoy's
//       triangles begin with 3; with --tag, the K-th command of tag T, any words: OpenGL's
//       primitives aren't u.lo 04), then feed the pipe script.txt's FIFO
//       commands: a line "TAG word..." (tag and words hex, or a word with a '.' as a single), or
//       "mark".  Prints, for every XY_Poly the GEs write after that, "poly GE <word>", the raster
//       registers written since the last mark ("reg RR <word>") and the drawing GE's vertex table
//       (GEF RAM 0x3880 + 0x80 k: "vtx k" and 32 words of bits); "mark" lines are echoed.  The
//       .rast holds only what the script made (rerast --polys decodes it); with --whole, the
//       replay before it too (rerast draws the injected commands over the trace's own state).
//   repipe trace.mpgtrace - --cmdlog out.txt
//       what each command did, CP -> GE -> GEF -> raster, one line per command (cmdlog.c)
//   repipe trace.mpgtrace - --cmdseq out.txt
//       every command in order, with its words (cmdlog.c); both may be given
//   repipe --states trace.mpgtrace st.bin
//   repipe --steps trace.mpgtrace K steps.bin [K2]
//       a one-GE walk of the trace (the CP, nothing fed back) against getest -t's per-command
//       states / getest -s's per-unit states (see getest.asm): the first difference.
//   repipe --gefvec conv.in out.bin      SGI's conversion vectors as a GE store stream
//                                        with the expected words, for getest -g
//   repipe --gefcheck conv.in conv.out   gefconv.c against SGI's expected words (all 626)
//
// The replay:
//   - The CP and GE start empty and get their code the way the hardware does, from the trace.
//     Only the CP's own ucode load is done here (p.hi f7: CP word address, word count, raw words
//     -> the CP image), since what does it in the hardware isn't modelled.  Everything else goes
//     through the CP model, which builds the GE packets: the GE bootstrap (p.hi 03), loads (05)
//     and GOTO (04) run the GE8prom bootstrap from the GE's packet buffer (ge.c), the rest are
//     ordinary GE commands.  Commands before the CP ucode is loaded are dropped, as a dead pipe
//     would.  An MPG RESET (register 0x008 written with bit 0 set) resets both: the GE waits at
//     address 0 again and the CP starts over, but its ucode RAM keeps what was loaded (the diags
//     load cpdiags.u, then reset, then use it).
//   - The GEs: as many as the trace's first read of the board's own register says, one when there is
//     none: the MPG's UBUS_STATUS (0x758, bits 2:0: 7 = 8 GEs, 6 = 4, 5 = 2, 1 = 1; venice_mpg.h),
//     or, in an Onyx's trace (sys/fcg.asm), which begins with a read of its board's ID, the FCG's
//     0xa818 (bits 6:4: 7 = 12, 5 = 8, ...; venice_fcg.h).  Each runs as soon as the CP
//     sends it a packet, until it waits again (so the output comes in the order the packets were
//     dealt), with its own GEF output register.  What the GEs send back into the pipe:
//       - MPG-side 0x11 (FeedCP) words, then 0x12 (FeedCPEnd): FIFO entries for the CP - the first
//         word is a command, the rest its data, FeedCPEnd's word the last (GUESS: ge.u's copies
//         feed the CP u.hi 83 this way, with the width in 10-pixel leaps - 1, then rows - 1 >> 8)
//       - a raster read, passthrough 0x4194 = 0xC, 0xD or 0xE (bit 3) with 0x4196 = 1: the
//         rectangle 0x4190..0x4193 (x interleaved, whole leaps) streams back to the CP (cp.c
//         readback)
//     Their output takes turns on the output bus (run_ge, bus_put: "The output bus" below), so
//     what comes back into the pipe comes when the bus reaches its GE.
//   - Events: a FIFO command with the data words after it (tag-0 stores right after a FIFO event
//     join it), a RESET, a VC write; the pipe runs once each command is stored.
#include "repipe.h"
#include <ctype.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum { K_FIFO = 1, K_RWRITE = 2, K_RREAD = 3, K_VCWRITE = 4 };

static FILE *gold, *rast;
static uint32_t inj_prim = 1;                  // --prim: the u.lo 04 word that counts
static int inj_tag = -1;                        // --tag: count this tag's commands instead
static const char *cmdlog_path;                 // --cmdlog: per-command relationships (cmdlog.c)
static const char *inj_rast;                    // --inject: the .rast opens at the polygon
static int inj_whole;                           // --whole: ... or at the start (the model then has
                                                // the trace's state for drawing what's injected)
static uint8_t *obuf; static size_t on, ocap;
static void out16(uint32_t a, uint32_t b, uint32_t c, uint32_t d)
{
    if (!gold) return;
    if (on + 16 > ocap) { if (on) fwrite(obuf, 1, on, gold); on = 0; if (!ocap) { ocap = 1 << 22; obuf = malloc(ocap); } }
    uint32_t w[4] = {a, b, c, d}; memcpy(obuf + on, w, 16); on += 16;
}
static uint8_t *rbuf; static size_t rn, rcap;
static void rast8(uint32_t a, uint32_t v)
{
    if (!rast) return;
    if (rn + 8 > rcap) { if (rn) fwrite(rbuf, 1, rn, rast); rn = 0; if (!rcap) { rcap = 1 << 22; rbuf = malloc(rcap); } }
    uint32_t w[2] = {a, v}; memcpy(rbuf + rn, w, 8); rn += 8;
}

// ---- the trace ----
static uint32_t *rec; static size_t nrec;
static void load_trace(const char *path)
{
    FILE *f = fopen(path, "rb");
    if (!f) halt("can't open %s", path);
    fseek(f, 0, SEEK_END); long long sz = _ftelli64(f); fseek(f, 0, SEEK_SET);
    nrec = (size_t)(sz / 8);
    rec = malloc(nrec * 8 + 8);
    if (fread(rec, 8, nrec, f) != nrec) halt("short read of %s", path);
    fclose(f);
}
enum { GES = 12 };                              // at most (gfx/gfx.inc's GE_MAX)
static int ge_count(void)                       // the first read of the board's register says how many
{
    static const int mpg[8] = {1, 1, 1, 1, 1, 2, 4, 8}, fcg[8] = {1, 1, 2, 4, 6, 8, 10, 12};
    int onyx = nrec && rec[0] >> 28 == K_RREAD && !(rec[0] & 0xffffff) && rec[1] == 0xee180000;
    uint32_t reg = onyx ? 0xa818 : 0x758;
    for (size_t i = 0; i < nrec; i++)
        if (rec[2 * i] >> 28 == K_RREAD && (rec[2 * i] & 0xffffff) == reg)
            return onyx ? fcg[rec[2 * i + 1] >> 4 & 7] : mpg[rec[2 * i + 1] & 7];
    return 1;
}

// the trace's events: a FIFO command and its data words (tag-0 stores right after a
// FIFO event join it; records that aren't events don't break the run), a RESET, a VC write
typedef struct { int kind; uint32_t tag, off, v; uint32_t *w; size_t nw; } Event;   // kind: 1 fifo 2 reset 3 vc
static size_t ev_i;
static uint32_t *evw; static size_t evcap;
static int next_event(Event *e)
{
    while (ev_i < nrec) {
        uint32_t a = rec[2 * ev_i], v = rec[2 * ev_i + 1];
        int k = a >> 28; uint32_t off = a & 0xffffff;
        if (k == K_VCWRITE) { ev_i++; e->kind = 3; e->off = off; e->v = v; return 1; }
        if (k == K_RWRITE && off == 0x008 && (v & 1)) { ev_i++; e->kind = 2; return 1; }
        if (k != K_FIFO) { ev_i++; continue; }
        if (!evcap) { evcap = 4096; evw = malloc(evcap * 4); }
        e->kind = 1; e->tag = (off >> 3) & 0x3ff; e->nw = 0; evw[e->nw++] = v; ev_i++;
        while (ev_i < nrec) {
            uint32_t a2 = rec[2 * ev_i]; int k2 = a2 >> 28; uint32_t o2 = a2 & 0xffffff;
            if (k2 == K_FIFO && ((o2 >> 3) & 0x3ff) == 0) {
                if (e->nw == evcap) { evcap *= 2; evw = realloc(evw, evcap * 4); }
                evw[e->nw++] = rec[2 * ev_i + 1]; ev_i++; continue;
            }
            if (k2 == K_FIFO || k2 == K_VCWRITE || (k2 == K_RWRITE && o2 == 0x008 && (rec[2 * ev_i + 1] & 1))) break;
            ev_i++;
        }
        e->w = evw;
        return 1;
    }
    return 0;
}

static uint32_t *img; static size_t nimg;      // the CP's ucode RAM (p.hi F7 loads it)
static void ucode_load(const Event *e)
{
    size_t at = e->w[0], cnt = e->w[1];
    if (at + cnt > nimg) { img = realloc(img, (at + cnt) * 4); memset(img + nimg, 0, (at + cnt - nimg) * 4); nimg = at + cnt; }
    for (size_t j = 0; j < cnt && 2 + j < e->nw; j++) img[at + j] = e->w[2 + j];
}

// ---- the pipe and what the GEs feed back ----
typedef struct Pipe Pipe;
typedef struct { Pipe *p; GEFOut gef; uint32_t feed[64]; int nfeed; } Feedback;
struct Pipe {
    GE **ges; int nge;
    CP *cp;
    Feedback fb[GES];
    uint32_t pt[65536];                         // passthrough registers the GEs wrote
};

static int unx(uint32_t xp)                     // (13 bits, interleaved and signed: raster.c unx)
{
    int v = (int)((xp & 0x1fff) ^ 0x1000) - 0x1000;
    return (v >> 4) * 10 + ((v >> 1) & 7) * 2 + (v & 1);
}
// a read's y: the 25-bit field, signed, as raster.c fill and gfx/raster.asm .read take it (rows
// below the screen are negative; before 2026-12-01 the CP got the register's whole 32 bits here)
static int64_t sx25(uint32_t v) { return (int64_t)((int32_t)(v << 7) >> 7); }

static void bus_give(int g);
static void fb_word(void *ctx, int side, int reg, uint64_t w)
{
    Feedback *f = ctx; Pipe *p = f->p;
    if (side) {
        if (reg == 0x74) bus_give((int)(f - p->fb));   // GEF_ENDPKT: the bus to the next GE
        if (reg == 0x11 || reg == 0x12) {
            if (f->nfeed == 64) halt("FeedCP: more than 64 words");
            f->feed[f->nfeed++] = (uint32_t)w;
        }
        if (reg == 0x12) {
            int n = f->nfeed; f->nfeed = 0;
            cp_store(p->cp, (f->feed[0] & 0x3ff) * 8, n > 1 ? f->feed[1] : 0);
            for (int i = 2; i < n; i++) cp_store(p->cp, 0, f->feed[i]);
            cmdlog_feeding = 1;                 // (cmdlog: the commands dispatched from here to the
        }                                       // trace's next event came from the GEs)
        if (cmdlog_on) cmdlog_tb(side, reg, w);
        return;
    }
    if (cmdlog_on) cmdlog_tb(side, reg, w);
    if (reg == 0x7f) {
        uint32_t r = (uint32_t)(w >> 32) & 0xffff, v = (uint32_t)w;
        p->pt[r] = v;
        if (r == 0x4194 && (v & 8) && p->pt[0x4196] == 1) {
            int x0 = unx(p->pt[0x4190]), x1 = unx(p->pt[0x4192]);
            if (v & 2 && x0 < x1) x0 += 5120;   // (leftwards, or not: raster.c read_x)
            if (!(v & 2) && x1 < x0) x1 += 5120;
            cp_readback(p->cp, x0, x1, sx25(p->pt[0x4191]), sx25(p->pt[0x4193]),
                        rdkind(p->pt[0x8005], p->pt[0x8040]));
        }
    }
}

// ---- the output bus (gfx/pipe.asm "The output bus" has the same rules: docs/re-gef.md "OUTCTL
// and the output bus") ----
// The GEs take turns on one output bus: a GE's store to MPG-side 0x74 (GEF_ENDPKT, a double 0.0)
// ends its packet and hands the bus to the next GE, in GE order (INFERRED: SGI's gecmds.h marks
// each GE command with the ENDPKTs it ends with, "EXTRA ENDPKT" the active GE's second; the
// diagnostics' Give Bus test sees nothing from a GE after its give).  A GE's GEF stores while
// another GE has the bus wait in its queue (bus_put), with the end of each of its runs, where its
// GEF's waiting low word goes out (gef_flush), and a copy's 0x0D records, and go out when the bus
// comes round (bus_give, bus_drain), in order: through the GE's GEF conversion to what comes back
// into the pipe (fb_word) and into the .rast.  The golden records are the GEs' accesses as they
// run, which the bus doesn't move.  Until the first ENDPKT after a RESET no GE has the bus and
// everything goes out as it comes (the PROM's textport).  The emulator converts a store as it is
// made and queues the converted words; here the stores wait and are converted as they go out,
// which comes to the same, each GE's GEF taking only its own stores, in order.  The emulator's
// queues hold 65536 records each and a full one sends every queue out (never seen); these grow.
// --nobus: no bus (repipe_bus 0, getest's GETEST_NOBUS), and the CP's GE_END_ACTIVATE hold (cp.c).
int repipe_bus = 1;
enum { BUS_STORE, BUS_END, BUS_RAST };          // a GEF store; a run's end; a .rast record as it is
typedef struct { uint32_t kind, a, v; } BusRec;
static int bus_tok = -1;                        // the GE with the bus; -1: none (since RESET)
static int bus_drn;                             // bus_drain or bus_flush is sending queues
static BusRec *bus_q[GES]; static size_t bus_qn[GES], bus_qh[GES], bus_qcap[GES];  // queued, gone out
static Pipe *bus_pipe;                          // the pipe the queues go out through
static int bus_nlog;                            // (the unsticks and RESETs logged)

static void bus_out(int g, const BusRec *r)    // a record goes out, as GE g's
{
    Feedback *f = &bus_pipe->fb[g];
    if (r->kind == BUS_RAST) { rast8(r->a, r->v); return; }
    if (r->kind == BUS_END) { gef_flush(&f->gef); return; }
    rast8(r->a | (uint32_t)g << 28, r->v);      // (first: an ENDPKT's give sends other GEs' queues)
    gef_feed(&f->gef, r->a, r->v);
}
static void bus_put(int g, uint32_t kind, uint32_t a, uint32_t v)   // GE g's output, as it runs
{
    BusRec r = {kind, a, v};
    if (!repipe_bus || bus_tok < 0 || bus_tok == g) { bus_out(g, &r); return; }
    if (bus_qn[g] == bus_qcap[g]) {
        bus_qcap[g] = bus_qcap[g] ? 2 * bus_qcap[g] : 4096;
        bus_q[g] = realloc(bus_q[g], bus_qcap[g] * sizeof *bus_q[g]);
        if (!bus_q[g]) halt("out of memory");
    }
    bus_q[g][bus_qn[g]++] = r;
}
static void bus_drain(void)                     // while the GE with the bus has output waiting, it
{                                               // goes out, a record at a time: an ENDPKT among it
    bus_drn = 1;                                // moves the bus on to the next GE's queue
    for (;;) {
        int t = bus_tok;
        if (bus_qh[t] >= bus_qn[t]) break;
        BusRec r = bus_q[t][bus_qh[t]++];
        bus_out(t, &r);
        if (bus_qh[t] >= bus_qn[t]) bus_qh[t] = bus_qn[t] = 0;
    }
    bus_drn = 0;
}
static void bus_give(int g)                     // GEF_ENDPKT from GE g (fb_word), the GE with the
{                                               // bus (with none, the first give): the next GE in
    if (!repipe_bus) return;                    // turn has it, and what waits for it goes out
    bus_tok = ((bus_tok < 0 ? g : bus_tok) + 1) % bus_pipe->nge;
    if (!bus_drn) bus_drain();
}
static void bus_flush(void)                     // every queue out now, from the bus's GE's on round
{                                               // the GEs, each whole; then no GE has the bus
    int n = bus_pipe->nge, t = bus_tok < 0 ? 0 : bus_tok;
    bus_drn = 1;
    for (int k = 0; k < n; k++, t = (t + 1) % n) {
        while (bus_qh[t] < bus_qn[t]) { BusRec r = bus_q[t][bus_qh[t]++]; bus_out(t, &r); }
        bus_qh[t] = bus_qn[t] = 0;
    }
    bus_tok = -1; bus_drn = 0;
}
static int bus_waiting(void)
{
    for (int g = 0; g < GES; g++) if (bus_qn[g] > bus_qh[g]) return 1;
    return 0;
}
int bus_unstick(void)                           // (repipe.h; cp.c rbentry: the model's mistake, as
{                                               // the emulator's, never seen)
    if (!bus_pipe || !bus_waiting()) return 0;
    if (bus_nlog++ < 8)
        fprintf(stderr, "repipe: the CP waits for output that waits for the bus; every queue goes out now\n");
    bus_flush();
    return 1;
}
static void bus_reset(void)                     // RESET: what waits goes out first (none seen),
{                                               // and no GE has the bus
    if (bus_waiting()) {
        if (bus_nlog++ < 8)
            fprintf(stderr, "repipe: RESET with output waiting for the bus; it goes out first\n");
        if (bus_pipe) bus_flush();
        for (int g = 0; g < GES; g++) bus_qh[g] = bus_qn[g] = 0;
    }
    bus_tok = -1;
}

// --inject: the GEs' raster words after the snapshot (inject.py reads them)
static int injecting;
static GEFOut inj_gef[GES];
static uint64_t inj_reg[128]; static uint8_t inj_set[128];
static Pipe *inj_pipe; static int inj_g;
static void inj_word(void *ctx, int side, int reg, uint64_t w)
{
    int g = (int)(intptr_t)ctx;
    if (side) return;
    inj_reg[reg] = w; inj_set[reg] = 1;
    if (reg != 0) return;
    printf("poly %d %012llx\n", g, (unsigned long long)w);
    for (int r = 0; r < 128; r++) if (inj_set[r]) printf("reg %02x %012llx\n", r, (unsigned long long)inj_reg[r]);
    GE *ge = inj_pipe->ges[g];
    for (int k = 0; k < 3; k++) {
        printf("vtx %d", k);
        for (int i = 0; i < 32; i++) { uint32_t v; memcpy(&v, ge->gram + 0x3880 + 0x80 * k + 4 * i, 4); printf(" %08x", v); }
        printf("\n");
    }
    (void)inj_g;
}

static void run_ge(void *ctx, int g)
{
    Pipe *p = ctx; GE *ge = p->ges[g];
    ge_run(ge, 200000000);
    for (size_t i = 0; i <= ge->nlog; i++) {    // the golden records as the GE ran; its GEF stores
        if (ge->tci_on && i == ge->tci_at) {    // as the output bus takes them (a copy's kind and
            ge->tci_on = 0;                     // place from GE 0, where it popped the 0x220: ge.c
            bus_put(g, BUS_RAST, 0x0d000000 | 0xfd << 16, ge->tci[0]);   // pop; 0x0D records,
            bus_put(g, BUS_RAST, 0x0d000000 | 0xfc << 16, ge->tci[1]);   // rerast)
            bus_put(g, BUS_RAST, 0x0d000000 | 0xfb << 16, ge->tci[2]);
        }
        if (i == ge->nlog) break;
        LogEnt *e = &ge->log[i];
        out16((uint32_t)e->w | (uint32_t)e->n << 8, e->a, e->v, (uint32_t)g);
        if (e->w && e->a >= 0x2000000 && e->a < 0x3000000) {
            if (injecting) gef_feed(&inj_gef[g], e->a, e->v);   // (--inject: as the GE ran)
            bus_put(g, BUS_STORE, e->a, e->v);
        }
    }
    bus_put(g, BUS_END, 0, 0);
    if (injecting) gef_flush(&inj_gef[g]);
    ge->nlog = 0;
}

static Pipe *pipe_new(GE **ges, int nge)
{
    Pipe *p = calloc(1, sizeof *p);
    p->ges = ges; p->nge = nge;
    for (int g = 0; g < nge; g++) { p->fb[g].p = p; p->fb[g].gef.sink = fb_word; p->fb[g].gef.ctx = &p->fb[g]; }
    p->cp = cp_new(img, nimg, ges, nge);
    if (cmdlog_on) cmdlog_image(img, nimg);
    const char *dump = getenv("REPIPE_CPIMG");  // REPIPE_CPIMG=FILE: the CP ucode RAM as loaded, big-
    if (dump) {                                 // endian words, for tools/re/cpdis.py (the last pipe's)
        FILE *f = fopen(dump, "wb");
        if (f) {
            for (size_t i = 0; i < nimg; i++) { uint8_t b[4] = {img[i] >> 24, img[i] >> 16, img[i] >> 8, (uint8_t)img[i]}; fwrite(b, 1, 4, f); }
            fclose(f);
        }
    }
    cp_set_on_send(p->cp, run_ge, p);
    bus_pipe = p;
    return p;
}
static void pipe_free(Pipe *p)                  // (the bus keeps its GE and queues: the emulator's
{                                               // doesn't move at a CP ucode load)
    if (cmdlog_on) cmdlog_flush(cp_regs(p->cp));
    cp_free(p->cp); free(p);
    if (bus_pipe == p) bus_pipe = NULL;
}

static void pipe_run(Pipe *p)                   // until the CP waits and no GE has work
{
    for (;;) {
        uint64_t n = cp_run(p->cp); int ran = 0;
        for (int g = 0; g < p->nge; g++) if (p->ges[g]->qn) { run_ge(p, g); ran = 1; }
        if (!n && !ran) return;
    }
}

// ---- the injection script ----
static uint32_t parse_word(const char *t)
{
    if (strchr(t, '.')) { float f = (float)strtod(t, NULL); uint32_t b; memcpy(&b, &f, 4); return b; }
    return (uint32_t)strtoul(t, NULL, 16);
}
static void inject(Pipe *p, const char *script)
{
    FILE *f = fopen(script, "r");
    if (!f) halt("can't open %s", script);
    injecting = 1; inj_pipe = p;
    for (int g = 0; g < GES; g++) { memset(&inj_gef[g], 0, sizeof inj_gef[g]); inj_gef[g].sink = inj_word; inj_gef[g].ctx = (void *)(intptr_t)g; }
    // a line is a whole command, however long (a u.hi 8A image's is a thousand words and more: until
    // 2026-12-04 fgets' 4096 bytes and 64 words cut it, and the rest went to the CP as a command of
    // its own, a "Bad CP command" from the GEs)
    size_t cap = 1 << 16, ntok = 1 << 12;
    char *line = malloc(cap), **tok = malloc(ntok * sizeof *tok);
    if (!line || !tok) halt("out of memory");
    for (;;) {
        size_t len = 0; int c;
        while ((c = fgetc(f)) != EOF && c != '\n') {
            if (len + 2 > cap) { cap *= 2; line = realloc(line, cap); if (!line) halt("out of memory"); }
            line[len++] = (char)c;
        }
        if (c == EOF && !len) break;
        line[len] = 0;
        size_t n = 0;
        for (char *t = strtok(line, " \t\r\n"); t; t = strtok(NULL, " \t\r\n")) {
            if (n == ntok) { ntok *= 2; tok = realloc(tok, ntok * sizeof *tok); if (!tok) halt("out of memory"); }
            tok[n++] = t;
        }
        if (!n || tok[0][0] == '#') continue;
        if (!strcmp(tok[0], "mark")) {          // a fresh GEF output register and register set
            for (int g = 0; g < GES; g++) inj_gef[g].reg = 0, inj_gef[g].pend = 0;
            memset(inj_set, 0, sizeof inj_set);
            printf("mark\n"); continue;
        }
        uint32_t tag = (uint32_t)strtoul(tok[0], NULL, 16);
        cp_store(p->cp, tag * 8, n > 1 ? parse_word(tok[1]) : 0);
        for (size_t i = 2; i < n; i++) cp_store(p->cp, 0, parse_word(tok[i]));
        pipe_run(p);
    }
    free(line); free(tok);
    fclose(f);
}

// ---- the replay ----
static int replay(const char *trace, int inject_at, const char *script)
{
    load_trace(trace);
    int nge = ge_count();
    GE *ges[GES]; for (int g = 0; g < nge; g++) ges[g] = ge_new();
    Pipe *p = NULL;
    long long commands = 0; int polys = 0;
    Event e;
    while (next_event(&e)) {
        if (e.kind == 3) { rast8(0x0f000000 | e.off, e.v); continue; }
        if (e.kind == 2) {                      // an MPG RESET: the GEs again; the CP's RAM survives
            bus_reset();                        // (the output bus: what waits goes out first)
            if (p) { pipe_free(p); p = NULL; }
            for (int g = 0; g < nge; g++) { ge_free(ges[g]); ges[g] = ge_new(); }
            continue;
        }
        if (inject_at && (inj_tag >= 0 ? e.tag == (uint32_t)inj_tag : e.tag == 0x004 && e.w[0] == inj_prim)
            && ++polys == inject_at) {
            if (!p) halt("no pipe at polygon %d", inject_at);
            if (inj_rast && !inj_whole) { rast = fopen(inj_rast, "wb"); if (!rast) halt("can't write %s", inj_rast); }
            inject(p, script);
            return 0;
        }
        commands++;
        if (e.tag) repipe_cmd++;                // (the FIFO command index, for REPIPE_PACKETS)
        if (e.tag == 0x3f7) { ucode_load(&e); if (p) { pipe_free(p); p = NULL; } continue; }
        if (!img) continue;                     // (before the ucode: dropped)
        if (!p) p = pipe_new(ges, nge);
        for (size_t j = 0; j < e.nw; j++) cp_store(p->cp, j == 0 ? e.tag * 8 : 0, e.w[j]);
        cmdlog_feeding = 0;
        pipe_run(p);
    }
    if (cmdlog_path || cmdlog_seq) {
        static uint32_t none[128];
        if (cmdlog_path) cmdlog_write(cmdlog_path, p ? cp_regs(p->cp) : none);
        else cmdlog_flush(p ? cp_regs(p->cp) : none);
        if (cmdlog_seq) fclose(cmdlog_seq);
    }
    if (inject_at) halt("the trace has only %d polygons", polys);
    I860 *c = &ges[0]->cpu;                     // GE 0's final state
    out16(0xFFFFFFFF, (uint32_t)c->icount, c->pc, (uint32_t)c->dual | (uint32_t)c->enter_dual << 8 | (uint32_t)c->leave_dual << 16
          | (uint32_t)c->pend << 24);           // (blocked in a delay unit: gfx/i860jit.asm's MODE_PEND)
    out16(0xFFFFFFFE, 0, 0, 0);
    for (int j = 0; j < 32; j += 4) out16(c->r[j], c->r[j + 1], c->r[j + 2], c->r[j + 3]);
    for (int j = 0; j < 32; j += 4) out16(c->f[j], c->f[j + 1], c->f[j + 2], c->f[j + 3]);
    out16((uint32_t)c->cc, (uint32_t)c->lcc, (uint32_t)c->sc, 0);
    printf("%lld commands\n", commands);
    return 0;
}

// ---- --states / --steps: one GE, the CP, nothing fed back ----
static uint8_t *J; static size_t nJ;
static void load_file(const char *path, uint8_t **d, size_t *n)
{
    FILE *f = fopen(path, "rb"); if (!f) halt("can't open %s", path);
    fseek(f, 0, SEEK_END); *n = (size_t)_ftelli64(f); fseek(f, 0, SEEK_SET);
    *d = malloc(*n + 1); if (fread(*d, 1, *n, f) != *n) halt("short read of %s", path); fclose(f);
}

typedef struct { uint32_t pc, w, rf[64]; uint64_t pipes[6]; int have; } Unit;
static Unit *units; static size_t nunits; static uint64_t ubase; static I860 *ucpu;
static void step_trace(void *ctx, uint32_t pc, uint32_t w)
{
    (void)ctx;
    uint64_t u = ucpu->icount - ubase;
    if (u >= 200000) return;
    if (u >= nunits) { size_t nn = u + 1024; units = realloc(units, nn * sizeof *units); memset(units + nunits, 0, (nn - nunits) * sizeof *units); nunits = nn; }
    Unit *x = &units[u];
    if (x->have) return;                        // (a unit that blocks and runs again: its first state)
    x->have = 1; x->pc = pc; x->w = w;
    memcpy(x->rf, ucpu->r, 128); memcpy(x->rf + 32, ucpu->f, 128);
    for (int i = 0; i < 3; i++) { x->pipes[i] = i860_val_bits(ucpu->apipe[i]); x->pipes[3 + i] = i860_val_bits(ucpu->mpipe[i]); }
}

static int walk(const char *trace, int mode, long K, long K2)   // mode 1 states, 2 steps
{
    load_trace(trace);
    GE *ge = ge_new(); CP *cp = NULL; long k = -1;
    Event e;
    while (next_event(&e)) {
        if (e.kind == 3) continue;
        if (e.kind == 2) { ge_free(ge); ge = ge_new(); if (cp) { cp_free(cp); cp = NULL; } continue; }
        if (e.tag) {
            if (mode == 2 && k == K2) break;
            k++;
            if (mode == 1 && (size_t)(256 * k + 256) <= nJ) {      // before command k
                uint32_t j[64]; memcpy(j, J + 256 * k, 256);
                if (memcmp(j, ge->cpu.r, 128) || memcmp(j + 32, ge->cpu.f, 128)) {
                    printf("first difference before FIFO command %ld (step from %ld with --steps):\n", k, k - 1);
                    for (int i = 0; i < 64; i++) {
                        uint32_t m = i < 32 ? ge->cpu.r[i] : ge->cpu.f[i - 32];
                        if (m != j[i]) printf("  %c%d model %08x JIT %08x\n", "rf"[i / 32], i % 32, m, j[i]);
                    }
                    return 1;
                }
            }
            if (mode == 2 && k == K) { ucpu = &ge->cpu; ubase = ge->cpu.icount; ge->cpu.trace = step_trace; }
        }
        if (e.tag == 0x3f7) { ucode_load(&e); if (cp) { cp_free(cp); cp = NULL; } continue; }
        if (!img) continue;
        GE *one[1] = {ge};
        if (!cp) cp = cp_new(img, nimg, one, 1);
        for (size_t j = 0; j < e.nw; j++) cp_store(cp, j == 0 ? e.tag * 8 : 0, e.w[j]);
        cp_run(cp); ge_run(ge, 200000000); ge->nlog = 0;
    }
    if (mode == 1) { printf("no difference in %zu states\n", nJ / 256); return 0; }
    const size_t REC = 16 + 256 + 96; size_t n = 0;
    uint8_t *seen = calloc(nunits + 1, 1);
    for (size_t o = 0; o + REC <= nJ; o += REC) {
        uint64_t u; uint32_t pc; memcpy(&u, J + o, 8); memcpy(&pc, J + o + 8, 4);
        if (u >= nunits || !units[u].have || seen[u]) continue;
        seen[u] = 1; n++;
        uint32_t rf[64]; memcpy(rf, J + o + 16, 256);
        uint64_t pipes[6]; for (int i = 0; i < 6; i++) memcpy(&pipes[i], J + o + 272 + 16 * i, 8);
        Unit *m = &units[u]; int diff = m->pc != pc;
        for (int i = 0; i < 64; i++) diff |= m->rf[i] != rf[i];
        for (int i = 0; i < 6; i++) diff |= m->pipes[i] != pipes[i];
        if (!diff) continue;
        printf("first difference at unit %llu of command %ld, pc %08x; the units before:\n", (unsigned long long)u, K, pc);
        for (uint64_t v = u > 6 ? u - 6 : 0; v < u; v++) if (v < nunits && units[v].have) printf("  %llu %08x %08x\n", (unsigned long long)v, units[v].pc, units[v].w);
        if (m->pc != pc) printf("  pc model %08x JIT %08x\n", m->pc, pc);
        for (int i = 0; i < 64; i++) if (m->rf[i] != rf[i]) printf("  %c%d model %08x JIT %08x\n", "rf"[i / 32], i % 32, m->rf[i], rf[i]);
        for (int i = 0; i < 6; i++) if (m->pipes[i] != pipes[i]) printf("  %c%d model %016llx JIT %016llx\n", "am"[i / 3], i % 3, (unsigned long long)m->pipes[i], (unsigned long long)pipes[i]);
        return 1;
    }
    printf("no difference in %zu units\n", n);
    return 0;
}

// ---- the GEF conversion vectors ----
static uint64_t vec_words[4096]; static int nvec;
static void vec_sink(void *ctx, int side, int reg, uint64_t w) { (void)ctx; (void)side; (void)reg; if (nvec < 4096) vec_words[nvec++] = w; }

static int gefvec(const char *in, const char *out)
{
    FILE *f = fopen(in, "r"); if (!f) halt("can't open %s", in);
    uint32_t (*st)[2] = malloc(sizeof *st * 8192); int ns = 0;
    char line[512];
    while (fgets(line, sizeof line, f)) {
        char *t[8]; int n = 0;
        for (char *s = strtok(line, " \t\r\n"); s && n < 8; s = strtok(NULL, " \t\r\n")) t[n++] = s;
        if (!n || t[0][0] == '#') continue;
        uint32_t code = (uint32_t)strtoul(t[1], NULL, 16), send = (uint32_t)strtoul(t[2], NULL, 10);
        uint32_t a = 0x2000000 | send << 15 | code << 10 | 0x10 << 3;
        if (!strcmp(t[0], "f")) { float x = (float)strtod(t[3], NULL); uint32_t b; memcpy(&b, &x, 4); st[ns][0] = a; st[ns++][1] = b; }
        else if (!strcmp(t[0], "l")) { st[ns][0] = a; st[ns++][1] = (uint32_t)strtoul(t[3], NULL, 16); }
        else if (!strcmp(t[0], "d") || !strcmp(t[0], "Bff")) {
            uint64_t b;
            if (t[0][0] == 'd') { double x = strtod(t[3], NULL); memcpy(&b, &x, 8); }
            else b = (uint64_t)strtoul(t[3], NULL, 16) << 32 | strtoul(t[4], NULL, 16);
            st[ns][0] = a; st[ns++][1] = (uint32_t)b; st[ns][0] = a | 4; st[ns++][1] = (uint32_t)(b >> 32);
        }
    }
    fclose(f);
    GEFOut g; memset(&g, 0, sizeof g); g.sink = vec_sink;
    for (int i = 0; i < ns; i++) gef_feed(&g, st[i][0], st[i][1]);
    gef_flush(&g);
    FILE *o = fopen(out, "wb"); if (!o) halt("can't write %s", out);
    uint32_t hdr[2] = {(uint32_t)ns, (uint32_t)nvec}; fwrite(hdr, 4, 2, o);
    fwrite(st, 8, ns, o); fwrite(vec_words, 8, nvec, o); fclose(o);
    printf("%d stores, %d words -> %s\n", ns, nvec, out);
    return 0;
}

static int gefcheck(const char *in, const char *outp)
{
    FILE *fo = fopen(outp, "r"); if (!fo) halt("can't open %s", outp);
    uint64_t want[4096]; int nw = 0; char line[512];
    while (fgets(line, sizeof line, fo) && nw < 4096) {
        char *a = strtok(line, " \t\r\n"), *b = a ? strtok(NULL, " \t\r\n") : NULL;
        if (b) want[nw++] = strtoull(b, NULL, 16);
    }
    fclose(fo);
    FILE *f = fopen(in, "r"); if (!f) halt("can't open %s", in);
    uint64_t reg = 0; int k = 0, bad = 0;
    while (fgets(line, sizeof line, f)) {
        char copy[512]; strcpy(copy, line);
        char *t[8]; int n = 0;
        for (char *s = strtok(line, " \t\r\n"); s && n < 8; s = strtok(NULL, " \t\r\n")) t[n++] = s;
        if (!n || t[0][0] == '#') continue;
        int code = (int)strtoul(t[1], NULL, 16), send = !strcmp(t[2], "1");
        double x; uint64_t bits; int mask;
        if (!strcmp(t[0], "f")) { float fx = (float)strtod(t[3], NULL); x = fx; uint32_t b; memcpy(&b, &fx, 4); bits = b; mask = 0xf; }
        else if (!strcmp(t[0], "l")) { uint32_t b = (uint32_t)strtoul(t[3], NULL, 16); float fx; memcpy(&fx, &b, 4); x = fx; bits = b; mask = 0xf; }
        else if (!strcmp(t[0], "d")) { x = strtod(t[3], NULL); memcpy(&bits, &x, 8); mask = 0xff; }
        else { bits = (uint64_t)strtoul(t[3], NULL, 16) << 32 | strtoul(t[4], NULL, 16); memcpy(&x, &bits, 8); mask = (int)strtoul(t[0] + 1, NULL, 16); }
        gef_convert(&reg, code, x, bits, mask);
        if (send) {
            if (k < nw && reg != want[k]) { bad++; copy[strcspn(copy, "\r\n")] = 0; printf("%-44s want %012llx got %012llx\n", copy, (unsigned long long)want[k], (unsigned long long)reg); }
            k++;
        }
    }
    fclose(f);
    printf("%d sent words, %d mismatches\n", k, bad);
    return bad != 0;
}

// An output is never a trace.  2026-12-04: "repipe trace gt4.mpgtrace - --cmdseq out.txt" (the
// usage line's word typed as the first argument) opened the live run gt4's only recording as the
// golden file before the replay found no "trace", and left it empty.  Now the trace is opened
// first, and an output named *.mpgtrace, or the trace itself, is refused before any is written.
static void out_check(const char *path, const char *trace)
{
    static const char ext[] = ".mpgtrace";
    size_t n = strlen(path), e = sizeof ext - 1;
    int is_trace = n >= e;
    for (size_t i = 0; is_trace && i < e; i++) is_trace = tolower((unsigned char)path[n - e + i]) == ext[i];
    if (is_trace || !strcmp(path, trace)) halt("%s: an output there would overwrite a trace", path);
}

int main(int argc, char **argv)
{
    if (argc >= 4 && !strcmp(argv[1], "--states")) { load_file(argv[3], &J, &nJ); return walk(argv[2], 1, 0, 0); }
    if (argc >= 5 && !strcmp(argv[1], "--steps")) {
        load_file(argv[4], &J, &nJ);
        long K = strtol(argv[3], NULL, 10);
        return walk(argv[2], 2, K, argc > 5 ? strtol(argv[5], NULL, 10) : K);
    }
    if (argc >= 4 && !strcmp(argv[1], "--gefvec")) return gefvec(argv[2], argv[3]);
    if (argc >= 4 && !strcmp(argv[1], "--gefcheck")) return gefcheck(argv[2], argv[3]);
    if (argc < 3) {
        fprintf(stderr, "usage: repipe trace golden.bin [--rast out.rast]\n"
                        "       repipe trace - --cmdlog out.txt   (what each command does: cmdlog.c)\n"
                        "       repipe trace - --cmdseq out.txt   (every command in order, with its words)\n"
                        "       repipe trace - --inject K script.txt [--rast out.rast] [--prim V] [--tag T] [--whole]\n"
                        "       repipe --states trace st.bin | --steps trace K steps.bin [K2]\n"
                        "       repipe --gefvec conv.in out.bin | --gefcheck conv.in conv.out\n");
        return 1;
    }
    FILE *tf = fopen(argv[1], "rb"); if (!tf) halt("can't open %s", argv[1]);
    fclose(tf);
    if (strcmp(argv[2], "-")) out_check(argv[2], argv[1]);
    int inject_at = 0; const char *script = NULL;
    for (int i = 3; i < argc; i++) {
        if (i + 1 < argc && (!strcmp(argv[i], "--rast") || !strcmp(argv[i], "--cmdlog") || !strcmp(argv[i], "--cmdseq")))
            out_check(argv[i + 1], argv[1]);
        if (!strcmp(argv[i], "--rast") && i + 1 < argc) inj_rast = argv[++i];
        else if (!strcmp(argv[i], "--prim") && i + 1 < argc) inj_prim = (uint32_t)strtoul(argv[++i], NULL, 0);
        else if (!strcmp(argv[i], "--tag") && i + 1 < argc) inj_tag = (int)strtol(argv[++i], NULL, 0);
        else if (!strcmp(argv[i], "--whole")) inj_whole = 1;
        else if (!strcmp(argv[i], "--nobus")) repipe_bus = 0;
        else if (!strcmp(argv[i], "--cmdlog") && i + 1 < argc) { cmdlog_path = argv[++i]; cmdlog_on = 1; }
        else if (!strcmp(argv[i], "--cmdseq") && i + 1 < argc) {
            cmdlog_seq = fopen(argv[++i], "w"); if (!cmdlog_seq) halt("can't write %s", argv[i]); cmdlog_on = 1;
        }
        else if (!strcmp(argv[i], "--inject") && i + 2 < argc) { inject_at = atoi(argv[i + 1]); script = argv[i + 2]; i += 2; }
    }
    if (strcmp(argv[2], "-")) { gold = fopen(argv[2], "wb"); if (!gold) halt("can't write %s", argv[2]); }
    if (inj_rast && (!inject_at || inj_whole)) { rast = fopen(inj_rast, "wb"); if (!rast) halt("can't write %s", inj_rast); }
    int r = replay(argv[1], inject_at, script);
    if (gold) { fwrite(obuf, 1, on, gold); fclose(gold); }
    if (rast) { fwrite(rbuf, 1, rn, rast); fclose(rast); }
    return r;
}
