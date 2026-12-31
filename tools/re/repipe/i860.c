// i860.c -- slow, explicit i860XP interpreter for the RealityEngine GE reference model.
//
// Scope: what the GE code uses (by Ty's notes on it): no caches, TLB, interrupts,
// lock, I/O or big-endian mode, and of the traps only the trap instruction (exec1; the page
// tables it changes are ge.c's window()).  Little-endian only.  Memory and MMIO are supplied by the
// owner (the GE, ge.c) through ge_fetch(addr), ge_read(addr, size) and ge_write(addr, size, value).
// The graphics unit (fiadd/fisub, faddp, faddz, fzchkl/fzchks, form) and pst.d follow the
// i860 manual as MAME's i860 core implements it (src/devices/cpu/i860/i860dec.hxx, BSD-3,
// Jason Eckhardt): a one-stage graphics pipeline, the 64-bit MERGE register, the PSR's pixel
// size PS (bits 23:22: 0 = 8, 1 = 16, 2 = 32 bits) and pixel mask PM (bits 31:24).  The RE
// diagnostics' i860 simulator suite (ge_simtst.u) exercises them.
//
// Semantics are written from the i860 XR/XP manuals as remembered; the places that are
// least certain are marked UNSURE and are exactly the things the GE runtime routines
// (frcp + Newton divide, int<->double) let us check numerically.
//
// Exact arithmetic: a result is computed exactly and rounded once (ieee_round).  The exact value
// is a 128-bit integer times a power of two: a product of two doubles is 106 bits; for a sum, an
// addend more than 63 binary places below the other is replaced by a one-bit value of the same
// sign 64 places below, which rounds the same at any precision up to 53 bits (it stays strictly
// inside the same rounding interval: the larger addend's distance to any boundary is a multiple
// of its own last place).
#include "repipe.h"
#include <math.h>
#include <string.h>
#include <stdio.h>
#include <stdarg.h>
#include <stdlib.h>

static int32_t sx(uint64_t v, int b)
{
    v &= (b == 64 ? ~0ull : (1ull << b) - 1);
    return (int32_t)((v >> (b - 1)) & 1 ? (int64_t)v - (int64_t)(1ull << b) : (int64_t)v);
}

// EPSR bits 12:0 are read-only: processor type 7:0 (2 = i860XP) and stepping 12:8.  ge.u's
// startup (0xffea9560) treats a stepping below 3 as a simulator (messages go to stderr through
// trap, no trap handler installed), so the stepping must be >= 3.  3 itself is a GUESS.
#define EPSR_RO 0x1fff
#define EPSR_ID 0x0302

// ---- bits <-> values (b2f, b2d, f2b, dbits, qnan) ----
// Special values (i860 Programmer's Reference, May 1991, 2.6 / 3.2.3 / 9.3): the i860 generates
// only normals and zeros; infinities, NaNs and denormals are left to trap handlers, and with FTE
// clear (ge.u runs with FSR = 1) nothing traps.  So a single with exponent field 255 is taken as
// an ordinary number, 1.f x 2^128 (GUESS: the hardware computes on the fields, as its overflow
// results show), and results whose exponent overflows wrap (ieee_round).  Doubles keep IEEE
// meanings for field 2047 (a double can't hold 2^1024): rare, and the same in the JIT.
static uint64_t dbits(double x) { uint64_t b; memcpy(&b, &x, 8); return b; }
static double bitsd(uint64_t b) { double x; memcpy(&x, &b, 8); return x; }

static double b2f(uint32_t b)
{
    if ((b & 0x7f800000) == 0x7f800000) {               // field 255: 1.f x 2^128
        double v = ldexp(1.0 + (b & 0x7fffff) / 8388608.0, 128);
        return b >> 31 ? -v : v;
    }
    float f; memcpy(&f, &b, 4); return (double)f;
}
static double b2d(uint32_t lo, uint32_t hi) { return bitsd((uint64_t)hi << 32 | lo); }

static uint32_t f2b(double x)
{
    double ax = fabs(x);
    if (x == x && ldexp(1.0, 128) <= ax && ax < ldexp(1.0, 129)) {
        double m = nearbyint((ax / ldexp(1.0, 128) - 1.0) * 8388608.0);   // (round half even)
        return (x < 0 ? 0x80000000u : 0) | 0x7f800000u | ((uint32_t)(int64_t)m & 0x7fffff);
    }
    if (x != x) {
        uint64_t b = dbits(x); uint32_t lo = (uint32_t)b, hi = (uint32_t)(b >> 32);
        return (hi & 0x80000000u) | 0x7fc00000u | (((hi & 0xfffff) << 3 | lo >> 29) & 0x3fffff);
    }
    float f = (float)x; uint32_t b; memcpy(&b, &f, 4);  // (an overflow is infinity)
    return b;
}
static double qnan(double x) { return bitsd(dbits(x) | 0x0008000000000000ull); }
#define DEFAULT_NAN_BITS 0xfff8000000000000ull

// ---- exact values: (-1)^neg m 2^e ----
typedef struct { int neg; u128 m; int e; } Exact;

static int msb64(uint64_t x) { int n = 63; while (!(x >> n)) n--; return n; }
static int msb128(u128 x) { uint64_t hi = (uint64_t)(x >> 64); return hi ? 64 + msb64(hi) : msb64((uint64_t)x); }

