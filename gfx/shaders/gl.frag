// gl.frag - venice HLE's GL draws (gfx.inc DRAW_GL; vk.asm gl_run), the fragment stage: the RE's
// per-pixel work done on fb itself (raster.comp's pixel record: buffer 0 at x, buffer 1 at x +
// W, the depth band at x + 2 W: the depth in R (bits 15:0) and G (31:16), the stencil in B,
// the clip ID in A), inside a fragment-shader-interlock critical section.  The interlock is
// sample-ordered: the critical sections of fragments that cover a sample in common run in primitive
// order, across the draws of the render pass too (a pixel is one sample, but in the pipelines of
// several: below), and fb is coherent, so a later primitive's pixel lands on top as on the RE.
// No attachments, no colour output.  The pass's framebuffer is the screen turned half
// a turn (gl.vert main: so the device's tie rule is the reference model's): fragment (x, y) is
// raster pixel (W - 1 - x, H - 1 - y), and every GL draw is turned alike, so the interlock still
// orders all the fragments of a pixel.  The derivatives change sign only, and are taken absolute.
//
// The record's words (gfx.inc DRAW_GL): [7] bit 0 RGB (else colour index), bit 2 a plane draw
// (PUPDRAW, OVERDRAW, UNDERDRAW: the index into the planes bits 18:17 name, 0 the popup planes, 1
// the overlay's bank 0, 2 its bank 1, 3 the underlay, under the mask in bits 26:19, after the logic
// op on the planes' value, as frag.glsl's plane_write: no blend or colour mask), bit 3 cull back
// faces, bit 4 front faces, bit 6 two-sided lighting (back faces take gl.vert's back colour) (the
// pipeline's front face is counter-clockwise with raster y up: IRIS GL's, docs/re/hle-irisgl.md
// "u.hi 38"); [16] the depth test: bit 0 on, bits 3:1 the compare (ZF_*: 0 never, 1 <, 2 ==, 3 <=,
// 4 >, 5 !=, 6 >=, 7 always), bit 4 the write, the depth floor(z_ndc [20] + [21]) compared as
// signed 32-bit values, stored only when the test is on and passes (hle-irisgl.md "u.hi 3E"); [18]
// bit 10 the clip-ID test (bits 29:24, as the other records); [19] the colour buffers (bins.glsl
// buf0; 3 none); [22] blending (as a Tri's: 0x80000000 | sfactor | dfactor << 4 | equation << 8,
// raster.c's BF_* numbers; 0 none) with the constant in [23] / [24]; textured (bit 7) the texture
// block at [27] (gfx.inc: [17..19] the decoded texture's place at TEXR, filter word and size W x H,
// 0 none; [20] the environment, [21] / [22] its colour), the texel filtered as raster.comp filters
// a Tri's (tex.glsl: u, v in 16.16 level-0 texels, rho the largest of their four derivatives a
// pixel), sharpened or detailed under magnification as raster.comp's (the filter word's bits 4:3,
// the table and the detail texture's place from the sharpen and detail block after the texture
// block, [7] bit 27: tex.glsl tex_xmag, docs/re-raster.md "Sharpen and detail"), or bicubic (bits
// 4:3 3: tex.glsl tex_bicubic, the table the block's [0..63], docs/re-raster.md "Bicubic
// textures"), and put through the environment as raster.comp does (modulate, blend, decal; the
// alpha the texel's for the blend, but under a decal, which mixes by the texel's alpha; with the
// block's no-alpha bit, u.lo 6D's word 29, the fragment's alpha isn't multiplied by the texel's,
// and a decal still mixes by it: docs/re-raster.md "A texture without alpha"); patterned (bit 8)
// the pattern block after it (pixel (x, y) drawn when bit 31 - (x & 31) of row y & 31 is set); [16]
// bits 5-19 the alpha test (the alpha at 8 bits, rounded, against bits 19:12 by bits 8:6's
// compare); bit 9 the fragment block after them (gfx.inc: the stencil test and the colour mask in a
// Tri's encodings, applied as frag.glsl's zs_test and put_px apply them: the stencil (8 bits, the
// depth band's B) tested first, its fail op on a failure, then the depth test and its zfail / zpass
// op; a colour channel whose mask is clear keeps the stored bits, in each buffer written; [3] bits
// 27:16 the alpha's).  The colour comes as 12-bit integers (gl.vert), rounded here to undo the
// interpolation's error; a colour index in R.  frag.glsl put_px: a colour-index pixel's A bit 0
// set; an RGB pixel's A bits 15:4 its alpha (the alpha planes, 2026-12-06: the fragment's alpha,
// blended, through the logic op and the mask as a fourth channel; docs/re-raster.md "Destination
// alpha").  A colour index read back (the logic op, a mask) keeps the stored alpha, else writes 0
// (the alpha planes under a colour-index window: nothing reads them, raster.comp's keep them).
// Lines and points, a polygon mode's too, come clipped, culled and in their face's colour from
// gl.vert; triangles ([3] = 0 and 7) are culled and clipped by the user's planes here.  A smooth
// line or point ([3] = 5 / 6, gl.vert smooth_line / smooth_point): the alpha is scaled by the
// smooth block's coverage for the distance across a line or the offset from a point
// (docs/re-raster.md "Antialiasing").  A smooth triangle ([3] = 7, gl.vert smooth_tri): a pixel is
// drawn when any of the RE's 64 samples is inside the triangle, its alpha scaled by their count /
// 64 (tri_cover).  A multisampled record ([7] bit 29: gfx.inc's multisample block; docs/re-hle.md
// "Multisampling") draws its fragments into the samples of the multisample store (binding 6, smp:
// sample s of pixel (x, y) at (y w + x) SP_MSS + s, R | G << 16, B | A << 16, the depth, the
// stencil) as raster.comp's frag draws a Tri's: a triangle (kind 0, grown by gl.vert's smooth_tri)
// covers the samples whose places are inside it (ms_tri), a line or a point (11, 12) those inside
// its rectangle or square (ms_rect), a character's points (2) every sample of a pixel; the
// alpha-to-mask table and the sample mask keep some of them (the block's [0] bit 10) and alpha to
// one makes the alpha 4095 (bit 9); the alpha test once, then each sample's stencil and depth tests
// and writes, the depth the plane at the sample's place; the fragment's colour (the pixel's
// middle's) blended, logic-opped and masked over each sample that passed (RGB 8/8/8: 8 bits, the
// alpha 4095), then the samples' average, truncated, into the buffer(s).  A tagged pixel (the plane
// band's A bit 0 clear: a clear, an image or a single-sampled write since, [18] bit 16) has its
// samples take its colour first, in the buffer that the operations take.
//
// Nearly all of those are drawn by pipelines of N samples a pixel (SP_RS: vk.asm GM_ROWS, gl_pass),
// the triangles, lines and points (kinds 0, 11, 12) whose scissor lies in the store.  There the device
// rasterizes the RE's samples (vk.asm gl_places), so that triangles aren't grown, and gl_SampleMaskIn
// is the samples a fragment has; its samples and the primitive are 1/16 of a pixel off the RE's, and
// what it interpolates is taken back to the RE pixel's middle (at_mid).  The interlock then holds a
// fragment back only for one that draws the same sample, where two triangles that share an edge both
// have fragments at every pixel along it, and
// what it guards is kept short (main): what a pixel's samples have in common, their average and a
// tagged pixel's other samples, is left to resolve.comp after the pass (tile_mark, ms.glsl MS_NEW).
// (2026-12-11, for vl12's multisampled triangles: 6.3 s of the GPU's time drawn a pixel at a time, 0.58
// s so; docs/perf-ledger.md section 20.)
//
// vk.asm makes several pipelines of gl.vert and gl.frag (gv_spec): the triangles', each for records
// of less than everything, of which it binds the least that has all a record does, and one for each
// other primitive.  The record's kind, flags, logic op and blending are read through their
// specialization constants (layout.glsl SP_KINDS, SP_FLAGS, SP_WID, SP_BLEND), so that a pipeline
// has no code for the rest.
#version 450
#extension GL_ARB_fragment_shader_interlock : require
#extension GL_EXT_shader_explicit_arithmetic_types_int64 : require
#extension GL_GOOGLE_include_directive : require

