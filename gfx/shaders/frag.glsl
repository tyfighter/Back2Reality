// frag.glsl - the fragment stage's rules, shared by raster.comp (venice JIT: the draw list's Tri, Edge
// and Image records) and gl.frag (venice HLE: its GL records), each written once as a function of
// values; raster.c's names for them: frag_stest and frag_ztest (cmp, sopv, zs_test), frag_atest, bfac,
// blend_px, lopf, put, plane_put, ms_px, texel, tex_env.  Each includer reads and writes its own storage
// (raster.comp its pixel, held in registers through a batch; gl.frag the images, inside the fragment
// interlock) and passes venice HLE's own rules where they differ from the JIT's: blending's rounding
// (blend's rnd), the 8-bit alpha test (alpha_test's b8), a colour index's alpha planes written 0 where
// gl.frag doesn't read the pixel back (put_px's o), and the samples' depths (zs_test's z, which each
// includer computes).  The includer declares the draw list as d[], includes bins.glsl and tex.glsl
// first, and defines tex.glsl's tab_word.  The samples' colours and their average are ms.glsl's,
// resolve.comp's too.

// GL's compares (the depth test's, the stencil's func, the alpha test's): 0 never, 1 <, 2 ==, 3 <=,
// 4 >, 5 !=, 6 >=, 7 always: a bit each for <, == and >
bool cmp(uint f, int a, int b) { return ((f >> (a < b ? 0u : a == b ? 1u : 2u)) & 1u) != 0u; }

// A stencil op (raster.c stencil_apply) on the stencil v: 0 keep, 1 zero, 2 replace (ref), 3 incr, 4 decr
// (clamped), 5 invert, through the write mask wm: the new value
uint sopv(uint v, uint op, uint ref, uint wm)
{
    uint n = op == 1u ? 0u : op == 2u ? ref : op == 3u ? min(v + 1u, 255u)
           : op == 4u ? (v > 0u ? v - 1u : 0u) : op == 5u ? (~v & 0xffu) : v;
    return op != 0u ? (v & ~wm) | (n & wm) : v;
}

// The tests (raster.c frag_stest, frag_ztest) on the stored stencil st and depth zd: sm's stencil
// test when its bit 5 is set (bits 10:8 the func, 13:11 the fail op, 16:14 zfail, 19:17 zpass, 27:20
// the write mask; refw bits 23:16 the ref, 31:24 the mask: (ref & mask) func (stencil & mask)), then
// zm's depth test when its bit 0 is (bits 3:1 the compare, bit 4 write), z the fragment's depth.  A
// Tri's mode word ([11]) is both sm and zm, an Image's ([11]) its stencil test's alone; a GL record's
// are its fragment block's [0] and its [16].  True when the fragment is drawn; st takes the outcome's
// stencil op, zd z where the fragment is drawn and bit 4 says so.  With the depth test off nothing is
// stored (raster.asm shade_setup leaves bits 4:0 clear then, whatever the write bit in 0x8004).
bool zs_test(uint sm, uint zm, uint refw, int z, inout uint st, inout int zd)
{
    bool son = (sm & 32u) != 0u;
    uint ref = (refw >> 16) & 0xffu, wm = (sm >> 20) & 0xffu;
    if (son) {
        uint msk = refw >> 24;
        if (!cmp((sm >> 8) & 7u, int(ref & msk), int(st & msk))) {
            st = sopv(st, (sm >> 11) & 7u, ref, wm);
            return false;
        }
    }
    if ((zm & 1u) == 0u) {
        if (son) st = sopv(st, (sm >> 17) & 7u, ref, wm);
        return true;
    }
    bool pass = cmp((zm >> 1) & 7u, z, zd);
    if (pass && (zm & 16u) != 0u) zd = z;
    if (son) st = sopv(st, pass ? (sm >> 17) & 7u : (sm >> 14) & 7u, ref, wm);
    return pass;
}

// The alpha test's compare (raster.c frag_atest): the fragment's alpha a (12 bits) f ref, before the
// stencil and the depth; venice HLE's (b8) at 8 bits, rounded, against an 8-bit ref (gl.frag's [16]
// bits 19:12)
bool alpha_test(uint f, int a, int ref, bool b8) { return cmp(f, b8 ? (a * 255 + 2047) / 4095 : a, ref); }