static void decomp(double x, int *neg, uint64_t *m, int *e)
{
    uint64_t b = dbits(x); int ef = (int)((b >> 52) & 0x7ff);
    *neg = (int)(b >> 63);
    if (ef) { *m = (b & 0xfffffffffffffull) | 1ull << 52; *e = ef - 1075; }
    else { *m = b & 0xfffffffffffffull; *e = -1074; }
}
static Exact exact_of(double x)
{
    Exact q = {0, 0, 0}; if (x == 0) return q;
    uint64_t m; decomp(x, &q.neg, &m, &q.e); q.m = m; return q;
}
static Exact exact_mul(double a, double b)
{
    Exact q = {0, 0, 0}; if (a == 0 || b == 0) return q;
    int na, nb, ea, eb; uint64_t ma, mb;
    decomp(a, &na, &ma, &ea); decomp(b, &nb, &mb, &eb);
    q.neg = na ^ nb; q.m = (u128)ma * mb; q.e = ea + eb; return q;
}
static Exact exact_add(double a, double b)
{
    if (a == 0) return exact_of(b);
    if (b == 0) return exact_of(a);
    int na, nb, ea, eb; uint64_t ma, mb;
    decomp(a, &na, &ma, &ea); decomp(b, &nb, &mb, &eb);
    int ha = msb64(ma) + ea, hb = msb64(mb) + eb;
    if (hb > ha) {                                      // a: the larger
        int t; uint64_t tm;
        t = na; na = nb; nb = t; tm = ma; ma = mb; mb = tm; t = ea; ea = eb; eb = t; t = ha; ha = hb; hb = t;
    }
    if (ha - hb > 63) { mb = 1; eb = ha - 64; }         // (far below: see the header)
    int em = ea < eb ? ea : eb;
    u128 A = (u128)ma << (ea - em), B = (u128)mb << (eb - em);
    Exact q; q.e = em;
    if (na == nb) { q.m = A + B; q.neg = na; }
    else if (A >= B) { q.m = A - B; q.neg = na; }
    else { q.m = B - A; q.neg = nb; }
    return q;
}

// ieee_round: IEEE rounding of an exact result to double or single, with the FSR's rounding mode
// RM (bits 3:2: 0 nearest even, 1 down, 2 up, 3 toward zero) and FZ (bit 0: a result below the
// smallest normal becomes zero).  Checked by the RE diagnostics' i860 simulator suite.
static double ieee_round(Exact q, int dbl, int rm, int fz, double zsign)
{
    if (q.m == 0) return copysign(0.0, zsign);
    int p = dbl ? 53 : 24, emin = dbl ? -1022 : -126, emax = dbl ? 1023 : 127;
    int neg = q.neg;
    int e = msb128(q.m) + q.e;
    int qe = (e > emin ? e : emin) - (p - 1);
    u128 n; int up = 0;
    if (qe > q.e) {
        int s = qe - q.e;
        u128 rem; int gt, eq;
        if (s >= 128) { n = 0; rem = q.m; gt = 0; eq = 0; }   // (rem < half: m < 2^127)
        else {
            n = q.m >> s; rem = q.m & (((u128)1 << s) - 1);
            u128 half = (u128)1 << (s - 1);
            gt = rem > half; eq = rem == half;
        }
        if (rem) {
            if (rm == 0) up = gt || (eq && (n & 1));
            else if (rm == 1) up = neg;
            else if (rm == 2) up = !neg;
        }
        n += up;
    } else n = q.m << (q.e - qe);
    if (n) {
        int ev = msb128(n) + qe;
        if (ev >= emax + 1) {
            // overflow, no trap: "the result supplied by the CPU has the same mantissa as the
            // true result and has an exponent which is the low-order bits of the true result"
            // (9.3.2); a double's field 2047 stays infinity (see b2f)
            int E = ev + emax, Ew = E & (2 * emax + 1);
            double r;
            if (dbl && Ew == 2 * emax + 1) r = INFINITY;
            else r = ldexp((double)(uint64_t)n, qe - (E - Ew));
            return neg ? -r : r;
        }
        if (fz && ev < emin) n = 0;
    }
    if (n == 0) return neg ? -0.0 : 0.0;
    double r = ldexp((double)(uint64_t)n, qe);
    return neg ? -r : r;
}

static Val mkval(double x, int dbl) { Val v = {x, (uint8_t)dbl, 0, 0}; return v; }
static Val rawval(uint64_t r, int dbl) { Val v = {0.0, (uint8_t)dbl, 1, r}; return v; }
static const Val ZERO_S = {0.0, 0, 0, 0}, ZERO_D = {0.0, 1, 0, 0};

// ---- registers ----
static uint32_t R(I860 *c, int n) { return c->snap ? c->snap_r[n] : c->r[n]; }
static void setR(I860 *c, int n, uint64_t v) { if (n) c->r[n] = (uint32_t)v; }
static uint32_t F(I860 *c, int n) { return c->snap ? c->snap_f[n] : c->f[n]; }
static void setF(I860 *c, int n, uint64_t v) { if (n > 1) c->f[n] = (uint32_t)v; }
static double fget(I860 *c, int n, int dbl)
{
    if (dbl) { n &= ~1; return b2d(F(c, n), F(c, n + 1)); }
    return b2f(F(c, n));
}
static void fput(I860 *c, int n, Val v)
{
    if (v.israw) {
        if (v.dbl) { setF(c, n & ~1, v.raw & M32); setF(c, (n & ~1) + 1, v.raw >> 32); }
        else setF(c, n, v.raw & M32);
    } else if (v.dbl) {
        uint64_t b = dbits(v.x); setF(c, n & ~1, (uint32_t)b); setF(c, (n & ~1) + 1, b >> 32);
    } else setF(c, n, f2b(v.x));
}
static void rm_fz(I860 *c, int *rm, int *fz) { *rm = (c->cr[4] >> 2) & 3; *fz = c->cr[4] & 1; }