layout(sample_interlock_ordered) in;

layout(binding = 0, rgba16ui) uniform coherent uimage2D fb;
layout(std430, binding = 1) readonly buffer Draw { uint d[]; };
layout(std430, binding = 5) readonly buffer Bins { uint b[]; };
layout(std430, binding = 5) buffer Tiles { uint tb[]; };            // (the same words: tile_mark's)
layout(std430, binding = 6) coherent buffer Samp { uvec4 smp[]; };   // (vk.asm's multisample store)
layout(push_constant) uniform PC { uint base; } pc;

layout(location = 0) noperspective in vec4 col;
layout(location = 1) noperspective in vec4 colb;                   // (the back faces' colour: two-sided lighting)
layout(location = 3) in float fz;                    // (fog: the eye z)
layout(location = 4) in vec4 cda;                    // (the clip planes' distances: gl.vert)
layout(location = 5) in vec2 cdb;
layout(location = 2) in vec4 tc;                     // (the texture coordinate: level 0's texels, over
                                                     // tc.w: a shadow texture's (u, v, r, q))
layout(location = 9) flat in vec3 lsd;               // (line stipple: gl.vert ls_d)
layout(location = 7) flat in ivec4 pta;              // (a smooth or multisampled triangle's vertices in
layout(location = 8) flat in ivec4 ptb;              // 1/1024 pixels and its winding: gl.vert
                                                     // smooth_tri; a round point's footprint in pta:
                                                     // ms_point)
layout(location = 10) flat in vec4 msa;              // (a multisampled line's ends or point's centre in
layout(location = 11) flat in vec2 msb;              // raster pixels, msb.x half its width or side:
                                                     // gl.vert ms_line, ms_point; a smooth line's ends
                                                     // in msa: smooth_line; msb.y polygon mode LINE's
                                                     // or POINT's polygon offset: pm_offset)

#include "bins.glsl"
#include "tex.glsl"
#include "frag.glsl"

const float LC_HAIR = 1.0 / 16384.0;                 // (a smooth line's or point's distance on the edge of
                                                     // a coverage entry goes this far to one side: main)

// The record's block whose flag is f (layout.glsl blk_off, the blocks' order): its first word
uint blk(uint flags, uint f) { uint h = pc.base; return h + d[h + GL_BLOCKS] + blk_off(flags, f); }
// word j of a block's table (tex.glsl: the sharpen and detail block's [0..63], a bicubic texture's
// table; the lookup table block's)
uint tab_word(uint tab, uint j) { return d[tab + j]; }

// The pixel v (in a stored one's form) over the stored o: an RGB one blended and rounded (frag.glsl
// blend), unless the logic op replaces blending (lopped; ge.u's program)
uvec4 op_px(uvec4 v, uvec4 o, uint ew, uint bm, ivec4 k)
{
    if ((v.a & 1u) != 0u || bm == 0u || (ew & 0x800u) != 0u) return lopped(ew, v, o);
    v = blend(bm, dst4(v), dst4(o), k, 2047);
    return uvec4(v.rgb, v.a << 4);
}

// The fog factor GL's way (the fog block's mode fm, density fd, start fs, end fe) at eye distance ez
float fogf(uint fm, float fd, float fs, float fe, float ez)
{
    float ff = fm == 1u ? (fe != fs ? (fe - ez) / (fe - fs) : 1.0)
             : fm == 2u ? exp(-fd * ez) : exp(-(fd * ez) * (fd * ez));
    return clamp(ff, 0.0, 1.0);
}

// Entry i of the GEs' fog table (docs/re-raster.md "Fog"): round(255 f(d)) for the eye distance d at
// window depth (i << 23) - 2^31, back through the depth mapping (s20, s21: the header's [20], [21]; an
// empty range: the near plane) and the projection's terms p (gfx.inc's fog block, [12..15])
float fog_ent(float i, float s20, float s21, vec4 p, uint fm, float fd, float fs, float fe, float ez)
{
    float zn = s20 != 0.0 ? (i * 8388608.0 - 2147483648.0 - s21) / s20 : -1.0;
    float den = zn * p.y - p.x;
    if (den != 0.0) ez = abs((p.z - zn * p.w) / den);
    return floor(fogf(fm, fd, fs, fe, ez) * 255.0 + 0.5);
}

// A smooth triangle (kind 7) at pixel p: how many of the RE's 64 samples are inside it, raster.c
// tri_cover's count (the middles of an 8 x 8 grid's cells, (2 i + 1) / 16 of the pixel, i and j
// 0..7), exactly, from its vertices in 1/1024 pixels: on edge a -> b, E = w ((b - a) x (s - a)), w
// the winding, is > 0 inside, and a sample on an edge is inside when E's gradient (gx, gy) points
// to -x, or straight down when level (a plain triangle's tie rule, raster.c tri_span).  A pixel
// whose extreme samples settle it (none in, or all) is counted without the loop.
int tri_cover(ivec2 p)
{
    i64vec2 v[3] = i64vec2[3](i64vec2(pta.xy), i64vec2(pta.zw), i64vec2(ptb.xy));
    int64_t o = int64_t(ptb.z), sx = int64_t(p.x) * 1024 + 64, sy = int64_t(p.y) * 1024 + 64;
    int64_t base[3], gx[3], gy[3];
    bool tie[3], all = true;
    for (int e = 0; e < 3; e++) {
        i64vec2 a = v[e], b = v[(e + 1) % 3];
        int64_t ex = o * (b.x - a.x), ey = o * (b.y - a.y);
        gx[e] = -ey; gy[e] = ex;
        tie[e] = gx[e] < 0 || (gx[e] == 0 && gy[e] < 0);
        base[e] = ex * (sy - a.y) - ey * (sx - a.x);
        int64_t hi = base[e] + max(896 * gx[e], int64_t(0)) + max(896 * gy[e], int64_t(0));
        int64_t lo = base[e] + min(896 * gx[e], int64_t(0)) + min(896 * gy[e], int64_t(0));
        if (tie[e] ? hi < 0 : hi <= 0) return 0;
        all = all && (tie[e] ? lo >= 0 : lo > 0);
    }
    if (all) return 64;
    int n = 0;
    for (int j = 0; j < 8; j++)
        for (int i = 0; i < 8; i++) {
            bool ins = true;
            for (int e = 0; e < 3; e++) {
                int64_t w = base[e] + 128 * gx[e] * int64_t(i) + 128 * gy[e] * int64_t(j);
                ins = ins && (tie[e] ? w >= 0 : w > 0);
            }
            if (ins) n++;
        }
    return n;
}

