/* fpe.c - fpe [FILE]: what a program sees of floating point where the FPU gives up
 *
 *   The R3010 and the R4000's FPU leave denormals, tiny results and some others to the operating system: they raise
 *   "unimplemented operation", and IRIX's kernel computes the result.  This runs every operation of a MIPS I program
 *   on all pairs of awkward numbers and on pairs near the limits, in the four rounding modes: in a loop over an array,
 *   often, then one by one for the flags in FCR31.  A line for each operation and mode has a checksum of the results
 *   and one of the flags; FILE gets them all (results, then a byte of flags each), to compare two emulators or
 *   machines number by number.
 *
 *   cc -O2 -mips1 -o fpe fpe.c        IRIX 5.3 (-n32 -mips3 on 6.x)
 */
#include <stdio.h>
#include <sys/types.h>
#include <sys/fpu.h>

#define NMAX 4000
#define REPS 40

typedef union { double d; unsigned u[2]; } D;
typedef union { float f; unsigned u; } F;

static D da[NMAX], db[NMAX], dc[NMAX];
static F fa[NMAX], fb[NMAX], fc[NMAX];
static int ic[NMAX];
static unsigned char fl[NMAX];
static int n;
static FILE *out;
static unsigned seed = 12345;

static unsigned rnd(void)
{
    seed = seed * 1664525 + 1013904223;
    return (seed >> 16) | ((seed * 69069 + 1) & 0xffff0000);
}

#define LOOP(NAME, A, B, C, X) \
static void NAME(int from, int to) { int i; for (i = from; i < to; i++) { X; } }

LOOP(adds, 0, 0, 0, fc[i].f = fa[i].f + fb[i].f)
LOOP(subs, 0, 0, 0, fc[i].f = fa[i].f - fb[i].f)
LOOP(muls, 0, 0, 0, fc[i].f = fa[i].f * fb[i].f)
LOOP(divs, 0, 0, 0, fc[i].f = fa[i].f / fb[i].f)
LOOP(negs, 0, 0, 0, fc[i].f = -fa[i].f)
LOOP(mas, 0, 0, 0, fc[i].f = fa[i].f * fb[i].f + fa[i].f)
LOOP(addd, 0, 0, 0, dc[i].d = da[i].d + db[i].d)
LOOP(subd, 0, 0, 0, dc[i].d = da[i].d - db[i].d)
LOOP(muld, 0, 0, 0, dc[i].d = da[i].d * db[i].d)
LOOP(divd, 0, 0, 0, dc[i].d = da[i].d / db[i].d)
LOOP(negd, 0, 0, 0, dc[i].d = -da[i].d)
LOOP(mad, 0, 0, 0, dc[i].d = da[i].d * db[i].d + da[i].d)
LOOP(cvtsd, 0, 0, 0, fc[i].f = da[i].d)
LOOP(cvtds, 0, 0, 0, dc[i].d = fa[i].f)
LOOP(cvtws, 0, 0, 0, ic[i] = (int)fa[i].f)
LOOP(cvtwd, 0, 0, 0, ic[i] = (int)da[i].d)
LOOP(cvtsw, 0, 0, 0, fc[i].f = (float)(int)fa[i].u)
LOOP(cvtdw, 0, 0, 0, dc[i].d = (double)(int)da[i].u[1])
LOOP(lts, 0, 0, 0, ic[i] = fa[i].f < fb[i].f)
LOOP(les, 0, 0, 0, ic[i] = fa[i].f <= fb[i].f)
LOOP(eqs, 0, 0, 0, ic[i] = fa[i].f == fb[i].f)
LOOP(ltd, 0, 0, 0, ic[i] = da[i].d < db[i].d)
LOOP(led, 0, 0, 0, ic[i] = da[i].d <= db[i].d)
LOOP(eqd, 0, 0, 0, ic[i] = da[i].d == db[i].d)

