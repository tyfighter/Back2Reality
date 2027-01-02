// bins.glsl - shared by edgerun.comp, bin.comp, raster.comp, texdec.comp, tcopy.comp, resolve.comp and
// gl.frag: the layouts the assembly and the shaders share (layout.glsl, which gfx/layout.py's table
// writes: the frame buffer image's bands, the bins buffer, the draw list's types and words; gfx.inc
// says what each record word means), the screen's names, and the readings of the draw list's words and
// of texture memory that more than one shader makes.
#include "layout.glsl"
const int W = FB_W, H = FB_H;                       // the frame buffer image's size (a band's)

// An Image record's rows ([IMG_ROWS], gfx.inc: the vertical zoom; 0 = 1), clamped to +-H
// (bin.comp's and raster.comp's boxes)
int rowsof(int r) { return r == 0 ? 1 : clamp(r, -H, H); }

// A record's blend constant ([DR_BKRG], [DR_BKBA], gfx.inc: R | G << 16, B | A << 16; raster.comp's
// records, gl.frag's)
ivec4 blend_k(uint rg, uint ba) { return ivec4(rg & 0xfffu, rg >> 16, ba & 0xfffu, ba >> 16); }

// A record's colour buffers ([DR_BUF], gfx.inc; 3, none, looked for before): whether it writes 0,
// and 1, and whether its operations, blending and the logic op, take 1's stored pixel (one for
// both)
bool buf0(uint eb) { return (eb & 3u) != 1u; }
bool buf1(uint eb) { return (eb & 3u) != 0u; }
bool op_buf1(uint eb) { return ((eb ^ (eb >> 2)) & 1u) != 0u; }

// Texture memory's order (raster.asm tc_shape; texdec.comp reads it, tcopy.comp writes it): a column
// pair's two texels in n words a row (n = 1: both 16-bit texels; 2 or 4: a word a slice, each texel's 16
// bits of it), in strips of cols columns (tm_cols: 64 when n = 1, else 32, halved for a bicubic
// texture's halves, bc; never wider than the stored width sw), each strip all its row pairs (sh rows
// stored, at least 2), a column pair's 2 n words in a row pair slice 0's two rows first, then slice
// 1's.  Word w is column pair (x, x + 1)'s, row y's, slice z's: the even column in the high half.
uint tm_cols(uint n, uint bc, uint sw) { return min((n == 1u ? 64u : 32u) >> bc, sw); }
uvec3 tm_place(uint w, uint cols, uint n, uint sh)
{
    uint chunk = n * cols, per = chunk * (sh / 2u), c = w % per, cw = c % chunk;
    return uvec3(cols * (w / per) + 2u * (cw / (2u * n)), 2u * (c / chunk) + (cw & 1u), (cw >> 1) % n);
}