// A multisampled triangle (kind 0; gl.vert smooth_tri: pta / ptb) at pixel p: bit s where sample
// s's place (ms_pos: eighths of a pixel from the middle, 128 of the 1/1024 pixels) is inside it,
// tested as tri_cover tests the RE's 64 (raster.comp ms_cover: the point-sampled mask); with mid
// the pixel's middle alone, all ones or none (a pixel outside the multisample store, drawn
// single-sampled)
uint ms_tri(ivec2 p, uint mb, uint n, bool mid)
{
    i64vec2 v[3] = i64vec2[3](i64vec2(pta.xy), i64vec2(pta.zw), i64vec2(ptb.xy));
    int64_t o = int64_t(ptb.z), sx = int64_t(p.x) * 1024 + 512, sy = int64_t(p.y) * 1024 + 512;
    int64_t base[3], gx[3], gy[3];
    bool tie[3], im = true;
    for (int e = 0; e < 3; e++) {
        i64vec2 a = v[e], b = v[(e + 1) % 3];
        int64_t ex = o * (b.x - a.x), ey = o * (b.y - a.y);
        gx[e] = -ey; gy[e] = ex;
        tie[e] = gx[e] < 0 || (gx[e] == 0 && gy[e] < 0);
        base[e] = ex * (sy - a.y) - ey * (sx - a.x);   // (at the middle)
        im = im && (tie[e] ? base[e] >= 0 : base[e] > 0);
    }
    if (mid) return im ? ~0u : 0u;
    uint m = 0u;
    for (uint s = 0u; s < n; s++) {
        ivec2 ij = ms_pos(mb + GL_MB_POS, s);
        bool ins = true;
        for (int e = 0; e < 3; e++) {
            int64_t w = base[e] + 128 * gx[e] * int64_t(ij.x) + 128 * gy[e] * int64_t(ij.y);
            ins = ins && (tie[e] ? w >= 0 : w > 0);
        }
        if (ins) m |= 1u << s;
    }
    return m;
}

// A multisampled line's or point's samples (kinds 11, 12; gl.vert ms_line, ms_point) at pixel p: bit
// s where sample s's place is inside the RE's rectangle (msa's ends, msb.x to each side) or square
// (centre msa.xy, msb.x to each side), each pair of opposite edges half-open as a band of the GEs'
// (one edge >= 0, the other < 0: raster.comp ms_edge; which side keeps a tie GUESS); with mid the
// pixel's middle alone, all ones or none
uint ms_rect(ivec2 p, uint mb, uint n, bool pt, bool mid)
{
    vec2 dv = msa.zw - msa.xy;
    float L = length(dv);
    vec2 dir = !pt && L > 1e-6 ? dv / L : vec2(1.0, 0.0), nrm = vec2(-dir.y, dir.x);
    float lo = pt ? -msb.x : 0.0, hi = pt ? msb.x : L;
    uint m = 0u;
    for (uint s = 0u; s < (mid ? 1u : n); s++) {
        vec2 q = vec2(p) + 0.5 + (mid ? vec2(0.0) : vec2(ms_pos(mb + GL_MB_POS, s)) / 8.0) - msa.xy;
        float t = dot(q, dir), u = dot(q, nrm);
        if (t >= lo && t < hi && u >= -msb.x && u < msb.x) m |= 1u << s;
    }
    return mid ? (m != 0u ? ~0u : 0u) : m;
}

// A round point's samples at pixel p (kind 12 under [7] GL_F_RPT, msshape: gl.vert ms_point): its
// table's mask for the pixel, from the round point block (hlegl.asm rp_block) by pta, the
// footprint's lower left pixel, D and the place of the point's middle; none outside the footprint.
// The GEs send the footprint as 2 x 2 pixel quads, each with its four masks in place of the sample
// masks (0x4180, 0x4181) and edges that take in every sample of them (6.5.22's sub_FFE68D80:
// CONFIRMED from its code and the raster's registers, docs/re-raster.md "Round points")
uint rp_mask(uint flags, ivec2 p)
{
    uint rb = blk(flags, GL_F_RPT);
    int D = pta.z;
    ivec2 o = p - pta.xy;
    if (D != int(d[rb + GL_RB_D]) || any(lessThan(o, ivec2(0))) || any(greaterThanEqual(o, ivec2(D)))) return 0u;
    uint i = uint((pta.w * D + o.y) * D + o.x);
    return (d[rb + GL_RB_WORDS + (i >> 1)] >> (16u * (i & 1u))) & 0xffffu;
}

// An N-sample pipeline's fragments (SP_RS) take the depth test four of their samples at a time, all
// four's loads before any's compare, and write the depths four at a time too, in no loop: inside the
// interlock it is the length of the longest chain of loads and stores that counts, as each fragment
// of a pile of them waits for the one before (docs/perf-ledger.md section 20).  The colours go in a
// loop over the samples that passed, which costs a fragment that has none nothing (one behind
// another: 2026-12-11, vl12's GL time 708 -> 622 ms with the depths written first).  A stencil test,
// a logic op, blending or a colour mask take a sample at a time (main).
//
// The depths of the four whose places the word pw has (ms_pos: eighths of a pixel from the middle,
// signed): the plane's there, zb at the pixel's middle and zdx, zdy its slopes a pixel
ivec4 ms_z4(uint pw, float zb, float zdx, float zdy)
{
    uvec4 v = uvec4(pw) >> uvec4(0u, 6u, 12u, 18u);
    vec4 i = vec4(ivec4((v & 7u) ^ 4u) - 4), j = vec4(ivec4(((v >> 3) & 7u) ^ 4u) - 4);
    return ivec4(clamp(floor(zb + zdx * i / 8.0 + zdy * j / 8.0), -2147483648.0, 2147483520.0));
}
// The stored depths of the four from ix on, each whose bit m hasn't read as sample own's, one the
// fragment has: the sample interlock makes a sample the fragment's alone only while it covers it,
// and reading one another fragment may be writing is a data race, which Vulkan's memory model
// leaves the application to avoid ("Data Race").  Read with no branch (2026-12-11: vl12's GL time
// 622 -> 581 ms against each read under its own bit)
ivec4 ms_zd4(uint ix, uint m, uint own)
{
    return ivec4(int(smp[(m & 1u) != 0u ? ix : own].z), int(smp[(m & 2u) != 0u ? ix + 1u : own].z),
                 int(smp[(m & 4u) != 0u ? ix + 2u : own].z), int(smp[(m & 8u) != 0u ? ix + 3u : own].z));
}
// cmp of each two of the four: a bit each
uint cmp4(uint f, ivec4 a, ivec4 b)
{
    uvec4 r = uvec4(lessThan(a, b)) * (f & 1u) | uvec4(equal(a, b)) * ((f >> 1) & 1u)
            | uvec4(greaterThan(a, b)) * ((f >> 2) & 1u);
    return r.x | r.y << 1 | r.z << 2 | r.w << 3;
}
// The depths z written into those of the four from ix on whose bits m has
void ms_zput4(uint ix, uint m, ivec4 z)
{
    if ((m & 1u) != 0u) smp[ix].z = uint(z.x);
    if ((m & 2u) != 0u) smp[ix + 1u].z = uint(z.y);
    if ((m & 4u) != 0u) smp[ix + 2u].z = uint(z.z);
    if ((m & 8u) != 0u) smp[ix + 3u].z = uint(z.w);
}

