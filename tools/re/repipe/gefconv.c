// gefconv.c -- the GEF's output conversion: how a GE output store's value becomes bits on the
// Triangle Bus (or the MPG side).
//
// A GE output store's address carries the format: bits 15:10 = SEND (bit 15) and a 5-bit
// CONVERT code (14:10).  The GEF keeps a 48-bit output register; each store converts its value
// by CONVERT and replaces that format's field, leaving the other bits alone; a store with SEND
// then sends the register.  So two or three stores build one 48-bit word (XY_Point: y with
// 0x10, x1 with 0x17, then x0 with 0x16 + SEND).
//
// Everything here is fitted to SGI's own vectors: the RE diagnostics' data files conv.in and
// conv.out (Diagnostics CD, /usr/diags/RE/data), 626 sent words over all codes; `repipe --gefcheck
// conv.in conv.out` checks the model against every one of them.
//
// Numeric formats: value * 2^frac, rounded half away from zero, as a two's complement field
// (wrapping).  The converter keeps only the top 49 significant bits of a double's mantissa
// (truncated), so a value whose integer part already needs 49 bits isn't rounded at all.
//   code  field     frac   notes
//   0x0d  47:25     0
//   0x0e  24:0      0
//   0x0f  33:0      0
//   0x10  47:34     0      (y of XY_Point)
//   0x11  33:0      19
//   0x12  24:0      19
//   0x13  47:25     19
//   0x14  47:25     10
//   0x15  24:0      12
//   0x18  47:0      12
//   0x19  47:0      0
//   0x1a  47:0      32
// Raster x: round(value * 10) = x, encoded ((x / 10) mod 512) << 4 | (x % 10) - the fragment
// generators' interleave (5 FGs x 2 columns per 10-pixel group); the GE stores x / 10.
//   0x16  12:0             x0
//   0x17  25:13            x1
// Colours: the value clamped to [0, 1), times 4096, truncated, as 12-bit fields:
//   0x1b  (SGI's F0p12MONO) fields 0-2 (35:0): R, G and B
//   0x1c-0x1f  (F0p12R, G, B, A) field 0, 1, 2, 3 alone (11:0, 23:12, 35:24, 47:36)
// The vectors write one value to R, G, B, then A, so they can't tell this from "replicated 1-4
// times from bit 0", which this file had until 2026-12-04; SGI's ge_pgs.h sends a pixel as
// PGS_PIXEL_RDATA, GDATA, BDATA (held) and ADATA (sent) to Load Data, as ge.u's float path does,
// and replicated that would give every pixel its alpha in all four (docs/re-gef.md).
// Raw bit formats (the store's bits, not its value):
//   0x00  the low 48 bits (the bytes the store enables)
//   0x01  4 x 12 bits: each 16-bit half of the store >> 4 into field i (bits 12i+11:12i); only
//         the halves the store's bytes cover
//   0x02  the low half >> 4, replicated 3 times (35:0)
//   0x03  the store as a signed 32-bit integer >> 4, clamped to 0..0xfff, replicated 3 times
// Codes 0x04-0x0c don't occur in the vectors (not modelled).
//
// Exact as the fitting was: a value is an integer mantissa times a power of two.  GEFOut pairs a
// doubleword's two stores (gef_feed / gef_flush).
#include "repipe.h"
#include <math.h>
#include <string.h>

#define M48 ((1ull << 48) - 1)

static uint64_t insert(uint64_t reg, int pos, int width, uint64_t v)
{
    uint64_t mask = ((1ull << width) - 1) << pos;
    return (reg & ~mask) | ((v << pos) & mask);
}

static void decomp(double x, int *neg, uint64_t *m, int *e)
{
    uint64_t b; memcpy(&b, &x, 8); int ef = (int)((b >> 52) & 0x7ff);
    *neg = (int)(b >> 63);
    if (ef) { *m = (b & 0xfffffffffffffull) | 1ull << 52; *e = ef - 1075; }
    else { *m = b & 0xfffffffffffffull; *e = -1074; }
}
static int msb64(uint64_t x) { int n = 63; while (!(x >> n)) n--; return n; }

// away(trunc49(x) * 2^frac) modulo 2^width (the numeric field codes)
static uint64_t field(double x, int frac, int width)
{
    if (x == 0 || !isfinite(x)) return 0;
    int neg, e; uint64_t m; decomp(x, &neg, &m, &e);
    int ue = msb64(m) + e - 48;                 // 49 significant bits, truncated
    if (ue > e) { m = (m >> (ue - e)) << (ue - e); }
    e += frac;
    uint64_t n;                                 // floor(|q| + 1/2), modulo 2^64
    if (e >= 0) n = e >= 64 ? 0 : m << e;
    else if (-e > 60) n = 0;                    // (m < 2^53: the half can't reach a unit)
    else n = (m + (1ull << (-e - 1))) >> (-e);
    if (neg) n = 0 - n;
    return n & ((1ull << width) - 1);
}