// A blending factor (raster.c bfac: BF_* in f) for lane ch (0-2 R, G, B; 3 A) of the source s and the
// destination dc, R, G, B, A each: the destination alpha is the pixel's own (the alpha planes,
// 2026-12-06), saturate's A lane 1 (GL's (f, f, f, 1): raster.c blend_state)
int bfac(uint f, int ch, ivec4 s, ivec4 dc, ivec4 k)
{
    switch (f) {
    case 0u: return 0;          case 1u: return 4095;
    case 2u: return s[ch];      case 3u: return 4095 - s[ch];
    case 4u: return s.a;        case 5u: return 4095 - s.a;
    case 6u: return dc.a;       case 7u: return 4095 - dc.a;
    case 8u: return dc[ch];     case 9u: return 4095 - dc[ch];
    case 10u: return ch == 3 ? 4095 : min(s.a, 4095 - dc.a);
    case 11u: return k[ch];     case 12u: return 4095 - k[ch];
    case 13u: return k.a;       default: return 4095 - k.a;
    }
}

// A blended pixel (raster.c blend_px): m the record's [22] (sfactor 3:0, dfactor 7:4, the equation
// 10:8), k the constant (bins.glsl blend_k); per lane, A's too, (s fs + d fd + rnd) / 4095 (or the
// difference, a negative one 0 before dividing), clamped to 0..4095, or min, max.  rnd 0 truncates
// (venice JIT, raster.c blend_px); venice HLE's 2047 rounds (2026-12-02: SGI's images of newtoy's two
// blended tests, round_pnts 64.2 -> 65.6% and tex_loop_blnd_2 76.4 -> 77.7% of their drawing areas
// equal; truncated, they leaned a step dark).
uvec4 blend(uint m, ivec4 s, ivec4 dc, ivec4 k, int rnd)
{
    ivec4 o;
    uint eq = (m >> 8) & 7u;
    for (int ch = 0; ch < 4; ch++) {
        int x = s[ch] * bfac(m & 15u, ch, s, dc, k), y = dc[ch] * bfac((m >> 4) & 15u, ch, s, dc, k);
        int v = eq == 0u ? (x + y + rnd) / 4095 : eq == 1u ? (max(x - y, 0) + rnd) / 4095
              : eq == 2u ? (max(y - x, 0) + rnd) / 4095 : eq == 3u ? min(s[ch], dc[ch]) : max(s[ch], dc[ch]);
        o[ch] = clamp(v, 0, 4095);
    }
    return uvec4(o);
}
// a stored pixel o as blend's destination: R, G, B and its alpha (A's bits 15:4)
ivec4 dst4(uvec4 o) { return ivec4(ivec3(o.rgb), int(o.a >> 4)); }

// The logic op (raster.c lopf; the record's [18], ew: bit 11 on, GL's 4-bit code in bits 15:12):
// bit 3 - (2 s + d) of the code is the result for the source bit s and the stored bit d (of o), on
// each 12-bit channel.  It replaces blending, as ge.u's program does (docs/re-raster.md "Logic
// ops"). lopped: the pixel c, in a stored one's form (RGB with its alpha in A's bits 15:4, or A bit
// 0 set and an index in R), through it, where it is on, over the stored o: RGB and the alpha, or
// the index alone.
uvec3 lop(uint ew, uvec3 s, uvec3 o)
{
    uint op = (ew >> 12) & 15u;
    uvec3 r = uvec3(0u);
    if ((op & 8u) != 0u) r |= ~s & ~o;
    if ((op & 4u) != 0u) r |= ~s & o;
    if ((op & 2u) != 0u) r |= s & ~o;
    if ((op & 1u) != 0u) r |= s & o;
    return r & 0xfffu;
}
uvec4 lopped(uint ew, uvec4 c, uvec4 o)
{
    if ((ew & 0x800u) == 0u) return c;
    uvec3 r = lop(ew, c.rgb, o.rgb);
    if ((c.a & 1u) != 0u) return uvec4(r.r, c.gba);
    return uvec4(r, lop(ew, uvec3(c.a >> 4), uvec3(o.a >> 4)).r << 4);
}

