// tex.glsl - shared by raster.comp and gl.frag: a decoded texture's filtering, read from the bins
// buffer's TEXR (bins.glsl; texdec.comp writes it, raster.asm tex_decode says where).  The includer
// declares the bins buffer as b[], includes bins.glsl first, and defines tab_word.

// Word j of a table the record keeps (a bicubic texture's, sharpen's and detail's, the lookup table's):
// raster.comp's reference records (DRAW_TEXF, DRAW_TLUT: word j at 1 + j % TAB_WORDS of its entry j /
// TAB_WORDS, the entry's first word its header), gl.frag's blocks (word j at j)
uint tab_word(uint tab, uint j);

// A texture's filtering, each function raster.c's of the name, so the two can be compared word for word.  dims is
// its size W x H, log2 W | log2 H << 4, and how its coordinates leave it: bit 9 set, s clamps to the edge, bit 10
// t (else each wraps); a 3D texture's log2 D in bits 15:12 and bit 11 r's clamp (tex_sample3); a Tri's [12] low
// half, a GL record's texture block [19].  At base (TEXR + the Tri's [15]):
// level L after level L - 1, w x h u32s, w = max(W >> L, 1), h = max(H >> L, 1), its first texel tex_lbase on.  u,
// v are 16.16 level-0 texels; f the Tri's [16] (gfx.inc).  Every index is wrapped or clamped to its level.
uint tex_abs(uint a) { return int(a) < 0 ? 0u - a : a; }
// Level L's first texel: the levels before it.  While both sides halve, each level is a quarter of the one before
// (W H - w h) 4 / 3; once the shorter side is 1, a half.  (L at most the longer side's log2.)
uint tex_lbase(uint dims, uint L)
{
    uint lw = dims & 15u, lh = (dims >> 4) & 15u, m = min(lw, lh), k = min(L, m), a = lw + lh;
    uint s = ((1u << a) - (1u << (a - 2u * k))) / 3u * 4u;
    if (L > m) {
        uint g = max(lw, lh) - m;
        s += 2u * ((1u << g) - (1u << (g - (L - m))));
    }
    return s;
}
uint tex_side(uint l, uint L) { return 1u << (l > L ? l - L : 0u); }    // a side's size at level L (its log2 l)
// A texel index c on a side of n: wrapped, or clamped to the edge (cl: the GEs leave a clamped axis's
// coordinates as they are, a wrapping one's moved by a whole number of periods, re-raster.md "Sampling")
uint tex_ix(int c, uint n, bool cl) { return cl ? uint(clamp(c, 0, int(n) - 1)) : uint(c) & (n - 1u); }
// A texel's components (R, G, B, A: the word's bytes from the lowest) in 12 bits, each byte x as x << 4 | x >> 4
// (raster.c tex_x12): the filter's and the environment's precision
uvec4 tex_x12(uint t)
{
    uvec4 x = uvec4(t & 0xffu, (t >> 8) & 0xffu, (t >> 16) & 0xffu, t >> 24);
    return (x << 4u) | (x >> 4u);
}
uvec4 tex_near(uint base, uint dims, uint L, uint u, uint v)
{
    uint w = tex_side(dims & 15u, L), h = tex_side((dims >> 4) & 15u, L);
    uint x = tex_ix(int(u) >> (16u + L), w, (dims & 0x200u) != 0u), y = tex_ix(int(v) >> (16u + L), h, (dims & 0x400u) != 0u);
    return tex_x12(b[base + tex_lbase(dims, L) + y * w + x]);
}
// Each 12-bit component (x (256 - f) + y f + 128) >> 8, rounded (raster.c tex_mix)
uvec4 tex_mix(uvec4 x, uvec4 y, uint f) { return (x * (256u - f) + y * f + 128u) >> 8u; }
// The bilinear kernel, every 2 x 2 filter's (raster.c's): t00 and t01, row y0's texels at x0 and x1, mixed
// by x's 8-bit fraction fx, t10 and t11 row y1's the same, then the two by y's fy
uvec4 tex_mix4(uvec4 t00, uvec4 t01, uvec4 t10, uvec4 t11, uint fx, uint fy)
{
    return tex_mix(tex_mix(t00, t01, fx), tex_mix(t10, t11, fx), fy);
}
// tex_mix4 of the texels at at + y + x: y0 and y1 two rows' first words from at, x0 and x1 two columns
uvec4 tex_quad(uint at, uint x0, uint x1, uint y0, uint y1, uint fx, uint fy)
{
    return tex_mix4(tex_x12(b[at + y0 + x0]), tex_x12(b[at + y0 + x1]),
                    tex_x12(b[at + y1 + x0]), tex_x12(b[at + y1 + x1]), fx, fy);
}
uvec4 tex_bilinear(uint base, uint dims, uint L, uint u, uint v)
{
    uint w = tex_side(dims & 15u, L), h = tex_side((dims >> 4) & 15u, L);
    bool cs = (dims & 0x200u) != 0u, ct = (dims & 0x400u) != 0u;
    uint at = base + tex_lbase(dims, L);
    int uu = (int(u) >> L) - 0x8000, vv = (int(v) >> L) - 0x8000, xi = uu >> 16, yi = vv >> 16;
    uint x0 = tex_ix(xi, w, cs), x1 = tex_ix(xi + 1, w, cs), y0 = tex_ix(yi, h, ct) * w, y1 = tex_ix(yi + 1, h, ct) * w;
    uint fx = uint(uu >> 8) & 0xffu, fy = uint(vv >> 8) & 0xffu;
    return tex_quad(at, x0, x1, y0, y1, fx, fy);
}
// rho: the worst of the four steps, 16.16 level-0 texels a pixel.  lambda 8.8: log2 rho, linear between powers
// of 2 (GUESS); 0 for magnification (tex_sample, tex_sample3).
uint tex_lambda(uint rho)
{
    uint lam = 0u;
    if (rho > 0x10000u) {
        int m = findMSB(rho);
        lam = (uint(m - 16) << 8) | ((rho >> uint(m - 8)) & 0xffu);
    }
    return lam;
}
// The last level the filter word f reaches: its bits 11:8, never past 1 x 1 (tex_sample, tex_xmag)
uint tex_last(uint dims, uint f) { return min((f >> 8) & 15u, max(dims & 15u, (dims >> 4) & 15u)); }
uvec4 tex_sample(uint base, uint dims, uint f, uint u, uint v, uint rho)
{
    uint mn = f & 3u, last = tex_last(dims, f), lam = tex_lambda(rho), L = 0u, fr = 0u;
    bool lin = (f & 4u) != 0u;
    if (lam != 0u) {
        lin = mn != 0u;
        if (mn >= 2u && last != 0u) {                   // trilinear: fr of the way to the next level
            L = min(lam >> 8, last);
            fr = L < last ? lam & 0xffu : 0u;
        } else L = min((lam + 128u) >> 8, last);
    }
    if (!lin) return tex_near(base, dims, L, u, v);
    uvec4 t = tex_bilinear(base, dims, L, u, v);
    if (fr != 0u) t = tex_mix(t, tex_bilinear(base, dims, L + 1u, u, v), fr);
    return t;
}

