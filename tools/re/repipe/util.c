// util.c -- what repipe.exe and rerast.exe share: stopping on a state the model doesn't handle,
// and what a read returns.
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

// rdkind: what a read for the CP (0x4194 = 0xC, 0x4196 = 1) returns, by the read program's
// registers (gfx/raster.asm raster_read_kind has the evidence): 1 the depth (0x8040 bit 1 clear,
// IRIS GL's Z buffer; or 0x8005's word field, bits 17:12, its depth's first word, bits 5:0, with
// 0x8040 bit 0 set: OpenGL's), 2 the stencil (the same with bit 0 clear), 0 the colour, or a raw
// read (0x8005 bits 11:0 clear): references (cp.c rbentry)
int rdkind(uint32_t p8005, uint32_t p8040)
{
    if (!(p8040 & 2)) return 1;
    if (!(p8005 & 0xfff) || ((p8005 >> 12 ^ p8005) & 63)) return 0;
    return p8040 & 1 ? 1 : 2;
}