// A colour mask's lanes (raster.c put; gfx.inc Tri [25..26], a GL record's fragment block [2..3]): R
// in w0's bits 11:0, G 27:16, B in w1's 11:0, the alpha planes' 27:16; w0's bit 31 turns it on
uvec4 cm_lanes(uint w0, uint w1) { return uvec4(w0 & 0xfffu, (w0 >> 16) & 0xfffu, w1 & 0xfffu, (w1 >> 16) & 0xfffu); }

// The pixel c (lopped's form; blended and logic-opped already, over one buffer's pixel: bins.glsl
// op_buf1) as it is written into a buffer that has o there (raster.c put): under the colour mask
// (cmon: cm), RGB each lane, the alpha planes' too, an index R's alone, the stored alpha planes
// kept (gl.frag passes an o of 0 where it doesn't read the pixel back: nothing reads a colour-index
// window's alpha planes)
uvec4 put_px(uvec4 c, uvec4 o, bool cmon, uvec4 cm)
{
    if ((c.a & 1u) != 0u) return uvec4(cmon ? (o.r & ~cm.r) | (c.r & cm.r) : c.r, c.gb, 1u | (o.a & 0xfff0u));
    if (!cmon) return c;
    return uvec4((o.rgb & ~cm.rgb) | (c.rgb & cm.rgb), ((o.a >> 4 & ~cm.a) | (c.a >> 4 & cm.a)) << 4);
}

// The planes a plane draw's k names (raster.c plane_put; PUPDRAW, OVERDRAW, UNDERDRAW) in the plane
// words pw (the sixth band, gfx.inc: R word 3, G word 2, B word 0): 0 the popup planes (word 0's bits
// 15:14), 1 the overlay's bank 0 (word 3's 15:8), 2 its bank 1 (word 3's 7:0), 3 the underlay (word 2's
// 15:8).  plane_get: their value.  plane_write: the index v, after the logic op (ew) on their value,
// written into them under the mask m (8 bits; the popup planes' its low 2).  Word 0's bits 9:8 are
// never stored (raster.comp pwrite clears them; pword0 makes them from word 3 when it reads).
uint plane_get(uvec4 pw, uint k)
{
    return k == 0u ? pw.b >> 14 : k == 1u ? pw.r >> 8 : k == 2u ? pw.r & 0xffu : pw.g >> 8;
}
uvec4 plane_write(uvec4 pw, uint k, uint m, uint v, uint ew)
{
    if ((ew & 0x800u) != 0u) v = lop(ew, uvec3(v), uvec3(plane_get(pw, k))).r;
    if (k == 0u) pw.b = (pw.b & ~((m & 3u) << 14)) | ((v << 14) & ((m & 3u) << 14));
    else if (k == 1u) pw.r = (pw.r & ~(m << 8)) | ((v << 8) & (m << 8));
    else if (k == 2u) pw.r = (pw.r & ~m) | (v & m);
    else pw.g = (pw.g & ~(m << 8)) | ((v << 8) & (m << 8));
    return pw;
}

// Multisampling (raster.c ms_px; docs/re-raster.md "Multisampling").  Sample s's place: (i, j) eighths
// of a pixel from the pixel's middle in x and y, -4 to 3 (raster.c ms_pos), from the MaskSel words at
// pw (a DRAW_MSST's [2..5], a multisample block's [1..4]): word s >> 2, bits 6 (s & 3) + 5 to 6 (s &
// 3), i signed in bits 2:0 and j in 5:3
ivec2 ms_pos(uint pw, uint s)
{
    uint v = (d[pw + (s >> 2)] >> (6u * (s & 3u))) & 63u;
    return ivec2(int((v & 7u) ^ 4u), int(((v >> 3) & 7u) ^ 4u)) - 4;
}
// The samples the masks keep (the state's bit 10) for a fragment of alpha a at pixel p: the
// alpha-to-mask table's entry for a >> 8 (eight words of two from aw) and the sample mask for (y & 1)
// << 1 | (x & 1) (two words of two from sw)
uint ms_amask(uint aw, uint sw, int a, ivec2 p)
{
    uint ai = uint(a) >> 8, mi = (uint(p.y) & 1u) << 1 | (uint(p.x) & 1u);
    return (d[aw + (ai >> 1)] >> (16u * (ai & 1u))) & (d[sw + (mi >> 1)] >> (16u * (mi & 1u))) & 0xffffu;
}
#include "ms.glsl"