// Sharpen and detail (raster.c tex_xmag; docs/re-raster.md "Sharpen and detail"): t, tex_sample's texel where
// rho is under 1 (level 0's bilinear texel: f's bit 2 is set with either), moved by k times a difference d per
// component, k = m 2^(e - 9) from the 12-bit table entry ent for rho (xmag_index: the caller reads it from the
// table, sharpen's or detail's: f's bits 4:3, 1 or 2), m its bits 11:2 (signed) and e its bits 1:0.  Sharpen: d
// = level 1's bilinear texel - t (the last level's when there's no level 1).  Detail: o the bilinear texel of
// the 256 x 256 detail texture at dbase (TEXR's, wrapping) at u, v << 4 - level (f's bits 14:12, the level +
// 4), d = o - 2048 (ADD, f's bit 7) or t (o - 2048) >> 12 (MODULATE).  T = t + ((m d + 2^(s - 1)) >> s), s = 9
// - e, clamped to 0..4095, but the colour where f's bit 6 is set and the alpha where bit 5 is.
int xmag_index(uint rho)                                // the table's entry, or -1 (rho >= 1: none)
{
    if (rho >= 0x10000u) return -1;
    int c = rho != 0u ? min(15 - findMSB(rho), 3) : 3;
    return (int(rho >> uint(12 - c)) << 2) | c;
}
uvec4 tex_xmag(uvec4 t, uint base, uint dims, uint f, uint u, uint v, uint ent, uint dbase)
{
    int m = int(ent << 20) >> 22, s = 9 - int(ent & 3u), sh = 4 - int((f >> 12) & 7u);
    bool sharpen = ((f >> 3) & 3u) == 1u;
    uint L = min(1u, tex_last(dims, f));
    if (!sharpen) {                                     // (the detail texture: 256 x 256, one level)
        base = dbase; dims = 0x88u; L = 0u;
        u = sh >= 0 ? u << uint(sh) : uint(int(u) >> uint(-sh));
        v = sh >= 0 ? v << uint(sh) : uint(int(v) >> uint(-sh));
    }
    ivec4 B = ivec4(t), O = ivec4(tex_bilinear(base, dims, L, u, v));
    ivec4 dd = sharpen ? O - B : (f & 128u) != 0u ? O - 2048 : (B * (O - 2048)) >> 12;
    uvec4 r = uvec4(clamp(B + ((m * dd + (1 << (s - 1))) >> s), 0, 4095));
    if ((f & 64u) != 0u) r.rgb = t.rgb;
    if ((f & 32u) != 0u) r.a = t.a;
    return r;
}

