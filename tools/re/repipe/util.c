// util.c -- what repipe.exe and rerast.exe share: stopping on a state the model doesn't handle,
// a pixel layout's samples, and what a read returns.
#include "repipe.h"
#include <stdio.h>
#include <stdarg.h>
#include <stdlib.h>

_Noreturn void halt(const char *fmt, ...)
{
    va_list ap; va_start(ap, fmt);
    fprintf(stderr, "repipe: halt: "); vfprintf(stderr, fmt, ap); fprintf(stderr, "\n");
    va_end(ap); exit(2);
}

// ms_samples: the samples of a pixel in the layout that the passthroughs pt hold, 0 in one without,
// and in *c8 whether their colours are RGB 8/8/8 (raster.c ms_layout has the evidence)
int ms_samples(const uint32_t *pt, int *c8)
{
    uint32_t w5 = pt[0x8005], k = (pt[0x8000] >> 16) & 3;
    int n = k ? 2 << k : 0, sw = (int)(w5 & 63) - (int)((w5 >> 6) & 63);
    *c8 = n && 2 * sw == 3 * n;
    return sw == 3 * n || *c8 ? n : 0;
}
// rd_prog: the first word of the program a read goes by: 0x8040, or 0x807C in a multisample layout,
// where 0x8040 is the draws' (CONFIRMED 2027-01-01 by injection, IRIX 5.3, 6.2 and 6.5.22)
uint32_t rd_prog(const uint32_t *pt) { int c8; return pt[ms_samples(pt, &c8) ? 0x807c : 0x8040]; }
// rdkind: what a read for the CP (0x4194 = 0xC, 0x4196 = 1) returns, by its program and 0x8005
// (gfx/raster.asm raster_read_kind has the evidence): 1 the depth, when the program's bank (raster.c
// rd_place) begins at the depth's first word, 0x8005's bits 5:0; 2 the stencil, when the word that
// banks are counted from, bits 17:12, is that one and the bank is 1; 0 the colour, or a raw read
// (0x8005 bits 11:0 clear): references (cp.c rbentry)
int rdkind(const uint32_t *pt)
{
    uint32_t w5 = pt[0x8005], bank = ~rd_prog(pt) & 3, z = (w5 & 63) - (w5 >> 12 & 63);
    if (!(w5 & 0xfff)) return 0;
    return z == 3 * bank ? 1 : z ? 0 : 2;
}