// An N-sample pipeline's inputs (SP_RS: main) at the RE pixel's middle.  The device can't put a sample
// on its pixel's edge (VK_EXT_sample_locations' range ends before 1), where the RE's place -4/8 lies
// once turned with the framebuffer, so vk.asm gl_places puts the device's samples 1/16 of a pixel
// towards -x and -y of the framebuffer from the RE's places, and gl.vert moves the primitive with
// them: the device's samples cover what the RE's do, and what it interpolates at its pixel's middle
// is the primitive's 1/16 of a pixel off the RE pixel's middle in x and y.  at_mid takes a value
// linear in the screen (a noperspective input, 1 / w, the depth, a perspective input times 1 / w)
// back there by its slopes, exactly but for the floats' rounding.  (In uniform control flow.)
vec4 at_mid(vec4 v) { return v - (dFdxFine(v) + dFdyFine(v)) * 0.0625; }
float at_mid(float v) { return v - (dFdxFine(v) + dFdyFine(v)) * 0.0625; }

// The fragment's samples on the kept side of four clip planes, a bit each: n of them at their
// places (the multisample block at mb), or for n 0 the pixel's middle alone, all ones or none.  v:
// gl.vert's distances over w, as which they are linear in the screen.  (The GEs clip the polygon
// itself, so that in a multisampled window its samples smooth the cut.)
uint clip_mask(vec4 v, uint mb, uint n)
{
    vec4 o = SP_RS != 0u ? at_mid(v) : v, dx = -dFdxFine(v), dy = -dFdyFine(v);   // (the raster's x and y)
    uint m = 0u;
    for (uint s = 0u; s < max(n, 1u); s++) {
        vec2 q = n != 0u ? vec2(ms_pos(mb + GL_MB_POS, s)) / 8.0 : vec2(0.0);
        if (all(greaterThanEqual(o + dx * q.x + dy * q.y, vec4(0.0)))) m |= 1u << s;
    }
    return n != 0u ? m : m != 0u ? ~0u : 0u;
}

// Pixel p's 16 x 16 tile marked for resolve.comp, as bin.comp marks one for raster.comp
void tile_mark(ivec2 p)
{
    uint t = uint((p.y >> 4) * TILES_X + (p.x >> 4));
    if (tb[BINS_FLAGS + t] == 0u && atomicExchange(tb[BINS_FLAGS + t], 1u) == 0u)
        tb[BINS_LIST + atomicAdd(tb[BINS_COUNT], 1u)] = t;
}

// A texture coordinate, in level 0's texels, as 16.16, toward zero (raster.asm's).  32 bits end at 2^15
// texels: past them a repeating axis goes back by whole repeats (4096 texels, a multiple of every side,
// so that the float's difference is exact); a clamped one (cl) stays off its edge
int tex_fix(float x, bool cl)
{
    if (!cl && abs(x) >= 32767.0) x -= floor(x / 4096.0) * 4096.0;
    return int(clamp(x * 65536.0, -2147483648.0, 2147483520.0));
}

