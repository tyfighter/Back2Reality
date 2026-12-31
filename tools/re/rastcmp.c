// rastcmp.c -- rastcmp.exe: two raster streams, word for word, whichever form each is in.
//
//   rastcmp A.rast B.rast
//
// Why: a final screen and frame buffer can't show a difference that later drawing covered.  This
// compares everything the raster stage is given, in order.  Written to check getest -r against
// repipe --rast over a whole session (2026-11-06), in 22 s for 1 G words with both in the page cache.
//
// Every record becomes one event, as raster.c's main loop reads it: a Triangle Bus word (register,
// 48 bits) after the GEF conversion, or a VC write.  GE stores (repipe's stream) go through gefconv.c
// and 0x0D / 0x0E records (getest -r's, gef2rast's) are words already.  MPG-side words count only as
// VC writes (0x41 / 0x42), as in raster.c's word().
//
// Exit code: 0 identical; 1 in step, with words that differ; 2 out of step (a different register, a
// different passthrough address, or one stream ending first), where it stops.
//
// Reading the output.  Differing words are tallied per register, and for 0x7F per passthrough address:
// how many, the first (event number, both values), which bits, and in which stream those bits were set.
// A stream from getest -r and one from repipe do differ, and that's expected (docs/tools.md, "From a
// trace to a picture, fast"): the emulator keeps MPG-side stores out of its GEF output register
// (gfx/pipe.asm pipe_out), and the model doesn't (gefconv.c), so bits a word leaves over differ.  What
// matters is whether the raster stage reads them, so two lines answer the two cases where it could:
//   Rectangles   a differing 0x4190-0x4193 by what the 0x4194 acting on them does: a read with
//                0x4196 = 1 masks them (raster.c fill), anything else reads them whole
//   Load Data    a differing 0x49 by whether it's in a texture download, which keeps the low 32 bits,
//                or an image span, which reads all 48 (raster.c word)
// So "by anything else" or "in an image span" not 0 means the difference can reach the picture.
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include "repipe.h"

enum { VC = 0x100, BUFN = 1 << 22 };                 // (the event's register for a VC write; records a read)

typedef struct { uint32_t reg, hi, lo; } Ev;         // hi: bits 47:32, or a VC write's address

typedef struct {
    FILE *f; uint32_t *d; size_t n, i;               // the records read, and the next
    GEFOut gefs[16];                                 // one per GE: the address's top nibble
    Ev *q; size_t qh, qt, qcap;                      // events made and not yet compared
} Stream;

static void push(Stream *s, uint32_t reg, uint32_t hi, uint32_t lo)
{
    if (s->qt == s->qcap) {
        memmove(s->q, s->q + s->qh, (s->qt - s->qh) * sizeof(Ev));
        s->qt -= s->qh; s->qh = 0;
        if (s->qt == s->qcap) { s->qcap *= 2; s->q = realloc(s->q, s->qcap * sizeof(Ev)); }
    }
    s->q[s->qt++] = (Ev){reg, hi, lo};
}

static void sink(void *ctx, int side, int reg, uint64_t w)
{
    uint32_t hi = (uint32_t)(w >> 32) & 0xffff;
    if (!side) push(ctx, (uint32_t)reg, hi, (uint32_t)w);
    else if (reg == 0x41 || reg == 0x42) push(ctx, VC, hi, (uint32_t)w);
}

static int refill(Stream *s)
{
    s->n = fread(s->d, 8, BUFN, s->f); s->i = 0;
    return s->n != 0;
}

static int next(Stream *s, Ev *e)                    // the next event; 0 at the end
{
    while (s->qh == s->qt) {
        if (s->i >= s->n && !refill(s)) return 0;
        uint32_t a = s->d[2 * s->i], v = s->d[2 * s->i + 1];
        s->i++;
        if (a >> 24 == 0x0f) push(s, VC, a & 0xffffff, v);
        else if (a >> 24 == 0x0d) push(s, (a >> 16) & 0xff, a & 0xffff, v);
        else if (a >> 24 == 0x0e) {                  // (its bits 47:32 are in the next record)
            if (s->i >= s->n && !refill(s)) return 0;
            uint32_t hi = s->d[2 * s->i + 1];
            s->i++;
            push(s, a & 0xff, hi & 0xffff, v);
        } else gef_feed(&s->gefs[a >> 28], a & 0x0fffffff, v);
    }
    *e = s->q[s->qh++];
    return 1;
}