static struct { char *name; void (*f)(int, int); int res; } ops[] = {
    {"add.s", adds, 0}, {"sub.s", subs, 0}, {"mul.s", muls, 0}, {"div.s", divs, 0}, {"neg.s", negs, 0},
    {"mul.s add.s", mas, 0},
    {"add.d", addd, 1}, {"sub.d", subd, 1}, {"mul.d", muld, 1}, {"div.d", divd, 1}, {"neg.d", negd, 1},
    {"mul.d add.d", mad, 1},
    {"cvt.s.d", cvtsd, 0}, {"cvt.d.s", cvtds, 1}, {"cvt.w.s", cvtws, 2}, {"cvt.w.d", cvtwd, 2},
    {"cvt.s.w", cvtsw, 0}, {"cvt.d.w", cvtdw, 1},
    {"c.lt.s", lts, 2}, {"c.le.s", les, 2}, {"c.eq.s", eqs, 2},
    {"c.lt.d", ltd, 2}, {"c.le.d", led, 2}, {"c.eq.d", eqd, 2},
    {0, 0, 0}
};

static unsigned dspec[][2] = {
    {0, 0}, {0, 1}, {0, 0x12345678}, {0x00000800, 0}, {0x000fffff, 0xffffffff}, {0x00100000, 0}, {0x00100000, 1},
    {0x00200000, 0}, {0x1ff00000, 0}, {0x20000000, 0}, {0x36a00000, 0}, {0x38000000, 0}, {0x380fffff, 0xe0000000},
    {0x380fffff, 0xffffffff}, {0x38100000, 0}, {0x3ca00000, 0}, {0x3fdfffff, 0xffffffff}, {0x3fe00000, 0},
    {0x3ff00000, 0}, {0x3ff80000, 0}, {0x40000000, 0}, {0x400921fb, 0x54442d18}, {0x41dfffff, 0xffc00000},
    {0x41e00000, 0}, {0x47efffff, 0xe0000000}, {0x47efffff, 0xf0000000}, {0x5fe00000, 0}, {0x7fe00000, 0},
    {0x7fefffff, 0xffffffff}, {0x7ff00000, 0}, {0x7ff7ffff, 0xffffffff}
};
static unsigned fspec[] = {
    0, 1, 0x1234, 0x00400000, 0x007fffff, 0x00800000, 0x00800001, 0x01000000, 0x1f800000, 0x20000000, 0x33800000,
    0x3effffff, 0x3f000000, 0x3f800000, 0x3fc00000, 0x40000000, 0x40490fdb, 0x4effffff, 0x4f000000, 0x5f800000,
    0x7f000000, 0x7f7fffff, 0x7f800000, 0x7fbfffff
};
#define NF (sizeof fspec / sizeof fspec[0])
#define ND (sizeof dspec / sizeof dspec[0])