// A bicubic texture (raster.c tex_bicubic; docs/re-raster.md "Bicubic textures"; f's bits 4:3 = 3): level 0
// alone, W x H at base, decoded from its two halves (texdec.comp), filtered from the 4 x 4 texels around
// (u, v) - half a texel (wrapping or clamped as bilinear's) with the table 0x2080-0x20BF: word j (0-63) of
// it is tab_word(tab, j) (raster.comp: the Tri's DRAW_TEXF record; gl.frag: the record's sharpen and detail
// block).  The fraction's top 6 bits are a phase p, its four weights group p's
// (words 2 p, 2 p + 1: taps -1, 0 / +1, +2 in bits 11:0 / 23:12, signed, 2048 = 1) for p < 32 and group 63
// - p's reversed for p >= 32; each row's four texels summed with the x weights and rounded to 12 bits, (s
// + 1024) >> 11, the four rows with the y weights the same way, clamped to 0..4095 (GUESS beyond the table).
ivec4 bc_weights(uint tab, uint c)                      // c: 16.16, half a texel back
{
    uint p = (c >> 10) & 63u, k = p < 32u ? p : 63u - p;
    uint a = tab_word(tab, 2u * k), bw = tab_word(tab, 2u * k + 1u);
    ivec4 g = ivec4(int(a << 20) >> 20, int(a << 8) >> 20, int(bw << 20) >> 20, int(bw << 8) >> 20);
    return p < 32u ? g : g.wzyx;
}
// A shadow texture's texel t passes or not (tex_shadow, below: the rule)
bool shadow_pass(uint t, int r, bool le)
{
    int a = int((t & 0xffffu) << 8), c = r & ~0xff;
    return le ? a <= c : a >= c;
}
// The 4 x 4 sum, its texels a colour texture's 12-bit components, or (sh) a shadow texture's passes, 4095
// or 0 each (r, le: tex_shadow), its sides then clamped to the edge
ivec4 bc_tex(uint t, bool sh, int r, bool le)
{
    return sh ? ivec4(shadow_pass(t, r, le) ? 4095 : 0) : ivec4(tex_x12(t));
}
ivec4 bc_sum(uint base, uint dims, uint tab, uint u, uint v, bool sh, int r, bool le)
{
    uint w = 1u << (dims & 15u), h = 1u << ((dims >> 4) & 15u);
    bool cs = sh || (dims & 0x200u) != 0u, ct = sh || (dims & 0x400u) != 0u;
    int uu = int(u) - 0x8000, vv = int(v) - 0x8000, xi = uu >> 16, yi = vv >> 16;
    ivec4 wx = bc_weights(tab, uint(uu)), wy = bc_weights(tab, uint(vv));
    uvec4 xs = uvec4(tex_ix(xi - 1, w, cs), tex_ix(xi, w, cs), tex_ix(xi + 1, w, cs), tex_ix(xi + 2, w, cs));
    ivec4 s = ivec4(0);
    for (int j = 0; j < 4; j++) {
        uint at = base + tex_ix(yi - 1 + j, h, ct) * w;
        ivec4 rs = wx.x * bc_tex(b[at + xs.x], sh, r, le) + wx.y * bc_tex(b[at + xs.y], sh, r, le)
                 + wx.z * bc_tex(b[at + xs.z], sh, r, le) + wx.w * bc_tex(b[at + xs.w], sh, r, le);
        s += wy[j] * ((rs + 1024) >> 11);
    }
    return clamp((s + 1024) >> 11, 0, 4095);
}
uvec4 tex_bicubic(uint base, uint dims, uint tab, uint u, uint v)
{
    return uvec4(bc_sum(base, dims, tab, u, v, false, 0, false));
}