// away(x * 10) modulo 5120: all the raster x encoding needs ((n // 10) & 0x1ff, n % 10)
static int x10mod(double x)
{
    if (!isfinite(x) || x == 0) return 0;
    int neg, e; uint64_t m; decomp(x, &neg, &m, &e);
    uint64_t m10 = m * 10;                      // x * 10 = m10 * 2^e, exactly (m10 < 2^57)
    uint64_t r;
    if (e >= 0) {
        uint64_t p2 = 1;
        for (int i = 0; i < e; i++) p2 = (p2 * 2) % 5120;
        r = (m10 % 5120) * p2 % 5120;
    } else if (-e > 62) r = 0;                  // (the half can't reach a unit)
    else r = ((m10 + (1ull << (-e - 1))) >> (-e)) % 5120;
    if (neg) r = (5120 - r) % 5120;
    return (int)r;
}

int gef_convert(uint64_t *reg, int code, double x, uint64_t bits, int mask)
{
    static const signed char F[0x20][3] = {
        [0x0d] = {25, 23, 0}, [0x0e] = {0, 25, 0}, [0x0f] = {0, 34, 0}, [0x10] = {34, 14, 0},
        [0x11] = {0, 34, 19}, [0x12] = {0, 25, 19}, [0x13] = {25, 23, 19}, [0x14] = {25, 23, 10},
        [0x15] = {0, 25, 12}, [0x18] = {0, 48, 12}, [0x19] = {0, 48, 0}, [0x1a] = {0, 48, 32},
    };
    uint64_t r = *reg;
    if (F[code][1]) {
        int pos = F[code][0], width = F[code][1], frac = F[code][2];
        r = insert(r, pos, width, field(x, frac, width));
    } else if (code == 0x16 || code == 0x17) {
        int n = x10mod(x);
        uint64_t enc = (uint64_t)((n / 10) & 0x1ff) << 4 | (uint64_t)(n % 10);
        r = insert(r, code == 0x16 ? 0 : 13, 13, enc);
    } else if (code >= 0x1b && code <= 0x1f) {
        static const int first[] = {0, 0, 1, 2, 3}, count[] = {3, 1, 1, 1, 1};
        uint64_t v;
        if (x != x || x <= 0) v = 0;
        else if (x >= 4095.0 / 4096.0) v = 4095;
        else v = (uint64_t)floor(x * 4096.0);
        for (int i = 0; i < count[code - 0x1b]; i++) r = insert(r, 12 * (first[code - 0x1b] + i), 12, v);
    } else if (code == 0x00) {
        for (int i = 0; i < 6; i++) if (mask >> i & 1) r = insert(r, 8 * i, 8, (bits >> (8 * i)) & 0xff);
    } else if (code == 0x01) {
        for (int i = 0; i < 4; i++) if (mask >> (2 * i) & 3) r = insert(r, 12 * i, 12, (bits >> (16 * i + 4)) & 0xfff);
    } else if (code == 0x02 || code == 0x03) {
        uint64_t v;
        if (code == 0x02) v = (bits >> 4) & 0xfff;
        else {
            int32_t s = (int32_t)(uint32_t)bits; int64_t q = (int64_t)s >> 4;
            v = q < 0 ? 0 : q > 0xfff ? 0xfff : (uint64_t)q;
        }
        for (int i = 0; i < 3; i++) r = insert(r, 12 * i, 12, v);
    } else return 0;                            // (a code not modelled: no change)
    *reg = r & M48;
    return 1;
}

static void store(GEFOut *o, uint32_t a, uint64_t bits, int n, int mask)
{
    int code = (a >> 10) & 0x1f, send = (a >> 15) & 1;
    double x;
    if (n == 8) memcpy(&x, &bits, 8);
    else { uint32_t b = (uint32_t)((mask == 0xf0 ? bits >> 32 : bits) & M32); float f; memcpy(&f, &b, 4); x = f; }
    gef_convert(&o->reg, code, x, bits, mask);
    if (send) o->sink(o->ctx, (a >> 16) & 1, (a >> 3) & 0x7f, o->reg);
}

void gef_feed(GEFOut *o, uint32_t a, uint32_t v)
{
    if (a & 4) {
        if (o->pend && o->pa == (a & ~4u)) {
            uint32_t lo = o->pv; o->pend = 0;
            store(o, a & ~4u, (uint64_t)v << 32 | lo, 8, 0xff);
        } else { gef_flush(o); store(o, a & ~4u, (uint64_t)v << 32, 4, 0xf0); }
        return;
    }
    gef_flush(o); o->pend = 1; o->pa = a; o->pv = v;
}

void gef_flush(GEFOut *o)
{
    if (o->pend) { o->pend = 0; store(o, o->pa, o->pv, 4, 0x0f); }
}