static void open_stream(Stream *s, const char *path)
{
    s->f = fopen(path, "rb");
    if (!s->f) { fprintf(stderr, "rastcmp: can't open %s\n", path); exit(2); }
    s->d = malloc(BUFN * 8);
    s->qcap = 1 << 16; s->q = malloc(s->qcap * sizeof(Ev));
    for (int g = 0; g < 16; g++) { s->gefs[g].sink = sink; s->gefs[g].ctx = s; }
}

typedef struct { unsigned long long n, first; uint64_t a, b, bits, aset, bset; } Tally;

static Stream A, B;
static Tally regs[VC + 1], pts[0x10000];

static void note(Tally *t, unsigned long long at, uint64_t a, uint64_t b)
{
    if (!t->n) { t->first = at; t->a = a; t->b = b; }
    t->n++; t->bits |= a ^ b; t->aset |= (a ^ b) & a; t->bset |= (a ^ b) & b;
}

static void show(const char *what, unsigned r, const Tally *t)
{
    printf("%s %04x: %llu differ, first at event %llu (A %012llx, B %012llx); bits %012llx (set in A %012llx, in B %012llx)\n",
           what, r, t->n, t->first, (unsigned long long)t->a, (unsigned long long)t->b,
           (unsigned long long)t->bits, (unsigned long long)t->aset, (unsigned long long)t->bset);
}

int main(int argc, char **argv)
{
    if (argc != 3) { fprintf(stderr, "usage: rastcmp A.rast B.rast\n"); return 2; }
    open_stream(&A, argv[1]); open_stream(&B, argv[2]);
    unsigned long long words = 0, vcs = 0, differ = 0;
    unsigned long long rect_read = 0, rect_other = 0, ld_image = 0, ld_tex = 0, ld_none = 0;
    uint32_t p4196 = 0;
    int rect_differs = 0, lmode = 0, rc = 0;         // lmode: raster.c's, 1 an image span, 2 a download
    for (;;) {
        Ev x, y;
        int p = next(&A, &x), q = next(&B, &y);
        if (!p || !q) {
            if (p != q) { printf("LENGTH: %s ends first, after %llu events\n", p ? "B" : "A", words + vcs); rc = 2; }
            break;
        }
        if (x.reg != y.reg || (x.reg == 0x7f && x.hi != y.hi)) {
            printf("OUT OF STEP at event %llu: A reg %03x %04x %08x, B reg %03x %04x %08x\n",
                   words + vcs, x.reg, x.hi, x.lo, y.reg, y.hi, y.lo);
            rc = 2;
            break;
        }
        int same = x.hi == y.hi && x.lo == y.lo;
        if (x.reg == 0x7f) {
            if (x.hi == 0x4196) p4196 = x.lo;
            if (x.hi >= 0x4190 && x.hi <= 0x4193 && !same) rect_differs = 1;
            if (x.hi == 0x4194) {
                if (rect_differs) { if ((x.lo & 8) && p4196 == 1) rect_read++; else rect_other++; }
                rect_differs = 0;
            }
        } else if (x.reg == 0x03) lmode = 1;
        else if (x.reg == 0x05) lmode = 2;
        else if (x.reg == 0x49 && !same) { if (lmode == 2) ld_tex++; else if (lmode == 1) ld_image++; else ld_none++; }
        if (!same) {
            uint64_t a = (uint64_t)x.hi << 32 | x.lo, b = (uint64_t)y.hi << 32 | y.lo;
            note(x.reg == 0x7f ? &pts[x.hi] : &regs[x.reg], words + vcs, a, b);
            differ++;
            if (!rc) rc = 1;
        }
        if (x.reg == VC) vcs++; else words++;
    }
    for (unsigned r = 0; r <= VC; r++) if (regs[r].n) show("reg", r, &regs[r]);
    for (unsigned r = 0; r < 0x10000; r++) if (pts[r].n) show("pt ", r, &pts[r]);
    if (differ) {
        printf("Rectangles differing: used by a masked read %llu, by anything else %llu\n", rect_read, rect_other);
        printf("Load Data differing: in a texture download %llu, in an image span %llu, before either %llu\n", ld_tex, ld_image, ld_none);
    }
    printf("%s: %llu words, %llu VC writes, %llu differ\n",
           rc == 0 ? "identical" : rc == 1 ? "in step" : "stopped", words, vcs, differ);
    return rc;
}