static void operands(void)
{
    int i, j, k;
    n = 0;
    for (i = 0; i < 2 * ND; i++)
        for (j = 0; j < 2 * ND && n < 3000; j++) {
            if (i >= ND && j >= ND && ((i ^ j) & 3)) continue;
            da[n].u[0] = dspec[i % ND][0] | (i >= ND ? 0x80000000 : 0); da[n].u[1] = dspec[i % ND][1];
            db[n].u[0] = dspec[j % ND][0] | (j >= ND ? 0x80000000 : 0); db[n].u[1] = dspec[j % ND][1];
            fa[n].u = fspec[i % NF] | (i >= ND ? 0x80000000 : 0);
            fb[n].u = fspec[(j + i / NF) % NF] | (j >= ND ? 0x80000000 : 0);
            n++;
        }
    for (; n < NMAX; n++) {                     /* pairs whose product, quotient, sum are near the limits */
        k = rnd() % 5;
        da[n].u[0] = rnd(); da[n].u[1] = rnd(); db[n].u[0] = rnd(); db[n].u[1] = rnd();
        fa[n].u = rnd(); fb[n].u = rnd();
        if (k == 0) {
            da[n].u[0] = (da[n].u[0] & 0x800fffff) | ((rnd() % 60) << 20);
            db[n].u[0] = (db[n].u[0] & 0x800fffff) | ((rnd() % 60) << 20);
            fa[n].u = (fa[n].u & 0x807fffff) | ((rnd() % 26) << 23);
            fb[n].u = (fb[n].u & 0x807fffff) | ((rnd() % 26) << 23);
        } else if (k == 1) {
            i = rnd() % 1000; j = 1023 - 54 + rnd() % 60 - i; if (j < 0) j = 0;
            da[n].u[0] = (da[n].u[0] & 0x800fffff) | (i << 20);
            db[n].u[0] = (db[n].u[0] & 0x800fffff) | (j << 20);
            i = rnd() % 120; j = 127 - 25 + rnd() % 30 - i; if (j < 0) j = 0;
            fa[n].u = (fa[n].u & 0x807fffff) | (i << 23);
            fb[n].u = (fb[n].u & 0x807fffff) | (j << 23);
        } else if (k == 2) {
            i = 1023 - 54 + rnd() % 60; j = 2046 - rnd() % 40;
            da[n].u[0] = (da[n].u[0] & 0x800fffff) | (rnd() % 60 << 20);
            db[n].u[0] = (db[n].u[0] & 0x800fffff) | ((i < 0 ? 0 : i) << 20);
            fa[n].u = (fa[n].u & 0x807fffff) | ((254 - rnd() % 20) << 23);
            fb[n].u = (fb[n].u & 0x807fffff) | ((127 - rnd() % 25) << 23);
        } else if (k == 3) {
            i = 1023 + rnd() % 40;
            da[n].u[0] = (da[n].u[0] & 0x800fffff) | (i << 20);
            db[n].u[0] = (db[n].u[0] & 0x800fffff) | ((i - 3 + rnd() % 6) << 20);
            fa[n].u = (fa[n].u & 0x807fffff) | ((127 + rnd() % 34) << 23);
            fb[n].u = (fb[n].u & 0x807fffff) | ((127 + rnd() % 34) << 23);
        }
    }
}

static unsigned sum(unsigned char *p, int len)
{
    unsigned a = 1, b = 0;
    while (len-- > 0) { a = (a + *p++) % 65521; b = (b + a) % 65521; }
    return b << 16 | a;
}

int main(int argc, char **argv)
{
    static char *rm[] = {"nearest", "zero", "up", "down"};
    int o, m, r, i, size;
    unsigned char *p;
    unsigned s, t;

    if (argc > 1 && !(out = fopen(argv[1], "w"))) { perror(argv[1]); return 1; }
    operands();
    if (out) { fwrite(da, 8, n, out); fwrite(db, 8, n, out); fwrite(fa, 4, n, out); fwrite(fb, 4, n, out); }
    printf("fpe: %d pairs\n", n);
    for (o = 0; ops[o].name; o++)
        for (m = 0; m < 4; m++) {
            p = ops[o].res == 0 ? (unsigned char *)fc : ops[o].res == 1 ? (unsigned char *)dc : (unsigned char *)ic;
            size = ops[o].res == 1 ? 8 : 4;
            set_fpc_csr(m);
            for (r = 0; r < REPS; r++) ops[o].f(0, n);
            set_fpc_csr(0);
            s = sum(p, n * size);
            if (out) fwrite(p, size, n, out);
            for (i = 0; i < n; i++) {
                set_fpc_csr(m);
                ops[o].f(i, i + 1);
                fl[i] = get_fpc_csr() >> 2 & 0x1f;
            }
            set_fpc_csr(0);
            t = sum(p, n * size);
            if (out) fwrite(fl, 1, n, out);
            printf("%-12s %-8s %08x flags %08x%s\n", ops[o].name, rm[m], s, sum(fl, n), s == t ? "" : " ONE BY ONE IT DIFFERS");
        }
    if (out) fclose(out);
    printf("fpe: done\n");
    return 0;
}