static Val arith(I860 *c, char op, double a, double b, int dbl)
{
    int rm, fz; rm_fz(c, &rm, &fz);
    if (!(isfinite(a) && isfinite(b))) {
        // NaNs as x86 has them (the JIT's): the first NaN operand, quieted, else an invalid
        // operation's default NaN (negative).  (The i860 traps on a NaN operand; ge.u meets them
        // converting all-ones words.)
        double x;
        if (a != a) x = qnan(a);
        else if (b != b) x = qnan(b);
        else {
            x = op == '+' ? a + b : (op == '-' ? a - b : a * b);
            if (x != x) x = bitsd(DEFAULT_NAN_BITS);
        }
        return mkval(dbl || !isfinite(x) ? x : b2f(f2b(x)), dbl);
    }
    Exact q; double zs;
    if (op == '*') {
        zs = copysign(1.0, a) * copysign(1.0, b);
        q = exact_mul(a, b);
        if (!fz && q.m && msb128(q.m) + q.e < (dbl ? -1022 : -126))
            q.e += dbl ? 2048 : 256;
        // (an underflow without FZ: the exponent wraps - the product times 2^2048, 2^256 for
        // singles: GUESS by analogy - for the trap handler to fix: the sim suite's 0x87/0x89/0x8c,
        // to the bit; with FZ, as ge.u runs, it flushes)
    } else {
        if (op == '-') b = -b;
        q = exact_add(a, b);
        zs = ((signbit(a) && signbit(b) && a == 0 && b == 0) || rm == 1) ? -1.0 : 1.0;   // (an exact zero:
        // -0 only from (-0) + (-0), or any exact zero rounding down)
    }
    return mkval(ieee_round(q, dbl, rm, fz, zs), dbl);
}

static Val cvt(I860 *c, double x, int dbl)
{
    if (dbl || !isfinite(x)) return mkval(x, dbl);
    int rm, fz; rm_fz(c, &rm, &fz);
    return mkval(ieee_round(exact_of(x), 0, rm, fz, copysign(1.0, x)), 0);
}
static Val mk(double x, int dbl) { if (!dbl) x = b2f(f2b(x)); return mkval(x, dbl); }

static uint32_t psr(I860 *c)
{
    uint32_t p = c->cr[1] & ~((1u << 2) | (1u << 3) | (0x1fu << 17));
    return p | (uint32_t)c->cc << 2 | (uint32_t)c->lcc << 3 | (uint32_t)c->sc << 17;
}
static void set_psr(I860 *c, uint32_t v) { c->cr[1] = v; c->cc = (v >> 2) & 1; c->lcc = (v >> 3) & 1; c->sc = (v >> 17) & 0x1f; }

static uint32_t ld(I860 *c, uint64_t a, int n) { return ge_read(c->ge, (uint32_t)a, n); }
static void st(I860 *c, uint64_t a, int n, uint32_t v) { ge_write(c->ge, (uint32_t)a, n, v); }

void i860_init(I860 *c, struct GE *ge)
{
    memset(c, 0, sizeof *c);
    c->cr[5] = EPSR_ID;
    c->KR = c->KI = c->T = ZERO_S;
    for (int i = 0; i < 3; i++) c->apipe[i] = c->mpipe[i] = ZERO_S;
    c->gpipe = ZERO_S;
    c->ge = ge;
}

// a branch: kind 0 none, 1 br (to t, delayed or not), 2 skip
typedef struct { int kind; uint32_t t; int delayed; } Br;
static const Br NOBR = {0, 0, 0};
static Br br(uint32_t t, int d) { Br b = {1, t, d}; return b; }

static Br fp(I860 *c, uint32_t w, uint32_t pc);

// a double's integer value modulo 2^64 (y is already truncated, rounded, floored or ceiled)
//
// A NaN or infinity gives the x86 indefinite integer, as gfx/i860jit.asm's vcvtsd2si does, and a line
// on stderr the first time.  GUESS as far as the i860 goes: its fix traps on an invalid operand (the
// i860 XP manual's FP exception), and neither the JIT nor this model takes that trap.  This used to
// halt, which ended a long session's replay after an hour while the emulator had carried on;
// getest -t must still equal this file, so both now do the same (a guest program sent a NaN vertex:
// a NaN ge.u turned into a coordinate is the guest's business, not a fault of the model).
static uint64_t int_bits(double y)
{
    if (!isfinite(y)) {
        static int said;
        if (!said) { said = 1; fprintf(stderr, "repipe: fix of a non-finite value (the first; carrying on as the JIT does)\n"); }
        return (uint64_t)1 << 63;
    }
    if (fabs(y) < 9.2e18) return (uint64_t)(int64_t)y;
    int neg; uint64_t m; int e; decomp(y, &neg, &m, &e);   // (|y| >= 2^63: an integer, e >= 10)
    uint64_t v = e >= 64 ? 0 : m << e;
    return neg ? (uint64_t)0 - v : v;
}