void main()
{
    uint h = pc.base;
    uint flags = d[h + GL_FLAGS] & SP_FLAGS, zm = d[h + GL_ZTEST], ew = d[h + DR_WID] & SP_WID, eb = d[h + DR_BUF],
         bm = d[h + DR_BLEND] & SP_BLEND;
    // the inputs at the RE pixel's middle (at_mid: an N-sample pipeline's): a perspective one's value
    // over w and its 1 / w taken back
    vec4 icol = col, icolb = colb, itc = tc;
    float iw = gl_FragCoord.w, izf = gl_FragCoord.z, ifz = fz;
    if (SP_RS != 0u) {
        float iw0 = at_mid(iw);
        icol = at_mid(col); icolb = at_mid(colb);
        itc = at_mid(tc * iw) / iw0; ifz = at_mid(fz * iw) / iw0;
        iw = iw0; izf = at_mid(izf);
    }
    uint kind = d[h + GL_KIND];
    bool tri = is_kind(kind, 0u) || is_kind(kind, 7u);  // (only triangles have faces here: gl.vert has
    bool front = !tri || gl_FrontFacing;                // culled and coloured the lines and points)
    bool cull = tri && (flags & (front ? GL_F_CULLF : GL_F_CULLB)) != 0u;
    ivec2 p = ivec2(W - 1, H - 1) - ivec2(gl_FragCoord.xy);   // (the raster pixel: the framebuffer is the
                                                        // screen turned half a turn, gl.vert main)
    int cov = is_kind(kind, 7u) && ptb.z != 0 ? tri_cover(p) : 64;   // (a smooth triangle's samples inside)
    // a multisampled record ([7] bit 29, the multisample block at mb): its samples at this pixel,
    // msk, when it's RGB and not a plane draw and the pixel is inside the store (msr): in an N-sample
    // pipeline (SP_RS) those the device has in the fragment; in another a triangle (kind 0, grown)
    // covers those inside it, a line or a point (11, 12) too (in either: gl.vert grows those in both),
    // a round point (12 under GL_F_RPT) its table's (rp_mask), a character's all of them; outside
    // the store the pixel is drawn single-sampled where its middle is inside, a round point's where
    // its mask has any sample (cov 0 or 64)
    bool fms = (flags & GL_F_MS) != 0u, msr = fms && (flags & (GL_F_RGB | GL_F_PLANE)) == GL_F_RGB;
    uint mb = fms ? blk(flags, GL_F_MS) : 0u, msn = 0u, at = 0u, msk = ~0u;
    if (msr) {
        uint mw = d[mb + GL_MB_W], mh = d[mb + GL_MB_H];
        msn = min(d[mb + GL_MB_N] & 31u, 16u);
        at = uint(p.y) * mw + uint(p.x);
        msr = SP_MSS != 0u && msn != 0u && uint(p.x) < mw && uint(p.y) < mh
            && at * SP_MSS + SP_MSS <= uint(smp.length());
    }
    bool mpt = is_shape(kind, 12u), mln = mpt || is_shape(kind, 11u), rpt = mpt && (flags & GL_F_RPT) != 0u;
    uint rpm = rpt ? rp_mask(flags, p) : 0u;
    if (SP_RS != 0u) {
        msk = msr ? uint(gl_SampleMaskIn[0]) : 0u;
        if (rpt) msk &= rpm;
        else if (mln) msk &= ms_rect(p, mb, msn, mpt, false);
    } else if (fms && ((tri && ptb.z != 0) || mln)) {
        msk = tri ? ms_tri(p, mb, msn, !msr)
            : rpt ? (msr ? rpm : (rpm != 0u ? ~0u : 0u)) : ms_rect(p, mb, msn, mpt, !msr);
        if (!msr && msk == 0u) cov = 0;
    }
    if (msr) msk &= (1u << msn) - 1u;
    bool rgb = (flags & GL_F_RGB) != 0u;
    vec4 cf = ((flags & GL_F_TWOSIDE) != 0u && !front) ? icolb : icol;
    uvec3 c = rgb ? uvec3(clamp(cf.rgb + 0.5, 0.0, 4095.0)) : uvec3(uint(cf.r + 0.5) & 0xfffu, 0u, 0u);
    int sa = int(clamp(cf.a + 0.5, 0.0, 4095.0));
    // the texel (raster.comp's Tri: raster.c texel): its derivatives first, in uniform control flow;
    // (u, v) over q (1 but for a shadow texture's projective coordinates)
    vec2 uv = itc.xy / (itc.w != 0.0 ? itc.w : 1.0);
    float rw = itc.z / (itc.w != 0.0 ? itc.w : 1.0);        // (a 3D texture's r over q: gl.vert)
    // their derivatives at the pixel itself, as the model takes them (raster.c texel: d(S/W)/dx =
    // (dS/dx - (S/W) dW/dx) / W), not across its 2 x 2 quad's neighbours: tc over the clip w is
    // linear in the screen, so its differences are its exact slopes, and d(a/b) = (a' b - a b') / b^2
    // (2026-12-06: a perspective triangle's level of detail, sharpen's and detail's table entries
    // with it, had been a half pixel's change off)
    vec4 hc = itc * iw, hdx = dFdxFine(hc), hdy = dFdyFine(hc);
    float hq = hc.w != 0.0 ? hc.w : 1.0, hq2 = 65536.0 / (hq * hq);
    vec2 tdx = (hdx.xy * hq - hc.xy * hdx.w) * hq2, tdy = (hdy.xy * hq - hc.xy * hdy.w) * hq2;
    float rdx = (hdx.z * hq - hc.z * hdx.w) * hq2, rdy = (hdy.z * hq - hc.z * hdy.w) * hq2;
    // the depth before its floor, and its largest slope a pixel (displacepolygon's offset)
    float zr = (2.0 * izf - 1.0) * uintBitsToFloat(d[h + GL_ZSCALE]) + uintBitsToFloat(d[h + GL_ZOFF]);
    float zdx = -dFdxFine(zr), zdy = -dFdyFine(zr);     // (its slopes along raster x and y: the
    float dzm = max(abs(zdx), abs(zdy));                // framebuffer is turned; a sample's depth)
    bool sph = (flags & GL_F_SPH) != 0u;                // (a fast sphere: its texel makes the colour
    uvec4 stx = uvec4(0u);                              // and the depth, below)
    if (rgb && (flags & GL_F_TEX) != 0u) {
        uint t = blk(flags, GL_F_TEX), dims = d[t + GL_TB_DIMS];   // (W x H, as a Tri's: tex.glsl)
        if (dims != 0u) {
            uint base = TEXR + d[t + GL_TB_PLACE], tf = d[t + GL_TB_FILTER], envw = d[t + GL_TB_ENV], env = envw & 3u;
            bool sh = (d[t + GL_TB_TYPE] & 0xeffu) == 0x400u;    // (a shadow texture: it clamps whatever dims say)
            uint u = uint(tex_fix(uv.x, sh || (dims & 0x200u) != 0u)), v = uint(tex_fix(uv.y, sh || (dims & 0x400u) != 0u));
            uint rho = uint(min(max(max(abs(tdx.x), abs(tdy.x)), max(abs(tdx.y), abs(tdy.y))), 2147483520.0));
            // the texel (frag.glsl tex_fetch): a shadow texture's, 0x400 or bicubic 0x500 (raster.comp's
            // flag 128), r over q in 24.8 depth units, LEQUAL in tf's bit 15 (raster.asm raster_gl_tex);
            // a 3D texture's r over q in 16.16 texels, rho the worst of six; the bicubic, sharpen and
            // detail tables in the sharpen and detail block ([7] bit 27), the detail texture's place its
            // word 65; TV_COMPONENT_SELECT's field [20] bits 10:7; the lookup table ([7] bit 28: its
            // block) by [20] bits 4:3 its mode, 6:5 the format's kind, bit 2 0x418F = 1
            int r = 0;
            if (sh) r = int(clamp(rw, -2147483648.0, 2147483520.0));
            else if ((dims & 0xf000u) != 0u) {
                r = tex_fix(rw, (dims & 0x800u) != 0u);
                rho = max(rho, uint(min(max(abs(rdx), abs(rdy)), 2147483520.0)));
            }
            uvec4 tx = tex_fetch(base, dims, tf, u, v, r, rho, sh, (flags & GL_F_XMAG) != 0u, blk(flags, GL_F_XMAG),
                                 GL_XB_DETAIL, (envw >> 7) & 15u, (flags & GL_F_TLUT) != 0u,
                                 ((envw >> 3) & 15u) | ((envw & 4u) << 2), blk(flags, GL_F_TLUT));
            if (sph) stx = tx;
            else {
                c = tex_env(c, tx, env, d[t + GL_TB_ENVC], d[t + GL_TB_ENVC + 1u]);   // (a decal by
                                                // the texel's alpha whatever bit 2 says: round_pnts,
                                                // FITTED)
                if (env < 2u && (envw & 4u) == 0u) sa = sa * int(tx.a) / 4095;   // (bit 2, word
                                                // 29: the fragment's alpha alone, docs/re-raster.md)
            }
        }
    }
    // fog (the fog block, [7] bit 11, RGB; hlegl.asm fog_block): f by GL's LINEAR (end - d) / (end -
    // start), EXP e^(-density d), EXP2 e^(-(density d)^2) (IRIS GL's fogvertex the same three, its
    // density scaled), the alpha kept.  The GEs' table (docs/re-raster.md "Fog", 2026-12-02): entry
    // i = round(255 f(d)) for the eye distance d at window depth (i << 23) - 2^31, back through the
    // depth mapping ([20], [21]) and the projection ([12..15]: fog_ent); the pixel's f between entries
    // (z + 2^31) >> 23 and the next by the depth's low 23 bits, C = (C f + Cfog (255 - f)) / 255
    // rounded (the fog colour 12 bits as the GEs make them).  FITTED to SGI's images of newtoy's three
    // fog tests: entry alone (raster.c fog_px's rule), rounded f, floored C and GL's own continuous f
    // each matched fewer pixels.  An empty depth range: every entry the near plane's.  With no
    // projection (IRIS GL's single matrix mode) d = |eye z| and f continuous
    if (rgb && (flags & GL_F_FOG) != 0u) {
        uint gb = blk(flags, GL_F_FOG);
        uint fm = d[gb + GL_GB_MODE];
        float ez = abs(ifz), fd = uintBitsToFloat(d[gb + GL_GB_DENS]);
        float fs = uintBitsToFloat(d[gb + GL_GB_START]), fe = uintBitsToFloat(d[gb + GL_GB_END]);
        vec4 pj = vec4(uintBitsToFloat(d[gb + GL_GB_PROJ]), uintBitsToFloat(d[gb + GL_GB_PROJ + 1u]),
                       uintBitsToFloat(d[gb + GL_GB_PROJ + 2u]), uintBitsToFloat(d[gb + GL_GB_PROJ + 3u]));
        bool tab = pj.y != 0.0 || pj.w != 0.0;
        vec3 fcu = clamp(vec3(uintBitsToFloat(d[gb + GL_GB_COL]), uintBitsToFloat(d[gb + GL_GB_COL + 1u]), uintBitsToFloat(d[gb + GL_GB_COL + 2u])), 0.0, 1.0);
        if (tab) {
            float s20 = uintBitsToFloat(d[h + GL_ZSCALE]), s21 = uintBitsToFloat(d[h + GL_ZOFF]);
            float zz = clamp((floor(zr) + 2147483648.0) / 8388608.0, 0.0, 511.999);
            float i0 = floor(zz);
            float f0 = fog_ent(i0, s20, s21, pj, fm, fd, fs, fe, ez);
            float f1 = fog_ent(min(i0 + 1.0, 511.0), s20, s21, pj, fm, fd, fs, fe, ez);
            float f8 = f0 + (f1 - f0) * (zz - i0);
            vec3 fc = clamp(floor(fcu * 4095.0 + 1.0 / 2048.0), 0.0, 4095.0);
            c = uvec3(clamp(floor((vec3(min(c, uvec3(4095u))) * f8 + fc * (255.0 - f8)) / 255.0 + 0.5), 0.0, 4095.0));
        } else {
            float ff = fogf(fm, fd, fs, fe, ez);
            c = uvec3(clamp(vec3(c) * ff + fcu * 4095.0 * (1.0 - ff) + 0.5, 0.0, 4095.0));
        }
    }
    // a smooth line or point (kinds 5, 6; gfx.inc's smooth block, last): the alpha times the RE's
    // coverage, its entry in 7 bits, rounded (raster.c prim, the JIT's: CONFIRMED by SGI's frames),
    // before the alpha test and the blending; an index (not a plane draw's) has it as its low four
    // bits, all of it 15 (raster.c frag_px).  A smooth triangle's (kind 7) is its samples' count.  A
    // point's entry is (min(|t.x| / S x 16, 15), min(|t.y| / S x 16, 15)) in its 48 words (frag.glsl
    // smooth_entry, gfx.inc), t its offset from the middle; a line's min(|t| / S x 64, 63), t the
    // distance across it.  Both are taken from msa, the GEs' own middle or ends (interpolated ones are
    // off by the corners' rounding, 1/512 pixel): on the RE's grid many fall on an entry's edge.  The
    // GEs' E1 + E2 (raster.comp: |E1 + E2| >> 14) steps by slopes of whole units: where these are exact,
    // S 1, 2, 4, it is the entry past the edge; else the one past it on a line's right, a point's left and
    // below it, and the one before it on the other side, the other way about on a line straight to the
    // left, which they scan upwards too (CONFIRMED by their registers, 6.2, 2027-01-01; S 2.5, whose
    // slopes round otherwise, stays an entry off on a line straight up).
    // Within a pixel of a line's end, half a pixel past its vertex, the distance to it scales the coverage
    // in 32nds of a pixel, rounded down at the first end and up at the second, the other way about on a
    // line that falls (the GEs' edges' signs); a whole number of them stays on a line along x or y, and
    // the slopes of a diagonal one fall short of it
    int c7 = is_kind(kind, 7u) ? 2 * cov : 256;         // (of 128; 256: not smooth)
    bool sml = is_shape(kind, 5u);
    if (sml || is_shape(kind, 6u)) {
        uint sb = blk(flags, GL_F_SMOOTH), cv;          // (the indexes bounded, a NaN's too)
        float S = max(uintBitsToFloat(d[sb + GL_SB_S]), 1e-6);
        vec2 q = vec2(p) + 0.5, t = q - msa.xy;
        float hair = -LC_HAIR;
        int m = 32;
        if (sml) {
            vec2 dv = msa.zw - msa.xy;
            float L = length(dv), o = dv.x * dv.y == 0.0 ? 1.0 / 1024.0 : -1.0 / 1024.0;
            vec2 dir = L > 1e-6 ? dv / L : vec2(1.0, 0.0);
            vec2 e = vec2(dot(t, dir), dot(msa.zw - q, dir)) * 32.0 + 16.0;     // (first end, second)
            if (dv.y < 0.0) e = e.yx;
            if (dv.y == 0.0 && dv.x < 0.0) hair = LC_HAIR;
            m = clamp(int(clamp(min(floor(e.x + o), ceil(e.y - o)), 0.0, 32.0)), 0, 32);
            t.x = t.y * dir.x - t.x * dir.y;            // (to its left)
        }
        if ((floatBitsToUint(S) & 0x7fffffu) != 0u) t += hair;
        t = (abs(t) + 0.5 * LC_HAIR) / S;
        if (sml) {
            uint k = min(uint(clamp(t.x * 64.0, 0.0, 63.0)), 63u);
            cv = (d[sb + GL_SB_TAB + (k >> 2u)] >> (8u * (k & 3u))) & 0xffu;
        } else {
            uvec2 se = smooth_entry(min(uint(clamp(t.x * 16.0, 0.0, 15.0)), 15u),
                                    min(uint(clamp(t.y * 16.0, 0.0, 15.0)), 15u));
            cv = (d[sb + GL_SB_TAB + se.x] >> se.y) & 0xffu;
        }
        c7 = int((cv + 1u) >> 1) * m >> 5;
    }
    if (c7 <= 128) {
        if (rgb) sa = sa * c7 >> 7;
        else if ((flags & GL_F_PLANE) == 0u) c.r = (c.r & ~15u) | uint(min(c7 >> 3, 15));
    }
    ivec4 k = blend_k(d[h + DR_BKRG], d[h + DR_BKBA]);
    float zoff = 0.0, pof = 0.0, pob = 0.0;             // displacepolygon: the fragment block's [4];
    if ((flags & GL_F_FRAG) != 0u) {                    // OpenGL's polygon offset: [5], [6]
        uint fk = blk(flags, GL_F_FRAG);
        zoff = uintBitsToFloat(d[fk + GL_FB_DISP]); pof = uintBitsToFloat(d[fk + GL_FB_POF]); pob = uintBitsToFloat(d[fk + GL_FB_POB]);
    }
    float zb = zoff != 0.0 ? zr + zoff * (dzm + 1.0)    // (offset: s (the largest slope + 1), INFERRED
             : pof != 0.0 || pob != 0.0                 // from shad's maps; OpenGL's: factor x slope +
             ? zr + (is_poly(kind) ? msb.y : pof * dzm + pob) : zr;   // constant, the GEs', INFERRED by
    int z = 0;                                          // injection, po1: a polygon mode's edge or
    if ((zm & 1u) != 0u)                                // corner has its polygon's from gl.vert)
        z = int(clamp(floor(zb), -2147483648.0, 2147483520.0));
    // a fast sphere (GL_F_SPH, hlegl.asm hgl_sphdraw) from libsphere's texel (R the highlight and G
    // the diffuse light, each halved, B the height, the texel 0 outside the disc), as the library
    // means it (the image engines' own rule unknown: GUESS, the rounding too): nothing outside the
    // disc, the colour sphcolor's (pta.z = R | G << 12, pta.w = B, 12 bits) x 2 G + 2 R, alpha
    // full, the depth the centre's (pta.x, 24 bits) less the height's 8 bits x the depth radius
    // (pta.y) / 256, in the depth's top 24 bits
    if (sph) {
        uvec3 sc = uvec3(uint(pta.z) & 0xfffu, uint(pta.z) >> 12, uint(pta.w) & 0xfffu);
        c = uvec3(min(floor(vec3(sc) * (2.0 * float(stx.g) / 4095.0) + 2.0 * float(stx.r) + 0.5), 4095.0));
        sa = 4095;
        int hb = int(stx.b >> 4u), rz = pta.y;          // (tex_x12's x << 4 | x >> 4: the byte back)
        int dz = clamp((rz >> 8) * hb + (((rz & 255) * hb) >> 8), -16777216, 16777216);
        z = clamp(pta.x - dz, -8388608, 8388607) << 8;
        if (stx.a == 0u) cov = 0;
    }
    bool pass = !cull && cov > 0;
    if (tri && (flags & GL_F_CLIP) != 0u) {             // the clip planes (gl.vert's distances)
        uint n = msr ? msn : 0u;
        n = clip_mask(cda * gl_FragCoord.w, mb, n) & clip_mask(vec4(cdb, 0.0, 0.0) * gl_FragCoord.w, mb, n);
        msk &= n;
        pass = pass && n != 0u;
    }
    if ((flags & GL_F_PAT) != 0u) {                     // the pattern (a Tri's flag 8, screen-anchored)
        uint pb = blk(flags, GL_F_PAT);
        pass = pass && ((d[pb + (uint(p.y) & 31u)] >> (31u - (uint(p.x) & 31u))) & 1u) != 0u;
    }
    if ((flags & GL_F_STIP) != 0u) {                    // line stipple (lines' alone; the block,
        uint lb = blk(flags, GL_F_STIP);                // last): the RE's rule, the pixel's count
        int rep = max(int(d[lb + GL_LS_REP]), 1);       // (gl.vert ls_d) over the repeat (floored), & 15
        int si = int(dot(lsd, vec3(p, 1.0)));           // its bit of the pattern
        int q = si >= 0 ? si / rep : -((rep - 1 - si) / rep);
        pass = pass && ((d[lb + GL_LS_PAT] >> uint(q & 15)) & 1u) != 0u;
    }
    // multisampled: the masks (frag.glsl ms_amask) and alpha to one (raster.comp frag); a round
    // point's table has taken the sample masks' place (rp_mask), alpha to mask still applies
    if (msr && (d[mb + GL_MB_N] & 0x600u) != 0u) {
        uint ai = uint(sa) >> 8;
        msk &= rpt ? (d[mb + GL_MB_AMASK + (ai >> 1)] >> (16u * (ai & 1u))) & 0xffffu
                   : ms_amask(mb + GL_MB_AMASK, mb + GL_MB_SMASK, sa, p);
        if ((d[mb + GL_MB_N] & 0x200u) != 0u) sa = 4095;
    }
    if ((msr || SP_RS != 0u) && msk == 0u) pass = false;
    if ((zm & 32u) != 0u)                               // the alpha test, at 8 bits (frag.glsl alpha_test)
        pass = pass && alpha_test((zm >> 6) & 7u, sa, int((zm >> 12) & 0xffu), true);
    uint sm = 0u, srefw = 0u;                           // the fragment block: stencil, colour mask (a
    bool cmon = false;                                  // colour index's its R lane alone: [3] is its
    uvec4 cm = uvec4(0xfffu);                           // clamp, gl.vert)
    if ((flags & GL_F_FRAG) != 0u) {
        uint fk = blk(flags, GL_F_FRAG);
        sm = d[fk + GL_FB_STEN]; srefw = d[fk + GL_FB_REF];
        cmon = (d[fk + GL_FB_CMASK] & 0x80000000u) != 0u;
        cm = cm_lanes(d[fk + GL_FB_CMASK], d[fk + GL_FB_CMASK + 1u]);
    }
    bool rd = (ew & 0x800u) != 0u || (rgb && bm != 0u) || cmon;   // (the stored colour is read: only for
                                                        // the logic op, blending or a mask)
    bool m8 = msr && (d[mb + GL_MB_N] & 0x100u) != 0u;
    uvec4 px = uvec4(c, rgb ? uint(sa) << 4 : 1u);      // the fragment as a stored pixel, and the buffers:
    ivec2 p1 = p + ivec2(BAND_C1 * W, 0), po = op_buf1(eb) ? p1 : p;   // 1's place, and the operations'
    // an N-sample pipeline's fragment (SP_RS): all that can be is worked out here, before the interlock:
    // its samples go, the clip ID's test made (nothing in the pass writes the clip IDs, or the tags),
    // their colour mv, for no logic op, blending or mask, their depths, and its tile marked for resolve.comp
    uint go = 0u, ix = at * SP_MSS;
    bool son = (sm & 32u) != 0u, zon = (zm & 1u) != 0u, zw = (zm & 17u) == 17u, cw = eb != 3u, tag = false;
    uvec2 mv = uvec2(0u);
    uvec4 bk = uvec4(0u);
    ivec4 z0 = ivec4(0), z1 = z0, z2 = z0, z3 = z0;
    if (SP_RS != 0u && pass
        && ((ew & 0x400u) == 0u || imageLoad(fb, p + ivec2(BAND_ZS * W, 0)).a == ((ew >> 24) & 63u))) {
        go = msk;
        mv = ms_pack(ms_keep(px, m8)) | uvec2(MS_NEW, 0u);
        if (zon) {
            z0 = ms_z4(d[mb + GL_MB_POS], zb, zdx, zdy);
            if (SP_RS > 4u) z1 = ms_z4(d[mb + GL_MB_POS + 1u], zb, zdx, zdy);
            if (SP_RS > 8u) {
                z2 = ms_z4(d[mb + GL_MB_POS + 2u], zb, zdx, zdy);
                z3 = ms_z4(d[mb + GL_MB_POS + 3u], zb, zdx, zdy);
            }
        }
        if (cw && rd) {                                 // (a tagged pixel: the samples the pass hasn't
            tag = (imageLoad(fb, p + ivec2(BAND_PW * W, 0)).a & 1u) == 0u;   // drawn are its buffer's
            if (tag) bk = imageLoad(fb, po);            // colour)
        }
        if (cw) tile_mark(p);
    }
    beginInvocationInterlockARB();
    if (SP_RS != 0u) {                                  // an N-sample pipeline's: the tests first
        if (son) {
            uint ps = 0u;
            for (uint mm = go; mm != 0u; mm &= mm - 1u) {
                uint s = uint(findLSB(mm));
                int z = s < 4u ? z0[s & 3u] : s < 8u ? z1[s & 3u] : s < 12u ? z2[s & 3u] : z3[s & 3u];
                uvec2 q = smp[ix + s].zw;
                uint st = q.y;
                int zd = int(q.x);
                if (zs_test(sm, zm, srefw, z, st, zd)) ps |= 1u << s;
                if (st != q.y) smp[ix + s].w = st;
            }
            go = ps;
        } else if (zon && go != 0u) {
            uint f = (zm >> 1) & 7u, own = ix + uint(findLSB(go));
            ivec4 o0 = ms_zd4(ix, go, own), o1 = ivec4(0), o2 = o1, o3 = o1;
            if (SP_RS > 4u) o1 = ms_zd4(ix + 4u, go >> 4, own);
            if (SP_RS > 8u) { o2 = ms_zd4(ix + 8u, go >> 8, own); o3 = ms_zd4(ix + 12u, go >> 12, own); }
            go &= cmp4(f, z0, o0) | cmp4(f, z1, o1) << 4 | cmp4(f, z2, o2) << 8 | cmp4(f, z3, o3) << 12;
        }
        if (cw && rd)                                   // then a colour the stored one goes into,
            for (uint mm = go; mm != 0u; mm &= mm - 1u) {
                uint s = ix + uint(findLSB(mm));
                uvec2 q = smp[s].xy;
                uvec4 o = tag && (q.x & MS_NEW) == 0u ? bk : ms_col(uvec4(q.x & ~MS_NEW, q.y, 0u, 0u));
                uvec4 v = ms_keep(put_px(op_px(px, o, ew, bm, k), o, cmon, cm), m8);
                smp[s].xy = ms_pack(v) | uvec2(MS_NEW, 0u);
            }
        if (zw) {                                       // the depths
            ms_zput4(ix, go, z0);
            if (SP_RS > 4u) ms_zput4(ix + 4u, go >> 4, z1);
            if (SP_RS > 8u) {
                ms_zput4(ix + 8u, go >> 8, z2);
                ms_zput4(ix + 12u, go >> 12, z3);
            }
        }
        if (cw && !rd)                                  // and any other colour
            for (uint mm = go; mm != 0u; mm &= mm - 1u) smp[ix + uint(findLSB(mm))].xy = mv;
    } else {
        uvec4 zs = imageLoad(fb, p + ivec2(BAND_ZS * W, 0));
        uvec4 zs0 = zs;
        bool ok = pass && ((ew & 0x400u) == 0u || zs.a == ((ew >> 24) & 63u));
        if (ok && !msr) {                                   // the tests (frag.glsl zs_test): the stencil,
            uint st = zs.b;                                 // then the depth
            int zd = int(zs.r | (zs.g << 16));
            ok = zs_test(sm, zm, srefw, z, st, zd);
            zs.rgb = uvec3(uint(zd) & 0xffffu, uint(zd) >> 16, st);
        }
        if (zs != zs0)
            imageStore(fb, p + ivec2(BAND_ZS * W, 0), zs);
        if (ok && eb != 3u && !msr) {
            if ((flags & GL_F_PLANE) != 0u) {               // a plane draw (frag.glsl plane_write): the
                ivec2 q = p + ivec2(BAND_PW * W, 0);        // index into the planes [7] bits 18:17 name,
                uint pk = (flags >> 17) & 3u, pm = (flags >> 19) & 0xffu;   // under the mask in bits 26:19
                imageStore(fb, q, plane_write(imageLoad(fb, q), pk, pm, c.r & 0xffu, ew));
            } else {                                        // the colour and its alpha, over the operations'
                uvec4 o = rd ? imageLoad(fb, po) : uvec4(0u);   // pixel (read back only for rd), into each
                px = op_px(px, o, ew, bm, k);               // buffer under the mask with its own
                if (buf0(eb)) imageStore(fb, p, put_px(px, cmon && po != p ? imageLoad(fb, p) : o, cmon, cm));
                if (buf1(eb)) imageStore(fb, p1, put_px(px, cmon && po == p ? imageLoad(fb, p1) : o, cmon, cm));
                if ((ew & 0x10000u) != 0u) {                // (a multisampled context's pixel written
                    ivec2 pq = p + ivec2(BAND_PW * W, 0);   // single-sampled: tagged, its samples the
                    uvec4 pw = imageLoad(fb, pq);           // buffer's at the next multisampled fragment;
                    if ((pw.a & 1u) != 0u) { pw.a &= ~1u; imageStore(fb, pq, pw); }   // raster.comp put)
                }
            }
        }
        if (ok && msr) {                                    // multisampled (raster.comp frag): each
            uint pss = 0u;                                  // covered sample's tests (frag.glsl zs_test) on
            for (uint s = 0u; s < msn; s++) {               // its own stencil and depth, the depth the plane
                if (((msk >> s) & 1u) == 0u) continue;      // at its place, i / 8 and j / 8 of a pixel
                uint ix = at * SP_MSS + s;                  // from the middle (ms_pos), in float
                uvec4 q = smp[ix], q0 = q;
                int zi = 0;
                if ((zm & 1u) != 0u) {
                    ivec2 ij = ms_pos(mb + GL_MB_POS, s);
                    float zq = floor(zb + zdx * float(ij.x) / 8.0 + zdy * float(ij.y) / 8.0);
                    zi = int(clamp(zq, -2147483648.0, 2147483520.0));
                }
                uint st = q.w & 0xffu;
                int zd = int(q.z);
                if (zs_test(sm, zm, srefw, zi, st, zd)) pss |= 1u << s;
                q.zw = uvec2(uint(zd), st);
                if (q != q0) smp[ix] = q;
            }
            if (eb != 3u && pss != 0u) {                    // the colour into each sample that passed
                ivec2 pq = p + ivec2(BAND_PW * W, 0);
                uvec4 pw = imageLoad(fb, pq);
                if ((pw.a & 1u) == 0u) {                    // (tagged: the samples the buffer's colour
                    uvec2 g = ms_pack(imageLoad(fb, po));   // first, the pixel untagged)
                    for (uint s = 0u; s < msn; s++) smp[at * SP_MSS + s].xy = g;
                    pw.a |= 1u;
                    imageStore(fb, pq, pw);
                }
                uvec4 sum = uvec4(0u);
                for (uint s = 0u; s < msn; s++) {
                    uint ix = at * SP_MSS + s;
                    uvec4 sc = ms_col(smp[ix]);
                    if (((pss >> s) & 1u) != 0u) {          // (frag.glsl ms_keep: RGB 8/8/8 keeps 8
                        uvec4 v = ms_keep(put_px(op_px(px, sc, ew, bm, k), sc, cmon, cm), m8);   // bits)
                        smp[ix].xy = ms_pack(v);
                        sc = v;
                    }
                    sum += ms_term(sc, m8);
                }
                uvec4 rp = ms_resolve(sum, msn, m8);        // (the resolve, truncated)
                if (buf0(eb)) imageStore(fb, p, rp);
                if (buf1(eb)) imageStore(fb, p1, rp);
            }
        }
    }
    endInvocationInterlockARB();
}