// The texel (raster.c texel; raster.comp tri_texel, gl.frag) at (u, v), 16.16 level-0 texels, rho the
// largest of their derivatives a pixel, r a shadow texture's depth (24.8) or a 3D texture's third
// coordinate (16.16): a shadow texture's (sh: tex.glsl tex_shadow), a 3D texture's (dims bits 15:12),
// a bicubic one's (the filter word tf's bits 4:3 = 3), else the filter's (tf 0: level 0's nearest
// texel) sharpened or detailed where magnified (tex_xmag: the table's entry for rho).  xt the table
// (tab_word: a bicubic texture's 64 words, or sharpen's 0-31 and detail's 32-63, the detail texture's
// place at word xd), there when xon is.  Then, but for a shadow texture, IRIS GL's component select
// (sc, 0 none: tex_sel) and the lookup table (tlon: its mode tl, its table tlt: tex_tlut).
uvec4 tex_fetch(uint base, uint dims, uint tf, uint u, uint v, int r, uint rho, bool sh, bool xon, uint xt,
                uint xd, uint sc, bool tlon, uint tl, uint tlt)
{
    if (sh) return tex_shadow(base, dims, tf & 0xffffu, xt, u, v, r);
    uvec4 t;
    if ((dims & 0xf000u) != 0u) t = tex_sample3(base, dims, tf, u, v, uint(r), rho);
    else if (((tf >> 3) & 3u) == 3u && xon) t = tex_bicubic(base, dims, xt, u, v);
    else {
        t = tex_sample(base, dims, tf, u, v, rho);
        int xi = xmag_index(rho);
        if ((tf & 0x18u) != 0u && xi >= 0 && xon) {
            uint w = tab_word(xt, (((tf >> 3) & 3u) == 2u ? TEXF_DETAIL : TEXF_SHARP) + (uint(xi) >> 1));
            t = tex_xmag(t, base, dims, tf, u, v, (w >> ((uint(xi) & 1u) * 12u)) & 0xfffu, TEXR + tab_word(xt, xd));
        }
    }
    if (sc != 0u) t = tex_sel(t, sc);
    if (tlon) t = tex_tlut(t, tl, tlt);
    return t;
}

// The texture environment (raster.c tex_env) on the colour c with the texel tx (12 bits each: tex.glsl
// tex_x12): env 0 modulate, 1 blend toward the environment colour (the words rg and ba: R | G << 16, B,
// 12 bits each), 2 decal (of an RGB texture), 3 decal by the texel's alpha (whatever the texture's
// no-alpha bit says: docs/re-raster.md "A texture without alpha")
uvec3 tex_env(uvec3 c, uvec4 tx, uint env, uint rg, uint ba)
{
    uvec3 t3 = tx.rgb;
    if (env == 0u) c = c * t3 / 4095u;
    else if (env == 1u)
        c = (c * (4095u - t3) + uvec3(rg & 0xfffu, (rg >> 16) & 0xfffu, ba & 0xfffu) * t3) / 4095u;
    else {
        uint da = env == 3u ? tx.a : 4095u;
        c = (c * (4095u - da) + t3 * da) / 4095u;
    }
    return c;
}

// A smooth point's coverage entry (the GEs' table; raster.c prim, docs/re-raster.md "Antialiasing") for
// its steps i across and j along, 0..15 each: the table's word (x) and the byte's shift in it (y).  Rows
// j < 8 are four words each (words 0-31); a row j >= 8 keeps its entries i >= 8 in two words past them,
// its others (i < 8) row i's entry j (i and j swapped).
uvec2 smooth_entry(uint i, uint j)
{
    if (j >= 8u && i < 8u) { uint t = i; i = j; j = t; }
    uint w = 4u * j + (i >> 2u);
    return uvec2(w < 32u ? w : 32u + 2u * (j - 8u) + ((i >> 2u) - 2u), 8u * (i & 3u));
}