static Br exec1(I860 *c, uint32_t pc, uint32_t w)
{
    int op = w >> 26;
    int s2 = (w >> 21) & 31, d = (w >> 16) & 31, s1 = (w >> 11) & 31; uint32_t imm = w & 0xffff;
    if (op == 0x12) return fp(c, w, pc);
    if (op == 0 || op == 1 || op == 4 || op == 5) {      // loads
        uint64_t a;
        if (op & 1) a = (uint64_t)R(c, s2) + (uint64_t)(int64_t)sx(imm & (op >= 4 ? 0xfffe : 0xffff), 16);
        else a = (uint64_t)R(c, s2) + R(c, s1);
        int64_t v;
        if (op < 4) v = sx(ld(c, a, 1), 8);
        else if (w & 1) v = ld(c, a, 4);
        else v = sx(ld(c, a, 2), 16);
        setR(c, d, (uint64_t)v); return NOBR;
    }
    if (op == 3 || op == 7) {
        int64_t off = sx(((w >> 5) & 0xf800) | (w & 0x7ff), 16);
        uint64_t a = (uint64_t)R(c, s2) + (uint64_t)(op == 7 ? (off & ~1ll) : off);
        if (op == 3) st(c, a, 1, R(c, s1) & 0xff);
        else if (w & 1) st(c, a, 4, R(c, s1));
        else st(c, a, 2, R(c, s1) & 0xffff);
        return NOBR;
    }
    if (op == 2) { setF(c, d, R(c, s1)); return NOBR; }  // ixfr
    if (op == 8 || op == 9 || op == 10 || op == 11 || op == 0x18 || op == 0x19 || op == 0x0f || op == 0x0d) {
        int size = (w & 2) ? 4 : ((w & 4) ? 16 : 8);
        uint64_t a;
        if (op & 1) a = (uint64_t)R(c, s2) + (uint64_t)(int64_t)sx(imm & (size == 4 ? 0xfffc : 0xfff8), 16);
        else a = (uint64_t)R(c, s2) + R(c, s1);
        a &= M32;
        int nw = size / 4;
        if (op == 8 || op == 9) {                           // (loads first: one that blocks
            uint32_t words[4];                              // runs again whole)
            for (int k = 0; k < nw; k++) words[k] = ld(c, a + 4 * k, 4);
            if (w & 1) setR(c, s2, a);
            for (int k = 0; k < nw; k++) setF(c, d + k, words[k]);
        } else if (op == 10 || op == 11) {
            if (w & 1) setR(c, s2, a);
            for (int k = 0; k < nw; k++) st(c, a + 4 * k, 4, F(c, d + k));
        } else if (op == 0x18 || op == 0x19) {             // pfld: the 3-stage load pipe
            LoadSlot in; in.n = nw;
            for (int k = 0; k < nw; k++) in.w[k] = ld(c, a + 4 * k, 4);
            if (w & 1) setR(c, s2, a);
            LoadSlot out = c->lpipe[2];
            c->lpipe[2] = c->lpipe[1]; c->lpipe[1] = c->lpipe[0]; c->lpipe[0] = in;
            for (int k = 0; k < out.n; k++) setF(c, d + k, out.w[k]);
        } else if (op == 0x0d) {                            // flush
            if (w & 1) setR(c, s2, a);
        } else {                                            // pst.d
            if (w & 1) setR(c, s2, a);
            int ps = (c->cr[1] >> 22) & 3, pm = (c->cr[1] >> 24) & 0xff;
            int n = ps < 3 ? 8 >> ps : 8, sz = 8 / n;
            a &= ~7ull;
            uint64_t val = F(c, d & ~1) | (uint64_t)F(c, (d & ~1) + 1) << 32;
            c->cr[1] = (c->cr[1] & 0x00ffffff) | (uint32_t)((pm >> n) & 0xff) << 24;
            for (int i = 0; i < n; i++)
                if (pm >> i & 1) {
                    int o = i * sz;
                    st(c, a + o, sz <= 4 ? sz : 4, (uint32_t)((val >> (8 * o)) & (sz >= 8 ? ~0ull : (1ull << (8 * sz)) - 1)));
                }
        }
        return NOBR;
    }
    if ((op == 0x0c || op == 0x0e) && s2 >= 12) halt("control register %d at %08x", s2, pc);
    if (op == 0x0c) { setR(c, d, s2 == 1 ? psr(c) : c->cr[s2]); return NOBR; }     // ld.c
    if (op == 0x0e) {                                       // st.c
        if (s2 == 1) set_psr(c, R(c, s1));
        else if (s2 == 5) c->cr[5] = (R(c, s1) & ~EPSR_RO) | EPSR_ID;
        else c->cr[s2] = R(c, s1);
        return NOBR;
    }
    if (op == 0x10) return br(R(c, s1), 1);                 // bri
    if (op == 0x11) {                                       // trap
        // ge.u's one trap (sub_FFE603D4 in 5.3), how GE_PAGEKEY and GE_PAGELOAD change its page
        // tables in supervisor mode (docs/re-ge.md "ge.u's page tables").  As the i860
        // Programmer's Reference has it (May 1991, chapter 7): U and IM saved in PU and PIM and
        // cleared, IT set, FIR the trap's address, and on at GE_TRAP_HANDLER, not delayed.  ge.u's
        // handler clears the PSR before its return, a plain bri.  In dual mode the handler would
        // need DS and DIM, which ge.u never meets: halt there (and in a delay slot, i860_step).
        if (c->dual || c->enter_dual || c->leave_dual) halt("trap in dual mode at %08x", pc);
        uint32_t p = psr(c);
        set_psr(c, (p & ~0xf0u) | (p & 0x50u) << 1 | 0x100u);
        c->cr[0] = pc;
        return br(GE_TRAP_HANDLER, 0);
    }
    if (op == 0x13) {
        int cc_ = w & 31;
        if (cc_ == 2) { setR(c, 1, (uint64_t)pc + (c->dual ? 12 : 8)); return br(R(c, s1), 1); }   // calli
        if (cc_ == 1 || cc_ == 7 || cc_ == 4) return NOBR;
        halt("core escape %d at %08x", cc_, pc);
    }
    if (op >= 0x14 && op <= 0x17) {                        // btne / bte
        uint32_t a = (op & 1) ? (uint32_t)s1 : R(c, s1);
        uint32_t t = (uint32_t)(pc + 4 + (int64_t)sx(((w >> 5) & 0xf800) | (w & 0x7ff), 16) * 4);
        int eq = a == R(c, s2);
        if (eq == (op >= 0x16)) return br(t, 0);
        return NOBR;
    }
    if (op == 0x2d) {                                       // bla (UNSURE details)
        uint32_t t = (uint32_t)(pc + 4 + (int64_t)sx(((w >> 5) & 0xf800) | (w & 0x7ff), 16) * 4);
        int64_t a1 = sx(R(c, s1), 32), a2 = sx(R(c, s2), 32);
        int lcc_t = a2 >= -a1 ? 1 : 0;
        setR(c, s2, (uint64_t)(a1 + a2));
        int taken = c->lcc; c->lcc = lcc_t;
        if (taken) return br(t, 1);
        return NOBR;
    }
    if (op >= 0x1a && op <= 0x1f) {
        uint32_t t = (uint32_t)(pc + 4 + (int64_t)sx(w & 0x3ffffff, 26) * 4);
        if (op == 0x1a) return br(t, 1);
        if (op == 0x1b) { setR(c, 1, (uint64_t)pc + (c->dual ? 12 : 8)); return br(t, 1); }
        int want = (op == 0x1c || op == 0x1d) ? 1 : 0;
        // in a pair, the CC from before it (GUESS, from ge.u's sine range checks: pfgt x > pi
        // next to "bnc general", each compare tested by the next pair's branch)
        int cc_ = c->snap ? c->snap_cc : c->cc;
        if (op == 0x1c || op == 0x1e) return cc_ == want ? br(t, 0) : NOBR;
        if (cc_ == want) return br(t, 1);
        Br s = {2, 0, 0}; return s;                          // bc.t / bnc.t not taken: skip
    }
    if (op >= 0x20) {                                       // integer ALU
        int I = op & 1;
        uint64_t a, b = R(c, s2), v;
        if (I) a = (op == 0x21 || op == 0x23 || op == 0x25 || op == 0x27) ? ((uint64_t)(int64_t)sx(imm, 16) & M32) : imm;
        else a = R(c, s1);
        int k = op & ~1;
        if (k == 0x20) { v = a + b; c->cc = (v >> 32) & 1; }                            // addu
        else if (k == 0x22) { v = a - b; c->cc = b <= a; }                              // subu: CC = src2 <= src1
        else if (k == 0x24) { v = a + b; c->cc = (int64_t)sx(b, 32) < -(int64_t)sx(a, 32); }   // adds: src2 < -src1
        else if (k == 0x26) { v = a - b; c->cc = sx(b, 32) > sx(a, 32); }               // subs: src2 > src1
        else if (k == 0x28) v = b << (a & 31);
        else if (k == 0x2a) { c->sc = a & 31; v = b >> c->sc; }
        else if (k == 0x2c) v = (((a & M32) << 32 | b) >> c->sc);
        else if (k == 0x2e) v = (uint64_t)(int64_t)(sx(b, 32) >> (a & 31));
        else if (op == 0x30 || op == 0x31) { v = a & b; c->cc = (v & M32) == 0; }
        else if (op == 0x33) { v = ((uint64_t)imm << 16) & b; c->cc = (v & M32) == 0; }
        else if (op == 0x34 || op == 0x35) { v = ~a & b; c->cc = (v & M32) == 0; }
        else if (op == 0x37) { v = ~((uint64_t)imm << 16) & b; c->cc = (v & M32) == 0; }
        else if (op == 0x38 || op == 0x39) { v = a | b; c->cc = (v & M32) == 0; }
        else if (op == 0x3b) { v = ((uint64_t)imm << 16) | b; c->cc = (v & M32) == 0; }
        else if (op == 0x3c || op == 0x3d) { v = a ^ b; c->cc = (v & M32) == 0; }
        else if (op == 0x3f) { v = ((uint64_t)imm << 16) ^ b; c->cc = (v & M32) == 0; }
        else halt("alu op %02x at %08x", op, pc);
        setR(c, d, v); return NOBR;
    }
    halt("op %02x at %08x (%08x)", op, pc, w);
}

