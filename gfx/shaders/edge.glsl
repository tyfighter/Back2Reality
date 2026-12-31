// edge.glsl - shared by edgerun.comp, bin.comp and raster.comp, which enable 64-bit integers and the
// control-flow attributes: the draw list's 64-bit words, an Edge entry's (gfx.inc DRAW_EDGE) band
// edges by row, and the edges of a Tri (DRAW_TRI) or an Edge over the screen.  The includer declares
// the draw list as d[] and includes bins.glsl first.

// a 64-bit word of the draw list (low word first)
int64_t i64(uint w) { return int64_t(uint64_t(d[w]) | (uint64_t(d[w + 1u]) << 32)); }

// Edge i (0-3, band i >> 1) of the Edge entry whose second record is e1, on row dy of its scan:
// its value at dx = 0, E + DY dy, and its step a dx, DX (raster.c span's a and b; edgerun.comp
// edge_row)
int64_t edge_a(uint e1, uint i, int64_t dy)
{
    return i64(e1 + EDGE1_E + 2u * i) + int64_t(int(d[e1 + EDGE1_DY + i])) * dy;
}
int64_t edge_b(uint e1, uint i) { return int64_t(int(d[e1 + EDGE1_DX + i])); }

// Word k of an array of uvec4s, and the 64-bit word there (k constant, or an unrolled loop's: the array
// then stays in registers)
#define WORD(a, k) a[(k) >> 2][(k) & 3u]
#define WORD64(a, k) packInt2x32(ivec2(WORD(a, k), WORD(a, (k) + 1u)))

// A Tri's or an Edge's edges: edge k's value at the pixel (dx, dy) from the record's start pixel is
// e[k] + x[k] dx + y[k] dy.  They come from the record's entry 1, its first EDGEV uvec4s, v.
struct edges_t { int64_t e[4]; ivec4 x, y, t; };
const uint EDGEV = 5u;

// A Tri's (raster.c tri_span).  In the scan's steps nx = c (x - x0), ny = sg (y - y0), edge k is
// t (V + b ny + a nx), t = sg for E1 and -sg for E2 / E3, and the pixel is inside when all three are
// > 0, or = 0 on an edge that takes its ties (t[k] 1): its gradient on the screen, (c t a, sg t b),
// points to -x, or straight down when level (the top-left rule).  tri_span's floor-division bounds are
// exactly these inequalities over a row, so this is the same pixel set.
edges_t tri_edges(uvec4 v[EDGEV])
{
    edges_t q;
    int sg = int(WORD(v, TRI1_SG)), c = int(WORD(v, TRI1_C));
    q.e[3] = 0; q.x.w = 0; q.y.w = 0; q.t.w = 0;
    [[unroll]] for (uint k = 0u; k < 3u; k++) {
        int t = k == 0u ? sg : -sg;
        q.e[k] = int64_t(t) * WORD64(v, TRI1_E + 2u * k);
        q.x[k] = c * t * int(WORD(v, TRI1_EA + k));
        q.y[k] = sg * t * int(WORD(v, TRI1_EB + k));
        q.t[k] = int(q.x[k] < 0) | (int(q.x[k] == 0) & int(q.y[k] < 0));
    }
    return q;
}

// An Edge's, its scan's steps fx and fy, as raster.c span bounds a row's dx: the pixel is inside a
// band when exactly one of its two edges holds, the first where its value is >= 0, the second where
// >= 0, or with t[k] 1 where <= 0.  (span's ceil / floor bounds are these sign tests exactly: dx >=
// ceil(-a / b) is dx >= -a / b, that is a + b dx >= 0 for b > 0 and <= 0 for b < 0; dx <= floor(-a /
// b) the reverse; and a band's [min, max) or (min, max] of its two bounds is the pixels where exactly
// one of the two holds.  A band with an edge that doesn't step in x has its rows whole or not at all.)
edges_t edge_edges(uvec4 v[EDGEV], int fx, int fy)
{
    edges_t q;
    [[unroll]] for (uint k = 0u; k < 4u; k += 2u) {
        int b0 = int(WORD(v, EDGE1_DX + k)), b1 = int(WORD(v, EDGE1_DX + k + 1u));
        int slant = int(b0 != 0) & int(b1 != 0);
        q.x[k] = slant * fx * b0;
        q.x[k + 1u] = slant * fx * b1;
        q.t[k] = 0;
        q.t[k + 1u] = slant & (int(b0 > 0) ^ int(b1 > 0));
        [[unroll]] for (uint i = k; i < k + 2u; i++) {
            q.e[i] = WORD64(v, EDGE1_E + 2u * i);
            q.y[i] = fy * int(WORD(v, EDGE1_DY + i));
        }
    }
    return q;
}