// IRIS GL's TV_COMPONENT_SELECT (raster.c tex_sel, word for word; docs/re-raster.md "Component select"),
// after the filter and before the lookup table: sc = 8 | IA << 2 | c, I from channel c into R, G and B,
// A from channel c + 1 (IA) or I (GUESS)
uvec4 tex_sel(uvec4 t, uint sc)
{
    uint c = sc & 3u, i = t[c];
    return uvec4(i, i, i, (sc & 4u) != 0u ? t[min(c + 1u, 3u)] : i);
}

// The texture lookup table (raster.c tex_tlut, word for word; docs/re-raster.md "Texture lookup tables"),
// after the filter: tl bits 1:0 the mode (1 intensity, 2 RGB, 3 RGBA; 0x7200 bits 5:4), bits 3:2 the
// format's kind (0 intensity, 1 RGB_5 or RGB_12, 2 any other), bit 4 0x418F = 1; tab_word(tab, j) the
// raster's 0x2100 + j (raster.comp: the Tri's DRAW_TLUT record; gl.frag: the record's lookup table block).  Entry e in half e & 1 of word e >> 1 (A << 8 | R) and of word 128 + (e
// >> 1) (B << 8 | G); a component's top 8 bits look up, the byte widened as x << 4 | x >> 4.
uint tl_byte(uint tab, uint c, uint hi, uint sh)
{
    uint e = c >> 4u, x = (tab_word(tab, hi * 128u + (e >> 1u)) >> ((e & 1u) * 16u + sh)) & 0xffu;
    return x << 4u | x >> 4u;
}
uvec4 tex_tlut(uvec4 t, uint tl, uint tab)
{
    uint m = tl & 3u, k = (tl >> 2u) & 3u;
    if (m == 1u) {                                      // intensity: I looks up R, A looks up A
        if (k != 0u) return t;
        uint i = tl_byte(tab, t.r, 0u, 0u);
        return uvec4(i, i, i, tl_byte(tab, t.a, 0u, 8u));
    }
    if (m == 2u && (tl & 16u) == 0u) return t;         // RGB: under 0x418F = 1 alone
    uvec4 o = uvec4(tl_byte(tab, t.r, 0u, 0u), tl_byte(tab, t.g, 1u, 0u), tl_byte(tab, t.b, 1u, 8u), t.a);
    if (m == 3u) o.a = tl_byte(tab, k == 1u ? t.b : t.a, 0u, 8u);  // RGBA (no alpha: by B)
    return o;
}

// A 3D texture (raster.c tex3_near, tex3_linear; dims bits 15:12 log2 D, bit 11 r clamps): level 0 alone, w x h
// x d u32s at base, slice after slice (texdec.comp tex3); u, v, r 16.16 level-0 texels.  Linear filtering: the
// bilinear texels of the two slices around r - 1/2, mixed by its 8-bit fraction (GUESS: GL's rule, in the 2D
// filter's arithmetic).  The filter is chosen by lambda as tex_sample's, with no levels below 0.
uvec4 tex_near3(uint base, uint dims, uint u, uint v, uint r)
{
    uint w = 1u << (dims & 15u), h = 1u << ((dims >> 4) & 15u), dd = 1u << ((dims >> 12) & 15u);
    uint x = tex_ix(int(u) >> 16, w, (dims & 0x200u) != 0u), y = tex_ix(int(v) >> 16, h, (dims & 0x400u) != 0u);
    uint z = tex_ix(int(r) >> 16, dd, (dims & 0x800u) != 0u);
    return tex_x12(b[base + (z * h + y) * w + x]);
}
uvec4 tex_linear3(uint base, uint dims, uint u, uint v, uint r)
{
    uint w = 1u << (dims & 15u), h = 1u << ((dims >> 4) & 15u), dd = 1u << ((dims >> 12) & 15u);
    bool cs = (dims & 0x200u) != 0u, ct = (dims & 0x400u) != 0u, cr = (dims & 0x800u) != 0u;
    int uu = int(u) - 0x8000, vv = int(v) - 0x8000, rr = int(r) - 0x8000, xi = uu >> 16, yi = vv >> 16, zi = rr >> 16;
    uint x0 = tex_ix(xi, w, cs), x1 = tex_ix(xi + 1, w, cs), y0 = tex_ix(yi, h, ct) * w, y1 = tex_ix(yi + 1, h, ct) * w;
    uint z0 = base + tex_ix(zi, dd, cr) * w * h, z1 = base + tex_ix(zi + 1, dd, cr) * w * h;
    uint fx = uint(uu >> 8) & 0xffu, fy = uint(vv >> 8) & 0xffu, fz = uint(rr >> 8) & 0xffu;
    uvec4 p = tex_quad(z0, x0, x1, y0, y1, fx, fy);
    uvec4 q = tex_quad(z1, x0, x1, y0, y1, fx, fy);
    return tex_mix(p, q, fz);
}
uvec4 tex_sample3(uint base, uint dims, uint f, uint u, uint v, uint r, uint rho)
{
    uint lam = tex_lambda(rho);
    bool lin = lam == 0u ? (f & 4u) != 0u : (f & 3u) != 0u;
    return lin ? tex_linear3(base, dims, u, v, r) : tex_near3(base, dims, u, v, r);
}