// ---- floating point ----
// DPC: (Mop1, Mop2, Aop1, Aop2, Tload, Kload); operand codes K s1 s2 T A M.  UNSURE (from memory of
// the manual).
enum { OK_, OS1, OS2, OT, OA, OM };
static const signed char DPC[16][6] = {
    [0x0] = {OK_, OS2, OS1, OM, 0, 0}, [0x1] = {OK_, OS2, OT, OM, 0, 1},
    [0x2] = {OK_, OS2, OS1, OA, 1, 0}, [0x3] = {OK_, OS2, OT, OA, 1, 1},
    [0x8] = {OK_, OA, OS1, OS2, 1, 0}, [0x9] = {OS1, OS2, OA, OM, 0, 0},
    [0xa] = {OK_, OA, OS1, OS2, 0, 0}, [0xb] = {OS1, OS2, OT, OA, 1, 0},
    [0xd] = {OS1, OS2, OT, OM, 0, 0}, [0xf] = {OS1, OS2, OT, OA, 0, 0},
};

static void apush(I860 *c, Val v, int d)
{
    Val out = c->apipe[2]; c->apipe[2] = c->apipe[1]; c->apipe[1] = c->apipe[0]; c->apipe[0] = v;
    if (d) fput(c, d, out);
}
// The multiplier's three stages: single precision goes 1 -> 2 -> 3, double precision 1 -> 3 with
// stage 2 a double 0: fitted to the sim suite's 0x89 (.ss after .dd ... C, D: C, then 0.0, then
// D).  Returns the result leaving.
static Val mshift(I860 *c, Val v, int n)
{
    Val m1 = c->mpipe[0], m2 = c->mpipe[1], m3 = c->mpipe[2];
    if (n == 3) { c->mpipe[0] = v; c->mpipe[1] = m1; c->mpipe[2] = m2; }
    else { c->mpipe[0] = v; c->mpipe[1] = ZERO_D; c->mpipe[2] = m1; }
    return m3;
}
static void mpush(I860 *c, Val v, int d, int n) { Val out = mshift(c, v, n); if (d) fput(c, d, out); }
static void gpush(I860 *c, Val v, int d) { Val out = c->gpipe; c->gpipe = v; if (d) fput(c, d, out); }

static Val rekind(Val v, int dbl)
{
    if (v.israw || v.dbl == dbl) return v;
    if (dbl) {
        uint32_t b = f2b(v.x);
        return mkval(b2d((b & 0x7fffff) << 29, (b >> 31) << 31 | ((b >> 23) & 0xff) << 20 | (b & 0x7fffff) >> 3), 1);
    }
    uint64_t bb = dbits(v.x); uint32_t lo = (uint32_t)bb, hi = (uint32_t)(bb >> 32);
    return mkval(b2f((hi >> 31) << 31 | ((hi >> 20) & 0xff) << 23 | (hi & 0xfffff) << 3 | lo >> 29), 0);
}

static void dualop(I860 *c, int P, int S, int Rr, int o, int s1, int s2, int d)
{
    int dpc = o & 0xf, sub = (o >> 4) & 1, kk, base;
    if (dpc == 4 || dpc == 5 || dpc == 6 || dpc == 7 || dpc == 0xc || dpc == 0xe) { kk = 'I'; base = dpc & ~4; }
    else { kk = 'R'; base = dpc; }
    const signed char *t = DPC[base];
    // the multiplier's depth follows the precision of its source operands (manual 8.1.3: two
    // stages for double sources, three for single; it was keyed on the result precision, which
    // left ge.u's .sd setup one stage late: its triangles' edge values landed one register along
    // and its texture setup read the wrong products)
    int nM = !S ? 3 : 2;
    Val Aout = c->apipe[2], Mout = c->mpipe[2];
    Val src[6];
    src[OS1] = mkval(fget(c, s1, S), S); src[OS2] = mkval(fget(c, s2, S), S);
    src[OT] = c->T; src[OA] = P ? Aout : Mout; src[OM] = Mout;
    // K-load (r2pt, r2apt, i2pt, i2apt): this instruction's multiply still uses K's old value,
    // and K takes fsrc1 for the ones after (as T: below).  The manual's graphics transform
    // (example 12-22, step 14: "d.i2apt.ss VY, M24, Ux" loads the next vertex's y into KI while
    // its multiplier stage shows y24, the current vertex's y times M24) says so; loaded first,
    // ge.u's colour-plane setup (0xFFE76078, "d.r2pt.ss f8, f15, f21") multiplied alpha's
    // first difference by f8 instead of the old KR, and every smooth alpha plane came out wrong
    // while R, G and B (which reach KR through ra1s2) were right: backtrace's glass sphere.
    src[OK_] = kk == 'R' ? c->KR : c->KI;
    // T, KR and KI keep a single value's bits unconverted (manual 8.4: the exponent padded with
    // zeros in bits 10..8, the fraction in 29 low zeros), so a value of the other precision is
    // its bits read as this one's: K goes to the multiplier (source precision), T to the adder
    // (result precision)
    src[OK_] = rekind(src[OK_], S); src[OT] = rekind(src[OT], Rr);
    Val mres = arith(c, '*', src[t[0]].x, src[t[1]].x, Rr);
    // The adder takes a register operand at the result precision (the multiplier at the source
    // precision): FOUND in ge.u's triangle setup (0xFFE75BD0..0xFFE75BF8), where pfmul.sd leaves
    // each edge's x term as a double in f20:f21 / f16:f17 and r2p1.sd adds it to the y term
    // leaving the multiplier.  Read single, only the low word (-0) got in: every edge value lost
    // its x term and triangles snapped to 2 pixels (the cracks).
    Val srcA[6]; memcpy(srcA, src, sizeof src);
    srcA[OS1] = mkval(fget(c, s1, Rr), Rr); srcA[OS2] = mkval(fget(c, s2, Rr), Rr);
    Val ares = arith(c, sub ? '-' : '+', srcA[t[2]].x, srcA[t[3]].x, Rr);
    if (t[4]) c->T = Mout;
    if (t[5]) { if (kk == 'R') c->KR = src[OS1]; else c->KI = src[OS1]; }   // (after its use: above)
    c->apipe[2] = c->apipe[1]; c->apipe[1] = c->apipe[0]; c->apipe[0] = ares;
    mshift(c, mres, nM);
    if (d) fput(c, d, P ? Aout : Mout);
}