// A shadow texture (raster.c tex_shadow, word for word; the Tri's flag 128): level 0's texels are depths, 16 bits
// each, and the texel the pixel gets is how much of the texture there passes texel >= floor(r), r the R plane (2 R
// / W, 24.8 depth units: shad's TX_BILINEAR_GEQUAL; compared in whole units, as SGI's gold frame of shad shows), or
// texel <= floor(r) under LEQUAL (f's bit 15: 0x2001 bit 0, raster.asm tex_find; GUESS: GEQUAL's rule turned
// round).  f, the filter word (a Tri's [16]): bits 2:0 != 0, the 4 texels around (u, v) - 16.16, half a texel back
// - each 4095 when it passes, 0 when not, mixed in 12 bits by the 8-bit fractions as a colour texture's texels are
// (tex_mix), 0 the nearest texel alone; bits 4:3 = 3, a bicubic shadow texture (0x7200 = 0x500): the 4 x 4 texels
// around it, 4095 or 0 each, filtered as tex_bicubic filters a colour texture's (its table tab_word(tab, j); GUESS).
// Texels outside are clamped to the edge (shad asks TX_CLAMP).  The result is an intensity, alpha 4095.
uvec4 shadow_tex(uint t, int r, bool le)
{
    return shadow_pass(t, r, le) ? uvec4(4095u) : uvec4(0u, 0u, 0u, 4095u);
}
uvec4 tex_shadow(uint base, uint dims, uint f, uint tab, uint u, uint v, int r)
{
    uint W = 1u << (dims & 15u);
    int n1 = int(W) - 1, m1 = int(1u << ((dims >> 4) & 15u)) - 1;
    bool le = (f & 0x8000u) != 0u;
    if (((f >> 3) & 3u) == 3u)                          // bicubic: tex_bicubic's sum of the passes
        return uvec4(uvec3(uint(bc_sum(base, dims, tab, u, v, true, r, le).x)), 4095u);
    if ((f & 7u) == 0u) {
        uint x = uint(clamp(int(u) >> 16, 0, n1)), y = uint(clamp(int(v) >> 16, 0, m1));
        return shadow_tex(b[base + y * W + x], r, le);
    }
    int uu = int(u) - 0x8000, vv = int(v) - 0x8000, xi = uu >> 16, yi = vv >> 16;
    uint fx = uint(uu >> 8) & 0xffu, fy = uint(vv >> 8) & 0xffu;
    uint x0 = uint(clamp(xi, 0, n1)), x1 = uint(clamp(xi + 1, 0, n1));
    uint y0 = uint(clamp(yi, 0, m1)) * W, y1 = uint(clamp(yi + 1, 0, m1)) * W;
    return tex_mix4(shadow_tex(b[base + y0 + x0], r, le), shadow_tex(b[base + y0 + x1], r, le),
                    shadow_tex(b[base + y1 + x0], r, le), shadow_tex(b[base + y1 + x1], r, le), fx, fy);
}