static Br fp(I860 *c, uint32_t w, uint32_t pc)
{
    int s2 = (w >> 21) & 31, d = (w >> 16) & 31, s1 = (w >> 11) & 31;
    int P = (w >> 10) & 1, S = (w >> 8) & 1, Rr = (w >> 7) & 1, o = w & 0x7f;
    // A pipelined op stores the result leaving its pipeline before it reads its sources: a source
    // that is also its destination reads that result (GUESS, from ge.u's sine range reduction:
    // "pfsub f16, f25, f16" right as x/2pi + 1.5*2^23 leaves the adder must see it in f16).  In a
    // pair, its own sources see it too (the snapshot follows).
    if (d > 1) {
        const Val *out = NULL;
        if (o < 0x20) out = P ? &c->apipe[2] : &c->mpipe[2];
        else if (P && (o == 0x20 || o == 0x24)) out = &c->mpipe[2];
        else if (P && (o == 0x30 || o == 0x31 || o == 0x32 || o == 0x33 || o == 0x34 || o == 0x35 || o == 0x3a)) out = &c->apipe[2];
        else if (P && (o == 0x49 || o == 0x4d || o == 0x50 || o == 0x51 || o == 0x57 || o == 0x5f || o == 0x5a)) out = &c->gpipe;
        if (out) {
            Val ov = *out;
            fput(c, d, ov);
            if (c->snap) {
                if (ov.dbl) { c->snap_f[d & ~1] = c->f[d & ~1]; c->snap_f[(d & ~1) + 1] = c->f[(d & ~1) + 1]; }
                else c->snap_f[d] = c->f[d];
            }
        }
    }
    if (o < 0x20) { dualop(c, P, S, Rr, o, s1, s2, d); return NOBR; }
    if (o == 0x20 || o == 0x24) {                           // fmul / pfmul3
        Val v = arith(c, '*', fget(c, s1, S), fget(c, s2, S), Rr);
        if (P) { mpush(c, v, d, (o == 0x24 || !S) ? 3 : 2); return NOBR; }   // (depth: the SOURCE precision)
        c->mpipe[2] = v; fput(c, d, v); return NOBR;        // (a scalar result stays in the last
                                                            // stage: the sim suite's 0x8f)
    }
    if (o == 0x21) {                                        // fmlow.dd (integer multiply use; bit 53 UNSURE)
        uint64_t a = (F(c, s1 & ~1) | (uint64_t)F(c, (s1 & ~1) + 1) << 32) & ((1ull << 53) - 1);
        uint64_t b = (F(c, s2 & ~1) | (uint64_t)F(c, (s2 & ~1) + 1) << 32) & ((1ull << 53) - 1);
        u128 p = (u128)a * b;
        uint64_t r = ((uint64_t)p & ((1ull << 53) - 1)) | ((uint64_t)((p >> 105) & 1) << 53);
        Val v = rawval(r, 1); c->mpipe[2] = v; fput(c, d, v); return NOBR;
    }
    if (o == 0x22 || o == 0x23) {                           // frcp / frsqr (exact; UNSURE: the real table)
        // zero (and frsqr of a negative) is a source exception, no trap with FTE clear: the
        // table's answer goes through, taken as for exponent field 0 (GUESS: 2^-127 / 2^-1023,
        // the sign ignored by frsqr)
        double x = fget(c, s2, S);
        double lo = Rr ? ldexp(1.0, -1023) : ldexp(1.0, -127), v;
        if (o == 0x22) v = x != 0 ? 1.0 / x : copysign(1.0 / lo, x);
        else v = 1.0 / sqrt(x != 0 ? fabs(x) : lo);
        Val vv = mk(v, Rr); c->mpipe[2] = vv; fput(c, d, vv); return NOBR;
    }
    if (o == 0x30 || o == 0x31 || o == 0x33 || o == 0x32 || o == 0x3a || o == 0x34 || o == 0x35) {
        Val v; int has = 1;
        if (o == 0x30) v = arith(c, '+', fget(c, s1, S), fget(c, s2, S), Rr);
        else if (o == 0x31) v = arith(c, '-', fget(c, s1, S), fget(c, s2, S), Rr);
        else if (o == 0x33) v = cvt(c, fget(c, s1, S), Rr);
        else if (o == 0x32 || o == 0x3a) {
            double x = fget(c, s1, S), y; int rm, fz; rm_fz(c, &rm, &fz);
            if (o == 0x3a || rm == 3) y = trunc(x);
            else if (rm == 0) y = nearbyint(x);
            else if (rm == 1) y = floor(x);
            else y = ceil(x);
            uint64_t n = int_bits(y);
            v = rawval(Rr ? n : (n & M32), Rr);
        } else {
            double a = fget(c, s1, S), b = fget(c, s2, S);      // pfgt: CC = a > b; pfle: CC CLEARED
            c->cc = o == 0x35 ? (a == b) : (Rr ? !(a <= b) : (a > b));   // when a <= b, else set
            // (MAME insn_fcmp; ge.u's clip tests are "pfle min, v; bnc inside"); pfeq: CC = a == b
            has = 0;
        }
        if (P) { apush(c, has ? v : ZERO_S, d); return NOBR; }
        if (has) { c->apipe[2] = v; fput(c, d, v); }
        return NOBR;
    }
    if (o == 0x40) {                                        // fxfr (the graphics unit's: its
                                                            // stage is lost, manual 8.5.3)
        c->gpipe = rawval(F(c, s1), 0);
        setR(c, d, F(c, s1)); return NOBR;
    }
    if (o == 0x49 || o == 0x4d) {                           // fiadd / fisub
        Val v;
        if (S || Rr) {
            uint64_t a = F(c, s1 & ~1) | (uint64_t)F(c, (s1 & ~1) + 1) << 32;
            uint64_t b = F(c, s2 & ~1) | (uint64_t)F(c, (s2 & ~1) + 1) << 32;
            v = rawval(o == 0x49 ? a + b : a - b, 1);
        } else v = rawval((uint32_t)(o == 0x49 ? F(c, s1) + F(c, s2) : F(c, s1) - F(c, s2)), 0);
        if (P) { gpush(c, v, d); return NOBR; }
        c->gpipe = v; fput(c, d, v); return NOBR;
    }
    if (o == 0x50 || o == 0x51 || o == 0x57 || o == 0x5f || o == 0x5a) {
        uint64_t a = F(c, s1 & ~1) | (uint64_t)F(c, (s1 & ~1) + 1) << 32;
        uint64_t b = F(c, s2 & ~1) | (uint64_t)F(c, (s2 & ~1) + 1) << 32, r;
        if (o == 0x50) {                                    // faddp
            r = a + b;
            int ps = (c->cr[1] >> 22) & 3, sh; uint64_t m;
            if (ps == 0) { sh = 8; m = 0xff00ff00ff00ff00ull; }
            else if (ps == 1) { sh = 6; m = 0xfc00fc00fc00fc00ull; }
            else { sh = 8; m = 0xff000000ff000000ull; }
            c->merge = ((c->merge >> sh) & ~m) | (r & m);
        } else if (o == 0x51) {                             // faddz
            r = a + b; uint64_t m = 0xffff0000ffff0000ull;
            c->merge = ((c->merge >> 16) & ~m) | (r & m);
        } else if (o == 0x5a) { r = a | c->merge; c->merge = 0; }   // form
        else {                                              // fzchkl / fzchks
            int pm = (c->cr[1] >> 24) & 0xff;
            int n = o == 0x5f ? 4 : 2, bits = o == 0x5f ? 16 : 32;
            pm >>= n; r = 0; uint64_t mk_ = bits == 64 ? ~0ull : (1ull << bits) - 1;
            for (int i = 0; i < n; i++) {
                uint64_t z1 = a >> (i * bits) & mk_, z2 = b >> (i * bits) & mk_;
                if (z2 <= z1) { r |= z2 << (i * bits); pm |= 1 << (8 - n + i); }
                else { r |= z1 << (i * bits); pm &= ~(1 << (8 - n + i)); }
            }
            c->cr[1] = (c->cr[1] & 0x00ffffff) | (uint32_t)(pm & 0xff) << 24;
            c->merge = 0;
        }
        Val v = rawval(r, 1);
        if (P) { gpush(c, v, d); return NOBR; }
        c->gpipe = v; fput(c, d, v); return NOBR;
    }
    halt("fp op %02x P=%d at %08x (%08x)", o, P, pc, w);
}

// ---- sequencing ----
static int abs_load(uint32_t w, uint32_t *a, int *n)
{
    int op = w >> 26; uint32_t imm = w & 0xffff;
    if ((w >> 21) & 31) return 0;
    if (op == 1 || op == 5) {
        *a = (uint32_t)(int64_t)sx(imm & (op >= 4 ? 0xfffe : 0xffff), 16);
        *n = op < 4 ? 1 : ((w & 1) ? 4 : 2); return 1;
    }
    if (op == 9 || op == 0x19) {
        int size = (w & 2) ? 4 : ((w & 4) ? 16 : 8);
        *a = (uint32_t)(int64_t)sx(imm & (size == 4 ? 0xfffc : 0xfff8), 16); *n = size; return 1;
    }
    return 0;
}

static Br unit(I860 *c, uint32_t pc, int *size)
{
    if (c->dual) {
        if (pc & 7) halt("dual pair misaligned %08x", pc);
        uint32_t wf = ge_fetch(c->ge, pc), wc = ge_fetch(c->ge, pc + 4);
        uint32_t la; int ln;
        // a pair whose core half would block on the GEF (ge.u reads its command so, with pfld
        // 0x2000(r0) next to a pfmul) waits whole: nothing of it has run (GUESS: the hardware
        // stalls the pair; running the FP half on every retry pushed its pipeline once per wakeup)
        if (abs_load(wc, &la, &ln) && ge_would_block(c->ge, la, ln)) ge_idle(c->ge);
        if (c->trace) { c->trace(c->trace_ctx, pc, wf); c->trace(c->trace_ctx, pc + 4, wc); }
        memcpy(c->snap_r, c->r, sizeof c->r); memcpy(c->snap_f, c->f, sizeof c->f); c->snap = 1;
        c->snap_cc = c->cc;         // (the core half's bc/bnc test the CC from before the pair,
                                    // as its register reads: see exec1)
        int dbit = (wf >> 9) & 1;
        Br b1 = exec1(c, pc, wf);
        // a compare's CC stands when the core half sets CC too (manual 8.6.1, rule 4; ge.u pairs
        // pfgt with andnot in its triangle setup, 0xFFE75B20, and branches on the sign)
        int fcc = -1;
        if (wf >> 26 == 0x12 && ((wf & 0x7f) == 0x34 || (wf & 0x7f) == 0x35)) fcc = c->cc;
        Br b2 = exec1(c, pc + 4, wc);
        if (fcc >= 0) c->cc = fcc;
        c->snap = 0;
        if (!dbit && c->leave_dual == 0) c->leave_dual = 2;
        c->icount += 2;
        *size = 8;
        return b2.kind ? b2 : b1;
    }
    uint32_t w = ge_fetch(c->ge, pc);
    if (c->trace) c->trace(c->trace_ctx, pc, w);
    // (d.fnop, a core instruction, can't start dual mode: manual 8.6; it can end it, above)
    if (w >> 26 == 0x12 && ((w >> 9) & 1) && c->enter_dual == 0) c->enter_dual = 2;
    Br b = exec1(c, pc, w);
    c->icount += 1;
    *size = 4;
    return b;
}

static void tick_mode(I860 *c)
{
    if (c->enter_dual) {
        if (--c->enter_dual == 0) { c->dual = 1; c->leave_dual = 0; }
    } else if (c->leave_dual) {
        if (--c->leave_dual == 0) c->dual = 0;
    }
}

// REPIPE_BRANCHES set: the last taken branches of every GE, printed when the model halts (for
// finding where a GE left its code)
#define BR_RING 256
static struct { I860 *c; uint32_t from, to; uint64_t icount; } br_ring[BR_RING];
static unsigned br_n; static int br_on = -1;
static void br_dump(void)
{
    unsigned k = br_n > BR_RING ? br_n - BR_RING : 0;
    for (; k < br_n; k++)
        fprintf(stderr, "  ge %p  %08x -> %08x  (icount %llu)\n", (void *)br_ring[k % BR_RING].c,
                br_ring[k % BR_RING].from, br_ring[k % BR_RING].to, (unsigned long long)br_ring[k % BR_RING].icount);
}

void i860_step(I860 *c)
{
    uint32_t pc = c->pc; int n;
    if (br_on < 0) { br_on = getenv("REPIPE_BRANCHES") != NULL; if (br_on) atexit(br_dump); }
    // A delay unit that blocked on the Command register (below) runs again whole, then the branch
    // taken before it: the hardware only stalls the bus, so nothing runs twice.  Running the branch
    // again counted a bla's loop twice: ge.u's loop at 0xFFE7C618 (bla with pfld 0x2000(r0) in its
    // delay slot: a packet a turn) ended a packet early whenever it outran the CP (2026-11-15)
    if (c->pend) {
        int n2; Br b2 = unit(c, pc, &n2);
        tick_mode(c);
        if (b2.kind == 1) halt("branch in delay slot at %08x", pc);
        c->pend = 0; c->pc = c->pend_t;
        return;
    }
    Br b = unit(c, pc, &n);
    tick_mode(c);
    uint32_t nxt = pc + n;
    if (!b.kind) { c->pc = nxt; return; }
    if (b.kind == 2) { tick_mode(c); c->pc = nxt + (c->dual ? 8 : 4); return; }
    if (b.delayed) {
        c->pc = nxt; c->pend = 1; c->pend_t = b.t;      // (if the delay unit blocks: above)
        int n2; Br b2 = unit(c, nxt, &n2);
        c->pend = 0;
        tick_mode(c);
        if (b2.kind == 1) halt("branch in delay slot at %08x", nxt);
    }
    if (br_on) { unsigned k = br_n++ % BR_RING; br_ring[k].c = c; br_ring[k].from = pc; br_ring[k].to = b.t; br_ring[k].icount = c->icount; }
    c->pc = b.t;
}

// a value in flight as bits (repipe --steps): raw bits, a double's, a single's
uint64_t i860_val_bits(Val v)
{
    if (v.israw) return v.raw;
    if (v.dbl) return dbits(v.x);
    return f2b(v.x);
}
