// gl.vert - venice HLE's GL draws (gfx.inc DRAW_GL; vk.asm gl_run), the vertex stage: a GL
// record's vertex, read from the draw buffer by its index (no vertex buffers), through the record's
// matrix, lit when the record says so.  The record's words are gfx.inc's: [4] the stride, [5] the
// vertices' first word, [6] the matrix's (16 floats, column-major), all from the record's own
// first word, which the push constant gives; [7] bit 0 RGB, bit 1 the 1/16-pixel vertex grid,
// bit 5 lit, bit 6 two-sided, bit 7 textured, bit 16 lighting places after the vertices (4 words
// a vertex: where it's lit); [12..15] the viewport (raster x, y, w, h); [25] the
// lighting block's first word, [26] its lights.  A vertex: x, y, z, w (object coordinates), R, G,
// B, A in 0..1 (or the colour index in R), the normal (3 words, then 1.0 when the vertex is unlit
// under lighting: an RGB colour after the last normal under lmcolor COLOR), the texture
// coordinate in level 0's texels (2, and two unused: gl.frag filters).  An RGB colour goes to
// gl.frag as 12-bit integers, the GEs' (docs/re/hle-irisgl.md "The colour commands": a flat
// triangle stores floor(c x 4095 + 1/2048), c x 4095 a float32 product; 0.99999994 -> 4095).
//
// x and y aren't clipped to the viewport on the RE (hle-irisgl.md "u.hi 2E"): only the scissor
// bounds them.  So the shader maps NDC to raster pixels itself, the RE's way (x = vx + (ndc + 1)
// vw / 2), puts the vertex on the RE's grid (subpixel(1): the middle of its 1/16-pixel cell: snap),
// and hands Vulkan clip coordinates over the whole screen (vk.asm's viewport
// is the screen), w kept so the texture coordinates stay perspective-correct.  The colours go
// across a primitive linearly in screen space (noperspective), as the RE's raster takes a
// triangle's colour slopes from the GEs (INFERRED: with perspective correction bt2's floor and
// ideas1's tubes differ from the JIT's in bands across each triangle; without, bt2's pixels within
// 4 / 4095 of the JIT's go from 440,088 to 541,049 and ideas1's differing ones from 88,462 to
// 69,660).  z is GL's clip z (-w to w), moved to Vulkan's (0 to w) as (z + w) / 2: the clip in z is
// the RE's.  The framebuffer is the screen turned half a turn (main: nothing presents it, it has
// no attachments): its pixel (x, y) is raster pixel (W - 1 - x, H - 1 - y).
//
// Lighting (hle-irisgl.md "The equation"), in eye space: the block holds the modelview (16), the
// normal matrix's columns (3 x 4), 1 to renormalise the normal (else the CPU took the matrix's
// uniform scale out), lmcolor's mode, the lighting model (ambient 3, local viewer, two-sided, k0,
// k1, k2), the front material and the back one (18 each, lmdef's order: emission 3, ambient 3,
// diffuse 3, alpha, specular 3, -, shininess, indexes 3), then each bound light (GL_LB_LIGHT, 24:
// ambient 3, diffuse colour 3, position 4 in eye space, spot exponent, cos of the spread (below -1:
// no spot), spot direction 3 in eye space, specular colour 3, attenuation k0, k1, k2, light_at's
// product 3: IRIS GL's lights have the colour and the model's attenuation there, hlegl.asm
// light_block). c = emission + ambient ambient_model + sum of (ambient ambient_light + att spot
// (diffuse colour max(N.L, 0) + specular specular_light (N.H)^shininess where N.L > 0 and N.H >=
// 0)), each channel clamped (the light's ambient outside att and spot in IRIS GL; OpenGL's:
// light_at).  Both exponents are the GEs' integers, 0..128: IRIS GL's truncated, OpenGL's rounded
// (hle-irisgl.md "The GEs' powers", CONFIRMED from ge.u's code; chess's SHININESS 0.2 is 0, and the
// GEs light its board with no specular: rec10).  IRIS GL's shininess 0 has no specular term,
// OpenGL's (lmcolor's word bit 8) a full one; a spot exponent of 0 with a cutoff of 180 (-2 here)
// is no spot, any other exponent there cos^n.  Only a positional light (w != 0) is attenuated or a
// spot: GE_LIGHT clears both for a direction, whatever its spot (GL spots directions too).  The
// powers are pow, GL's.  The GEs' are tables within 0.02 of it (docs/re/hle-irisgl.md "The GEs'
// powers"): Ty kept pow (2026-11-28, docs/re-hle.md "The GEs' powers").  Two-sided: the back
// material with the normal turned round, for gl.frag to take on clockwise triangles; under
// glFrontFace(GL_CW) the front's is theirs (GL_LB_LMC bit 31).
//
// What is drawn (the record's [3], GL_KIND: gfx.inc): triangles (0) three vertices each, smooth
// ones (7: polysmooth, POLYGON_SMOOTH) grown (smooth_tri), gl.frag counting the RE's samples from
// pta / ptb; points (2) the device's.  The rest are clipped here, as GL clips them, and drawn by
// six vertices each, two triangles (main): a line as the RE's band (9: band), smooth (5:
// smooth_line), or multisampled, its true rectangle (11: ms_line); a point as the RE's square,
// smooth (6: smooth_point) or multisampled (12: ms_point).  gl.frag takes the coverage by the
// distance from msa, or tests the samples against msa / msb, a round point's ([7] GL_F_RPT:
// msshape) from the round point block's table by pta.  Under polygon mode LINE and POINT the record
// has the triangles (GL_K_POLY with one of those kinds), and their outlines' pieces are the lines,
// or begin at the points (piece).
//
// Multisampled records ([7] bit 29, gfx.inc's multisample block; docs/re-hle.md "Multisampling"):
// triangles as they are in a pipeline of several samples a pixel (SP_RS: the device finds the
// RE's samples in them), in another grown as smooth triangles', gl.frag testing the
// samples' places against pta / ptb; the lines' rectangles and the points' squares grown in both.
//
// The record's kind and flags are read through specialization constants: gl.frag's header.
#version 450
#extension GL_EXT_shader_explicit_arithmetic_types_int64 : require
#extension GL_GOOGLE_include_directive : require

layout(std430, binding = 1) readonly buffer Draw { uint d[]; };
layout(push_constant) uniform PC { uint base; } pc;

layout(location = 0) noperspective out vec4 col;
layout(location = 1) noperspective out vec4 colb;
layout(location = 3) out float fz;                  // (fog: the eye z, from the fog block's row)
layout(location = 2) out vec4 tc;                   // (texels: (u, v, 0, q), or a shadow texture's
                                                    // (u, v, r, q); interpolated in perspective)
layout(location = 4) out vec4 cda;                  // (the clip planes' distances: 0-3, 4-5;
layout(location = 5) out vec2 cdb;                  // gl.frag keeps a pixel where each is >= 0)
layout(location = 9) flat out vec3 lsd;             // (line stipple, [7] bit 14: a pixel's count is
                                                    // dot(lsd, (x, y, 1)): ls_d; 0 for the rest)
layout(location = 7) flat out ivec4 pta;            // (a smooth or multisampled triangle's vertices
layout(location = 8) flat out ivec4 ptb;            // in 1/1024 pixels, (x0, y0, x1, y1) and (x2, y2,
                                                    // its winding: 1 counter-clockwise, -1 clockwise,
                                                    // 0 drawn plain), for gl.frag's count: smooth_tri;
                                                    // a round point's footprint in pta, its lower
                                                    // left raster pixel, D and the place: ms_point;
                                                    // 0 for the rest)
layout(location = 10) flat out vec4 msa;            // (a multisampled line's ends (A, B) or point's
layout(location = 11) flat out vec2 msb;            // centre (twice), in raster pixels, and in msb.x
                                                    // half its width or side: ms_line, ms_point; a
                                                    // smooth line's ends or point's centre in msa; in
                                                    // msb.y a polygon mode LINE's or POINT's polygon
                                                    // offset: pm_offset; 0 for the rest)

#include "layout.glsl"
#define W float(FB_W)                               // the frame buffer image's size (a band's)
#define H float(FB_H)
// The vertex grid's margins, in pixels.  A window coordinate up to 1/2048 pixel past a line of IRIS GL's
// grid goes to the cell below it, one within 3/2048 below a line of OpenGL's to the cell above
// (CONFIRMED by injection, read from the planes and edges venice JIT's GEs send: OpenGL's 2026-12-06 in
// GLperf's detail state, gt6 172:522, whose 1:1 triangles have 18 of their 720 vertex coordinates
// there, and the texture slopes they give decide magnification: docs/re-raster.md "Sharpen and
// detail"; both 2026-12-31, lines and triangles, subpixel on and off).  So a coordinate that lies on
// a line but for a rounding, as whole ones under ortho2 do, takes the same cell however it is rounded
const float GL_MARGIN = 3.0 / 2048.0;
const float IRIS_MARGIN = -1.0 / 2048.0;
const float HAIR = 1.0 / 256.0;                     // subpixel(FALSE) triangles' vertices: this far
                                                    // below and left of the centre (snap)
const float GE_HAIR = 1.0 / 1024.0;                 // the GEs' own hair, for the places gl.frag tests
                                                    // (ge_place; the edges of SGI's ppep)

float f(uint w) { return uintBitsToFloat(d[w]); }
// The record's block whose flag is f (layout.glsl blk_off, the blocks' order): its first word
uint blk(uint flags, uint f) { uint h = pc.base; return h + d[h + GL_BLOCKS] + blk_off(flags, f); }
// The GEs' texture coordinates (INFERRED 2026-12-06 by injection into GLperf's detail state, the
// planes venice JIT's GEs send: docs/re-raster.md "Sharpen and detail"): where the texture repeats
// in s (t), each primitive's s (t) is moved by whole textures, s - floor(m) + 1, m the least of its
// vertices' (a triangle's three, a line's two, a point's own; a quad's or a polygon's triangles
// each their own, split as hle-opengl.md has it); a clamped coordinate is left as it is.  The
// texture repeats, so only the detail texture sees the move (its coordinates are level 0's << (4 -
// its level), wrapping at 256 texels: a W << (4 - level) short of 256 shows it): the move in
// level-0 texels for the primitive of the n vertices from `first`, (0, 0) but for a detail draw.
// Polygon mode's edges and corners take their triangle's three (GUESS: the GEs may draw them as
// lines); a projected texture's s / q (GUESS)
vec2 ge_toff(uint flags, uint first, uint n)
{
    uint h = pc.base;
    if ((flags & (GL_F_XMAG | GL_F_TEX)) != (GL_F_XMAG | GL_F_TEX))   // (textured, a sharpen and
        return vec2(0.0);                                              // detail block)
    uint t = blk(flags, GL_F_TEX), ty = d[t + GL_TB_TYPE], dims = d[t + GL_TB_DIMS];
    if ((d[t + GL_TB_FILTER] & 0x18u) != 0x10u || (ty & 0xeffu) == 0x400u || (ty & 0xf00u) == 0x200u) return vec2(0.0);
    vec2 m = vec2(3.4e38);
    for (uint j = 0u; j < n; j++) {
        uint v = h + d[h + GL_VTX] + (first + j) * d[h + GL_STRIDE];
        float q = f(v + GL_V_TEX + 3u);
        m = min(m, vec2(f(v + GL_V_TEX), f(v + GL_V_TEX + 1u)) / (q != 0.0 ? q : 1.0));
    }
    vec2 wh = vec2(float(1u << (dims & 15u)), float(1u << ((dims >> 4) & 15u)));
    vec2 o = (1.0 - floor(m / wh)) * wh;
    return vec2((dims & 0x200u) != 0u ? 0.0 : o.x, (dims & 0x400u) != 0u ? 0.0 : o.y);
}
vec3 v3(uint w) { return vec3(f(w), f(w + 1u), f(w + 2u)); }
mat4 m4(uint w)                                     // (16 floats, column-major)
{
    return mat4(f(w), f(w + 1u), f(w + 2u), f(w + 3u), f(w + 4u), f(w + 5u), f(w + 6u), f(w + 7u),
                f(w + 8u), f(w + 9u), f(w + 10u), f(w + 11u), f(w + 12u), f(w + 13u), f(w + 14u), f(w + 15u));
}

// a specular or spot exponent as the GEs take it: IRIS GL's truncated, OpenGL's rounded, 0..128
float gexp(float x, bool ogl) { return clamp(trunc(ogl ? x + 0.5 : x), 0.0, 128.0); }

// x0(n): where the GEs' specular table for exponent n starts, the cosine whose nth power is 0.002:
// 0.002^(1/n) (ge.u's table at 0xFFEFC258 is this to 6 decimals, within 5e-7 for 1-128: CONFIRMED),
// OpenGL's and a spot's 0 for n 0
float spec_x0(float n) { return n > 0.0 ? exp2(log2(0.002) / n) : 0.0; }

// entry j of the specular table for exponent n: 0 at x0, 255 at the cosine 1
float spec_at(float n, float j)
{
    float x0 = spec_x0(n);
    return pow(max(x0 + j * (1.0 - x0) / 255.0, 1e-20), n);
}

// A normal longer than 1 (a scaled object's, without GL_NORMALIZE) can take the cosine c = N.H past
// 1, and the GEs' lookup (lit_ci's "spec") past the 256 entries of its table, to entry j > 255, into
// what their memory holds behind it: the back's table behind the front's, behind that the spots' (0
// here, as before the first spot).  The one-light path (bit 30: hlegl.asm light_block) takes its
// entry from a float's bits: at half speed from 256 on (CONFIRMED by injection into IRIX 5.3's and
// 6.5.22's contexts, in colour-index mode too; there a back material builds no table of its own
// behind the front's: an older one of the front's or none, OPEN)
float spec_past(uint b, uint mo, float j, bool ogl)
{
    j = floor((d[b + GL_LB_LMC] & 0x40000000u) != 0u ? (j - 256.0) * 0.5 : j - 255.5);
    if (j < 0.0) return 1.0;
    float n = gexp(f(b + GL_LB_BACK + GL_MT_SHINE), ogl);
    return j > 255.0 || mo != GL_LB_FRONT || (d[b + GL_LB_LMC] & 0x20000000u) == 0u || (n == 0.0 && !ogl) ? 0.0 : spec_at(n, j);
}

// Light l's direction from the eye-space vertex e (L, of unit length) -> its attenuation times its
// spot factor.  Only a positional light (w != 0) is attenuated or a spot: GE_LIGHT's sub_FFEA2308
// clears both flags at w 0, and its spot set-up, sub_FFEA1370, sets the spot's for local lights
// only (hle-opengl.md "The equation"); a cutoff of 180 with an exponent is a spot.  The GEs look a
// spot's factor up between 32 entries from x0, the cone's edge or where the power falls to 0.002,
// to 1, and give 0 below x0.
// cor: OpenGL's correction of the light's ambient, in parts of its product with the material's
// (lit).  The GEs add every light's ambient whole and take (1 - factor) back where it is attenuated
// or a spot; but instead of the 1 the register holds a spot's place between its two entries, or, for
// a light that is no spot, the opposite of its spot direction's y (ge.u's 0xFFE6A764, 0xFFE6A854 and
// 0xFFE6A880, IRIX 5.3's, 6.2's and 6.5.22's: CONFIRMED from the code and by random lights)
float light_at(uint l, vec3 e, bool ogl, out vec3 L, out float cor)
{
    vec4 pos = vec4(v3(l + GL_LT_POS), f(l + GL_LT_POS + 3u));
    L = normalize(pos.xyz);
    cor = 0.0;
    if (pos.w == 0.0) return 1.0;
    vec3 dv = pos.xyz / pos.w - e, k = v3(l + GL_LT_ATT), sd = v3(l + GL_LT_SPOTD);
    float dist = length(dv), as = 1.0 / max(k.x + k.y * dist + k.z * dist * dist, 1e-20);
    L = dist > 0.0 ? dv / dist : vec3(0.0, 0.0, 1.0);
    float se = gexp(f(l + GL_LT_SPOTE), ogl), co = f(l + GL_LT_SPOTC), u = -sd.y;
    bool spot = co >= -1.0 || se > 0.0;
    if (spot) {                                         // the cosine to its direction
        float ca = dot(sd, -L), x0 = min(max(co, spec_x0(se)), 0.9999);
        as *= ca < x0 ? 0.0 : se > 0.0 ? pow(ca, se) : 1.0;
        u = ca < x0 ? 1.0 : fract((ca - x0) / (1.0 - x0) * 0.9999 * 31.0);
    }
    if (spot || k != vec3(1.0, 0.0, 0.0)) cor = as - u;
    return as;
}

vec4 lit(uint b, uint nl, vec3 e, vec3 n, vec4 vc, uint mo)
{
    // the lmcolor word (hlegl.asm light_block): the mode (bits 7:0), OpenGL's rules (bit 8), the
    // faces the mode applies to (bit 9 the front material at word 38, bit 10 the back at 56), the
    // lights' ambient products made of the vertex's colour (bit 11: below); bits 28 / 29 OpenGL's
    // front's / back's specular table built (by u.hi 37 in RGB mode or a GL_SHININESS: hlegl.asm
    // hgl_colormode), else no specular term; bit 30 the one-light path (spec_past)
    uint lw = d[b + GL_LB_LMC];
    bool ogl = (lw & 0x100u) != 0u;
    uint lmc = (lw & (mo == GL_LB_FRONT ? 0x200u : 0x400u)) != 0u ? lw & 0xffu : 0u;
    vec3 em = v3(b + mo + GL_MT_EM), am = v3(b + mo + GL_MT_AM), df = v3(b + mo + GL_MT_DF), sp = v3(b + mo + GL_MT_SP);
    float alpha = f(b + mo + GL_MT_ALPHA), sh = gexp(f(b + mo + GL_MT_SHINE), ogl);
    bool tab = ogl ? (lw & (mo == GL_LB_FRONT ? 0x10000000u : 0x20000000u)) != 0u : sh > 0.0;
    if (lmc == 1u) em = vc.rgb;                         // lmcolor: the colour replaces one
    else if (lmc == 2u) am = vc.rgb;
    else if (lmc == 3u) { df = vc.rgb; alpha = vc.a; }
    else if (lmc == 4u) sp = vc.rgb;
    else if (lmc == 5u) { am = vc.rgb; df = vc.rgb; alpha = vc.a; }
    vec3 c = em + am * v3(b + GL_LB_AMB);
    vec3 V = f(b + GL_LB_LOCAL) != 0.0 ? normalize(-e) : vec3(0.0, 0.0, 1.0);
    for (uint i = 0u; i < nl; i++) {
        uint l = b + GL_LB_BASE + GL_LB_LIGHT * i;
        vec3 L;
        float cor, as = light_at(l, e, ogl, L, cor);
        float nd = dot(n, L);
        vec3 la = am * v3(l + GL_LT_AMB), lc = v3(l + GL_LT_DIFF), ls = v3(l + GL_LT_SPEC);
        vec3 t = df * lc * max(nd, 0.0);
        if (tab && nd > 0.0) {                          // (OpenGL's shininess 0: all of it)
            float nh = dot(n, normalize(L + V)), x0 = spec_x0(sh);
            if (nh >= 0.0) t += sp * ls * (nh > 1.0 ? spec_past(b, mo, (nh - x0) * 255.0 / (1.0 - x0), ogl) : pow(max(nh, 1e-20), sh));
        }
        c += la + as * t;
        // the product: as last made (hlegl.asm lt_sum); under COLOR_MATERIAL's ambient the vertex's
        // own (bit 11) or 0.  The back face's sum is never corrected, the front's in one-sided
        // lighting only on the lit side
        if (ogl && mo == GL_LB_FRONT && (nd >= 0.0 || f(b + GL_LB_LOCAL + 1u) != 0.0)) {
            if ((lw & 0x800u) == 0u) la = lmc == 2u || lmc == 5u ? vec3(0.0) : v3(l + GL_LT_PROD);
            c += cor * la;
        }
    }
    return vec4(clamp(c, 0.0, 1.0), clamp(alpha, 0.0, 1.0));
}

// OpenGL's colour-index weight of a light's colour, as ge.u's OpenGL light set-up makes it
// (0xFFE9D7A8: (0.30 R + 0.59 G) + 0.11 B, float32 products and sums in that order)
float lum(vec3 c)
{
    precise float r = c.r * 0.30, g = c.g * 0.59, b = c.b * 0.11;
    precise float s = g + r;
    return b + s;
}

// Colour-index lighting (IRIS GL's COLORINDEXES; OpenGL's GL_COLOR_INDEXES) as the GEs light in
// colour-index mode (IRIX 6.2's 1998 ge.u, docs/re/hle-irisgl.md "Colour-index lighting"):
// GE_CI_MATERIAL puts the material's three words, a, d - a and s - a, into the RGB lighting's
// slots, and IRIS GL's GE_LIGHT makes every light's ambient, colour and specular 1.0 in
// colour-index mode (OpenGL's light set-up its diffuse and specular lum(); CONFIRMED from its code).
// Each light l gives D_l = att spot max(N.L, 0) d_l and, where N.L > 0, T_l, the specular table's
// value (below), and S_l = att spot T_l s_l; the lighting leaves R = a + sum S_l (s - a),
// G = sum D_l (d - a), B = sum S_l, and the colour-index output makes the index from them
// (CONFIRMED from the code, R and G read in the reference model at 0xFFE6BF20):
// - the one-light path (one light bound, at infinity; sub_FFE9A7C0): 0xFFE6AA70, R + G (1 - B),
//   GL's a + D (1 - S) (d - a) + S (s - a) but not held to s (probes cl1, cl2: up to 56 with s 30);
// - the rest, IRIS GL's: GL's (1 - S) light by light, each light taking D_l T_l (d - a) from R
//   (0xFFE6B410, under the flags word's 0x02000000, which an IRIS GL context has in colour-index
//   mode: all of probe cl3's lookups take it, none of gt5's RGB lighting), and 0xFFE6BED8 holds
//   R + G to s: a + sum (D_l (1 - T_l) (d - a) + S_l (s - a)) at most s (CONFIRMED: the reference
//   model's R and G at cl3's 1,056 vertices, local lights, attenuation and a spot among them,
//   within float rounding);
// - the rest, OpenGL's: 0xFFE6BFA0, R + G (1 - B) at most s, and s where B is past 1.0 ([0x3544]).
// No ambient term: a alone where N.L <= 0, whatever the model's and the lights' ambient (venice
// JIT, igl's ci_light: 32 there under the model's 0.2 and the light's 1.0; INFERRED).  No local
// viewer and no two-sided lighting: the light model's set-up, sub_FFE9DC80, clears both in
// colour-index mode (CONFIRMED from its code).
//
// spec: the GEs look the cosine c = N.H up in a 256-entry table of the material's exponent n, entry
// j = (x0 + j (1 - x0) / 255)^n, 255 = 1.0, at j = (c - x0) M, M = 255 / (1 - x0), none below 0
// (the one-light path's 0xFFE6A160 floors j and gives 0 below; CONFIRMED from its code; the rest's
// 0xFFE6B1C0 rounds it, pfix, and gives 0 where c < x0, with the material's own x0 and M:
// CONFIRMED, cl3's 1,170 lookups in the reference model).  The HLE takes the power itself (pow, the
// RGB lighting's rule: Ty, 2026-11-28).  IRIS GL's one-light path (one light bound, at infinity)
// takes x0 and M from where its scale was last made: at GE_LIGHT, GE_UNBIND_LIGHT and GE_LMODEL
// (u.hi 34, 35, 36), or an RGB material, never a colour-index material (sub_FFE9C380 and
// sub_FFE9B828; the table itself is the material's own, built again at each one but for exponent 0,
// which keeps the last and scales by 1.01 and 500, above every cosine of a unit normal:
// sub_FFE9A370).  So a colour-index material sent after the light keeps the exponent the
// light found: hlegl.asm keeps both (the lighting block's word 29, bits 19:12 the table's, 27:20
// the scale's), and j = (c - x0') M' reads the table's power (probe cl2; CONFIRMED by the JIT's
// images).  OpenGL's material makes the scale again only on the one-light path (sub_FFEDADC8 calls
// sub_FFE9B828 under the context's 0x6BE0 & 4; elsewhere the scale stays as last made: OPEN, the
// HLE takes the material's own).  OpenGL's table is built by a GL_SHININESS and by u.hi 37 in RGB
// mode, not in colour-index mode, so a new context lit in colour-index mode without one has none,
// no specular term (ogl's ci_light; CONFIRMED in the reference model: hlegl.asm hgl_colormode; bits
// 28 and 29 of word 29).
float lit_ci(uint b, uint nl, vec3 e, vec3 n, bool ogl)
{
    const uint mo = GL_LB_FRONT;
    float a = f(b + mo + GL_MT_IDX), da = f(b + mo + GL_MT_IDX + 1u), sa = f(b + mo + GL_MT_IDX + 2u);
    if (ogl) { da -= a; sa -= a; }                      // (OpenGL's words: the indexes, hgl_glmat)
    float sh = gexp(f(b + mo + GL_MT_SHINE), ogl);
    uint lw = d[b + GL_LB_LMC];
    bool one = (lw & 0x40000000u) != 0u;                // (the one-light path)
    float tn = float((lw >> 12u) & 0xffu);              // (IRIS GL: the table's exponent and the
    float sn = (!ogl && one) ? float((lw >> 20u) & 0xffu) : sh;
    float x0 = spec_x0(sn), M = 255.0 / (1.0 - x0);     // scale's)
    if (sn == 0.0 && !ogl) { x0 = 1.01; M = 500.0; }
    bool tab = ogl ? (lw & 0x10000000u) != 0u : tn > 0.0;   // (OpenGL: none before it is built)
    float dl = 0.0, sl = 0.0, il = 0.0;
    for (uint i = 0u; i < nl; i++) {
        uint l = b + GL_LB_BASE + GL_LB_LIGHT * i;
        vec3 L;
        float cor, as = light_at(l, e, ogl, L, cor);
        float nd = dot(n, L), dn = as * max(nd, 0.0), t = 0.0;
        dl += dn * (ogl ? lum(v3(l + GL_LT_DIFF)) : 1.0);
        if (tab && nd > 0.0) {
            float c = dot(n, normalize(L + vec3(0.0, 0.0, 1.0))), j = (c - x0) * M;
            if (j >= 0.0)
                t = j > 255.0 ? spec_past(b, mo, j, ogl) : ogl ? pow(max(c, 1e-20), sh) : spec_at(tn, j);
            sl += as * (ogl ? lum(v3(l + GL_LT_SPEC)) : 1.0) * t;
        }
        il += dn * (1.0 - t);                           // (IRIS GL: each light's own 1 - T)
    }
    if (!ogl) {                                         // (IRIS GL: one light at infinity is
        float r = a + il * da + sl * sa;                // the same sum, not held to s)
        return one ? r : min(r, a + sa);
    }
    if (one)                                            // (one light at infinity: S at most 1)
        return a + dl * (1.0 - sl) * da + sl * sa;
    sl = min(sl, 1.0);
    return min(a + dl * (1.0 - sl) * da + sl * sa, a + sa);
}

// What a vertex gives the rasterizer: its position (Vulkan's clip coordinates, before the RE's
// vertex grid: snap) and the varyings; cxy GL's clip x and y, which snap's window coordinates come from
struct V { vec4 pos; vec4 col; vec4 colb; float fz; vec4 tc; vec4 cda; vec2 cdb; vec2 cxy; };

// the record's vertex vi
V vtx(uint vi)
{
    V o;
    uint h = pc.base;
    uint v = h + d[h + GL_VTX] + vi * d[h + GL_STRIDE];
    uint m = h + d[h + GL_MAT];
    uint flags = d[h + GL_FLAGS] & SP_FLAGS;
    mat4 mx = m4(m);
    vec4 ov = vec4(f(v + GL_V_POS), f(v + GL_V_POS + 1u), f(v + GL_V_POS + 2u), f(v + GL_V_POS + 3u));
    vec4 c = mx * ov;
    vec4 vp = vec4(f(h + GL_VIEW), f(h + GL_VIEW + 1u), f(h + GL_VIEW + 2u), f(h + GL_VIEW + 3u));
    // the screen's NDC as a linear function of the clip coordinates: x' = x vw / W + w ((2 vx +
    // vw) / W - 1), and so for y
    vec2 xy = c.xy * (vp.zw / vec2(W, H)) + c.w * ((2.0 * vp.xy + vp.zw) / vec2(W, H) - 1.0);
    // GL's clip volume onto Vulkan's (z from [-w, w] to [0, w]).  A vertex on the near plane (z =
    // -w) is inside: the reference model draws a polygon there, its depth the near value; lines
    // and points are depth tested and written as polygons are, which the JIT's raster doesn't do
    // (re-raster.md "Missing": shad's map borders, lines at z = -w, keep its clear depth there)
    float zv = (c.z + c.w) * 0.5;
    o.pos = vec4(xy, zv, c.w);
    o.cxy = c.xy;
    o.fz = 0.0;
    if ((flags & GL_F_FOG) != 0u) {                     // fog: the block after the others (gfx.inc)
        uint gb = blk(flags, GL_F_FOG);
        o.fz = dot(vec4(f(gb + GL_GB_ZROW), f(gb + GL_GB_ZROW + 1u), f(gb + GL_GB_ZROW + 2u),
                        f(gb + GL_GB_ZROW + 3u)), ov);
    }
    vec4 col = vec4(f(v + GL_V_COL), f(v + GL_V_COL + 1u), f(v + GL_V_COL + 2u), f(v + GL_V_COL + 3u));
    vec4 colb = col;
    if ((flags & GL_F_LIT) != 0u && (uint(f(v + GL_V_LIT)) & 1u) == 0u) {   // (word 11 1.0: the vertex unlit,
        // its colour as it is: hle-irisgl.md "Which vertices are lit"; plus 2 x polygon mode's hidden
        // edges and corners on a triangle's first vertex: main)
        uint b = h + d[h + GL_LBLOCK], nl = min(d[h + GL_LIGHTS], 8u);
        mat4 mv = m4(b + GL_LB_MV);
        vec4 lv = ov;                                   // where it's lit: its own place, or a
        if ((flags & GL_F_LPOS) != 0u) {                // flat-shaded vertex's provoking vertex's
            uint lp = h + d[h + GL_VTX] + d[h + GL_VERTS] * d[h + GL_STRIDE] + 4u * vi;   // ([7] bit 16: the places
            lv = vec4(f(lp), f(lp + 1u), f(lp + 2u), f(lp + 3u));       // after the vertices; the
        }                                               // GEs light a flat primitive once, there)
        vec4 ev = mv * lv;
        vec3 e = ev.xyz / (ev.w != 0.0 ? ev.w : 1.0);
        vec3 n = mat3(v3(b + GL_LB_NM), v3(b + GL_LB_NM + 4u), v3(b + GL_LB_NM + 8u)) * v3(v + GL_V_NRM);
        if (f(b + GL_LB_RENORM) != 0.0 && dot(n, n) > 0.0) n = normalize(n);
        bool ogl = (d[b + GL_LB_LMC] & 0x100u) != 0u;
        if ((flags & GL_F_RGB) == 0u) {                 // colour-index mode: the index in R, both
            col.r = lit_ci(b, nl, e, n, ogl);           // faces' (never two-sided: lit_ci)
            colb.r = col.r;
        } else {
            vec4 vc = ogl ? col : clamp(col, 0.0, 1.0); // (OpenGL's COLOR_MATERIAL takes it
            uint faces = (flags & GL_F_TWOSIDE) != 0u ? 2u : 1u;               // unclamped: hle-opengl.md)
            for (uint fc = 0u; fc < faces; fc++) {      // (the front face's, then the back's)
                colb = lit(b, nl, e, fc == 0u ? n : -n, vc, fc == 0u ? GL_LB_FRONT : GL_LB_BACK);
                if (fc == 0u) col = colb;
            }
            if (faces == 2u && (d[b + GL_LB_LMC] & 0x80000000u) != 0u) {   // glFrontFace(GL_CW): col a
                vec4 x = col; col = colb; colb = x;     // counter-clockwise triangle's, so the back's (CONFIRMED by
            }                                           // injection 2027-01-01, IRIX 6.2)
        }
    }
    if ((flags & GL_F_RGB) != 0u) {   // the GEs' 12-bit channel: c x 4095 rounded to their 10 fraction bits,
        // ties up, the raster taking the integer part ("precise": the product rounded before the add,
        // as the GE's float32 one is, not fused)
        precise vec4 a = floor(clamp(col, 0.0, 1.0) * 4095.0 + 1.0 / 2048.0);
        precise vec4 b = floor(clamp(colb, 0.0, 1.0) * 4095.0 + 1.0 / 2048.0);
        col = a;
        colb = b;
    }
    if ((flags & (GL_F_FOG | GL_F_RGB)) == GL_F_FOG) {  // OpenGL's colour-index fog (the fog block,
        // [7] the fog index): GL's i + (1 - f) i_fog at each vertex, the raster interpolating the
        // index (raster.c fogs RGB pixels alone, so venice JIT's fogged indexes are the GEs'
        // vertices': INFERRED), f GL's of the eye distance d = -z, signed: ogl's ci_fog, its
        // vertices at eye z 0.9 and -0.9 under an identity projection, ramps 23 -> 77 as venice
        // JIT does (INFERRED: the GEs' own f, a table entry or GL's, not read)
        uint gb = blk(flags, GL_F_FOG);
        uint fm = d[gb + GL_GB_MODE];
        float fd = f(gb + GL_GB_DENS), fs = f(gb + GL_GB_START), fe = f(gb + GL_GB_END), ez = -o.fz;
        float ff = fm == 1u ? (fe != fs ? (fe - ez) / (fe - fs) : 1.0)
                 : fm == 2u ? exp(-fd * ez) : exp(-(fd * ez) * (fd * ez));
        float fi = (1.0 - clamp(ff, 0.0, 1.0)) * f(gb + GL_GB_INDEX);
        col.r += fi;
        colb.r += fi;
    }
    if ((flags & (GL_F_RGB | GL_F_PLANE)) == 0u) {  // a colour index above u.hi 50's largest (the
        // fragment block's [3]; 4095 without one) comes out the largest, as ge.u's vertex loop clamps
        // vertices 0 and 1 of each three (CONFIRMED from its code; its third takes [0x351C], which
        // nothing writes: the JIT's stripes, not made here); after lighting and fog (GUESS: fog's order)
        float mx = (flags & GL_F_FRAG) != 0u ? f(blk(flags, GL_F_FRAG) + GL_FB_CMASK + 1u) : 4095.0;
        col.r = min(col.r, mx);
        colb.r = min(colb.r, mx);
    }
    o.col = col;
    o.colb = colb;
    o.tc = vec4(0.0, 0.0, 0.0, 1.0);
    if ((flags & GL_F_TEX) != 0u) {                     // (q too: gl.frag divides a pixel at a time,
        uint ty = d[blk(flags, GL_F_TEX) + GL_TB_TYPE]; // a projected texture's varies: projtex; r a
        bool hr = (ty & 0xeffu) == 0x400u || (ty & 0xf00u) == 0x200u;    // shadow texture's, 0x400 or
        o.tc = hr                                       // 0x500, and a 3D one's)
             ? vec4(f(v + GL_V_TEX), f(v + GL_V_TEX + 1u), f(v + GL_V_TEX + 2u), f(v + GL_V_TEX + 3u))
             : vec4(f(v + GL_V_TEX), f(v + GL_V_TEX + 1u), 0.0, f(v + GL_V_TEX + 3u));
    }
    o.cda = vec4(1.0);
    o.cdb = vec2(1.0);
    if ((flags & GL_F_CLIP) != 0u) {                    // the clip planes (gfx.inc): the block last
        uint cb = blk(flags, GL_F_CLIP);
        uint on = d[cb + GL_CB_ON];
        float cd[6];
        for (uint i = 0u; i < 6u; i++) {
            uint pw = cb + GL_CB_PLANE + 4u * i;
            cd[i] = (on & (1u << i)) != 0u ? dot(vec4(f(pw), f(pw + 1u), f(pw + 2u), f(pw + 3u)), ov) : 1.0;
        }
        o.cda = vec4(cd[0], cd[1], cd[2], cd[3]);
        o.cdb = vec2(cd[4], cd[5]);
    }
    return o;
}

// Clip coordinates (Vulkan's, over the screen) -> window pixels, w taken as at least lo (1e-20; in
// smooth_tri 1e-6, where a w at or under 1e-6 draws the triangle plain)
vec2 win_xy(vec4 p, float lo) { return (p.xy / max(p.w, lo) + 1.0) * 0.5 * vec2(W, H); }

// Window pixels q -> clip x and y at w (win_xy's inverse)
vec2 clip_xy(vec2 q, float w) { return (2.0 * q / vec2(W, H) - 1.0) * w; }

// the RE's vertex grid ([7] bit 1), in raster pixels: with OpenGL's margin (bit 10) or IRIS GL's
// added, the middle of the 1/16-pixel cell, (floor(16 v) + 1/2) / 16; under subpixel(FALSE), IRIS
// GL's (bit 15), the centre of the vertex's pixel, floor(v) + 1/2 (the 1/16 grid's rule a pixel
// wide: a vertex on a pixel's edge goes to the pixel below it; the GEs' edges, probes 2026-12-02:
// docs/re-raster.md "Line stipple").  The GEs put it a hair below and left of the centre (640.0 ->
// 639.499: hle-irisgl.md "The vertex grid"), so no pixel centre is on an edge across or along the
// axes, and a centre on a level edge is the triangle's above, on an upright edge the triangle's
// right of it: a triangle's vertices go HAIR (1/256 pixel, the rasterizer's precision) down and
// left (dm1's newton: its block's lowest row the front face's, not the bottom face's, and its
// shadow's edges, as the JIT's only so; Vulkan's own rule gave the row the other face).  So do
// points' (kinds 2 and 6): an even size's square then has its sides off the centres, the pixels
// left of and below its middle drawn (the RE's half-open edges, docs/re-raster.md "Edge-function
// primitives"), whichever way the device breaks a tie.  A line's ends keep the centres here: band
// nudges them out along the segment, then moves its corners by the hair, as smooth_line does.  The
// places that gl.frag tests have the GEs' own hair (ge_place).  The window coordinates are made as
// the GEs make them, (x_ndc + 1) vw / 2 + vx from the viewport ([12..15]) and GL's clip coordinates
// (v.cxy / w), not back from pos's NDC of the screen: they are exact where the GEs' are, so a
// vertex on a grid line goes the GEs' way.  The screen's NDC take vw / W, which isn't exact for
// most widths (64 / 1280): gt3's 64-pixel cells had vertices on a pixel's edge snapped 1/16 pixel
// the wrong way, their depth planes tilted (poffset: 2^21 at a corner) and texels on a boundary a
// step off (detail), against venice JIT's (2026-12-04)
vec4 snap(V v, uint flags)
{
    vec4 p = v.pos;
    if ((flags & (GL_F_SNAP | GL_F_CENTRE)) != 0u && p.w > 1e-6) {
        uint h = pc.base;
        vec4 vp = vec4(f(h + GL_VIEW), f(h + GL_VIEW + 1u), f(h + GL_VIEW + 2u), f(h + GL_VIEW + 3u));
        precise vec2 r = (v.cxy / p.w + 1.0) * (0.5 * vp.zw) + vp.xy + ((flags & GL_F_GLSNAP) != 0u ? GL_MARGIN : IRIS_MARGIN);
        uint kd = d[pc.base + GL_KIND] & 15u;           // (the hair where the device breaks the ties:
        bool hair = (kd == 0u && (SP_RS != 0u || (flags & GL_F_MS) == 0u)) || kd == 2u || kd == 6u;
                                                        // gl.frag's own tests have the GEs', ge_place)
        r = (flags & GL_F_CENTRE) != 0u ? floor(r) + 0.5 - (hair ? HAIR : 0.0) : (floor(16.0 * r) + 0.5) / 16.0;
        p.xy = (2.0 * r / vec2(W, H) - 1.0) * p.w;      // (clip_xy written out: r is precise and made
                                                        // from p.w, so p is too, and this is NoContraction)
    }
    return p;
}

// subpixel(FALSE)'s lines (bit 15): end a (window pixels, at a pixel's centre) moved on along the
// segment from b, t pixels along the major axis, so the rasterizer draws the pixel there as the GEs'
// edges draw both end pixels
vec2 nudge(vec2 a, vec2 b, float t)
{
    vec2 dv = a - b;
    float m = max(abs(dv.x), abs(dv.y));
    return m > 1e-6 ? a + dv / m * t : a;
}

// The point with the weights u of a, b and c, every part, in clip space, where GL clips: one that
// is clipped already (so the user's planes have it inside: gl.frag's clip_mask)
V vmix(V a, V b, V c, vec3 u)
{
    V o;
#define MIX3(p) o.p = u.x * a.p + u.y * b.p + u.z * c.p
    MIX3(pos); MIX3(col); MIX3(colb); MIX3(fz); MIX3(tc); MIX3(cxy);
    o.cda = vec4(1.0); o.cdb = vec2(1.0);
    return o;
}

// A vertex that draws nothing: every corner of a line or a point clipped away, or of a triangle
// with no area, outside the view (its varyings unused)
void null_vtx()
{
    gl_Position = vec4(2.0, 2.0, 0.5, 1.0);
    col = colb = vec4(0.0); fz = 0.0; tc = vec4(0.0, 0.0, 0.0, 1.0); cda = vec4(1.0); cdb = vec2(1.0);
}

// Vertex o's varyings (col, colb, fz, tc, cda, cdb) as this vertex's
void vary(V o) { col = o.col; colb = o.colb; fz = o.fz; tc = o.tc; cda = o.cda; cdb = o.cdb; }

// The clip planes: the near one and the far one, then the user's six where the record has any
uint planes(uint flags) { return (flags & GL_F_CLIP) != 0u ? 8u : 2u; }

// The distances of a, b and c from clip plane p, 0 or more inside (GL's -w <= z, z <= w)
vec3 plane_d(V a, V b, V c, uint p)
{
    if (p == 0u) return vec3(a.pos.z, b.pos.z, c.pos.z);
    if (p == 1u) return vec3(a.pos.w - a.pos.z, b.pos.w - b.pos.z, c.pos.w - c.pos.z);
    if (p < 6u) return vec3(a.cda[p - 2u], b.cda[p - 2u], c.cda[p - 2u]);
    return vec3(a.cdb[p - 6u], b.cdb[p - 6u], c.cdb[p - 6u]);
}

// Vertex e's weights
vec3 unit(uint e) { return vec3(e == 0u, e == 1u, e == 2u); }

// What the clip planes leave of a line, a point or polygon mode's triangle (main: c = 2, 1 or 3
// vertices): its corners in order, as weights of v0, v1 and v2, in cu, from the first one inside or
// the first cut that comes back in -> their number.  Each plane cuts what the one before it left
// (Sutherland and Hodgman's way; of a line the segment from corner 0 to corner 1 is what is left).
// Bit m of hide: the edge from corner m to the next isn't drawn, bit 16 + m: corner m isn't.  A cut
// is an edge that is drawn, with the corner it starts at; where an edge comes back in, its new
// corner is drawn if the edge is
vec3 cu[32];                                            // (16 corners before a plane, 16 after it)
uint cut(V v0, V v1, V v2, uint c, uint flags, inout uint hide)
{
    uint at = 0u;
    for (uint i = 0u; i < 3u; i++) cu[i] = unit(i);
    for (uint p = 0u; p < planes(flags); p++) {
        vec3 D = plane_d(v0, v1, v2, p);
        uint to = at ^ 16u, k = 0u, h = 0u;
        for (uint i = 0u; i < c && k < 15u; i++) {      // (one corner more at most, but for roundings)
            vec3 s = cu[at + i], e = cu[at + (i + 1u) % c];
            float fs = dot(s, D), fe = dot(e, D);
            uint hs = hide >> i;
            if (fs >= 0.0) { h |= (hs & 0x10001u) << k; cu[to + k++] = s; }
            if ((fs < 0.0) == (fe < 0.0)) continue;
            if (fs < 0.0) h |= (hs & 1u) * 0x10001u << k;
            cu[to + k++] = mix(s, e, fs / (fs - fe));
        }
        at = to; c = k; hide = h;
    }
    return c;                                           // (in cu[0] on: the planes' number is even)
}

// Corner k (0-5) of the two triangles a segment or a point is drawn as, (A -, B -, B +), (A -, B +,
// A +): whether it is at B's end (a point's square: x +), and its side, + the segment's left
// (counter-clockwise; the square's y +)
bool corner_b(uint k) { return k == 1u || k == 2u || k == 4u; }
float corner_side(uint k) { return (k == 2u || k == 4u || k == 5u) ? 1.0 : -1.0; }

// A segment's corner at q (window pixels), its depth and varyings carried on from its ends A and B
// (on the RE's grid) to sf along A -> B (0 at A, 1 at B, past an end outside them): the depth and
// the noperspective colours linear in the screen, the rest linear in clip space (their value over
// w, and 1 / w, linear in the screen; where that 1 / w isn't positive, the corner's end's: atb, B's)
void past_ends(V A, V B, float sf, bool atb, vec2 q)
{
    float iwa = 1.0 / max(A.pos.w, 1e-20), iwb = 1.0 / max(B.pos.w, 1e-20);
    float iw = mix(iwa, iwb, sf);
    if (!(iw > 0.0)) iw = atb ? iwb : iwa;
    float w = 1.0 / iw;
    gl_Position = vec4(clip_xy(q, w), mix(A.pos.z * iwa, B.pos.z * iwb, sf) * w, w);
    col = mix(A.col, B.col, sf);
    colb = mix(A.colb, B.colb, sf);
    fz = mix(A.fz * iwa, B.fz * iwb, sf) * w;
    tc = mix(A.tc * iwa, B.tc * iwb, sf) * w;
    cda = mix(A.cda * iwa, B.cda * iwb, sf) * w;
    cdb = mix(A.cdb * iwa, B.cdb * iwb, sf) * w;
}

// Line stipple ([7] bit 14; gfx.inc's stipple block, last): segment seg's count at its first pixel
// drawn (ls_px), as the HLE counted it (hlegl.asm ls_seg)
float ls_count(uint flags, uint seg)
{
    uint lb = blk(flags, GL_F_STIP);
    return float(int(d[lb + GL_LS_SEG + seg]));
}

// Whether a segment is x-major: |dx| >= |dy|, a tie x-major, as the GEs take every 45-degree line
// (E3 along x: probe wl1, all four directions, 2026-12-05).  The ends are on the 1/16 grid but come
// here through NDC, so a tie can come out a hair either way (wl1's (240.5, 80.5) - (200.5, 120.5)
// was drawn y-major, its end pixels swapped): within 1/64 pixel counts as one
bool x_major(vec2 dv)
{
    return abs(dv.x) >= abs(dv.y) - 1.0 / 64.0;
}

// Where a segment's stipple count is taken (docs/re-raster.md "Line stipple", probes 2026-12-02):
// the GEs' StippleInit is the count less 1 wherever the pixel at the segment's start isn't drawn,
// so the first pixel DRAWN takes the count.  Along the major axis that is the first pixel whose
// centre is at or past the start s, upwards (up) or down (the GEs' edges; on the 1/16 grid no
// centre is exactly on it).  Under subpixel(FALSE) (bit 15) the start is a pixel's centre and that
// pixel is drawn (both end pixels are): its pixel, floor(s), which the centre's trip through NDC
// can't tip (ceil(s - 1/2) took the next pixel at 195.5 + a rounding: gt5's igl linestyle, 65
// pixels, 2026-12-05)
float ls_px(float s, bool up, uint flags)
{
    return (flags & GL_F_CENTRE) != 0u ? floor(s) : up ? ceil(s - 0.5) : floor(s - 0.5);
}

// A stippled segment's lsd for gl.frag, n the count its first pixel drawn takes, and in w what the
// count goes on by to its end: the pixels it draws along its major axis, one fewer on the 1/16 grid
// if it is smooth (as hlegl.asm ls_seg has it).  A pixel takes n + its steps along the segment's
// major axis from that pixel, so every pixel of a wide line's column (x-major) or row (y-major)
// takes one bit: the RE's count (CONFIRMED by SGI's image of newtoy's fat_tex_stip_line, width 20,
// its dashes' ends cut straight across, 2026-12-05; max(|dx|, |dy|) before then cut a wide line's
// first columns apart).  The steps are less than 0 before it, where a smooth or multisampled line's
// ends reach: the pattern's last bits (venice JIT's picture, 2027-01-01)
vec4 ls_d(vec2 pa, vec2 pb, uint flags, float n)
{
    vec2 dv = pb - pa;
    bool xm = x_major(dv), up = (xm ? dv.x : dv.y) >= 0.0;
    float s = up ? 1.0 : -1.0, at = s * ls_px(xm ? pa.x : pa.y, up, flags);
    float len = s * ls_px(xm ? pb.x : pb.y, up, flags) - at;
    if ((flags & (GL_F_SMOOTH | GL_F_CENTRE)) == GL_F_SMOOTH) len = max(len - 1.0, 0.0);
    return vec4(xm ? vec2(s, 0.0) : vec2(0.0, s), n - at, len);
}

// Corner k of the RE's aliased line from A to B, pa and pb on the screen (kind 9, any width;
// 2026-12-02 for width 1, where the device's line rasterization stepped elsewhere than the GEs' E1
// / E2 at times): the band w = [17] pixels across along the minor axis, rows for an x-major segment
// and columns for a y-major one, from end to end (the GEs' E2 - E1: IRIS GL's width as sent, so
// linewidthf(3.5)'s band holds 3 or 4 pixels a column, gt5's igl wide; OpenGL's rounded by
// hlegl.asm as ge.u rounds it; hle-irisgl.md "Pixels": linewidth(3) drew three rows; SGI's image of
// newtoy's fat_tex_stip_line, width 20: its ends cut along the minor axis), a parallelogram; each
// corner takes its end's depth and varyings
void band(V A, V B, vec2 pa, vec2 pb, uint k, uint flags)
{
    vec2 dv = pb - pa;
    float hw = f(pc.base + GL_SIZE) * 0.5, side = corner_side(k);
    bool atb = corner_b(k);
    vec2 q = x_major(dv) ? vec2(0.0, side * hw) : vec2(side * hw, 0.0);
    if ((flags & GL_F_CENTRE) == 0u) {
        V E = atb ? B : A;
        float w = max(E.pos.w, 1e-20);
        gl_Position = vec4(clip_xy((atb ? pb : pa) + q, w), E.pos.z, w);
        vary(E);
        return;
    }
    q += atb ? nudge(pb, pa, 0.0625) : nudge(pa, pb, 0.0625);   // (subpixel(FALSE): both end pixels inside)
    q -= HAIR;                                          // (subpixel(FALSE): the band a hair below and
                                                        // left, as the GEs put the vertices (snap): a
                                                        // side through centres, an even width's or a
                                                        // slope's, passes just below or left of them,
                                                        // so the lower or left side's are drawn and
                                                        // the upper or right side's not, whatever the
                                                        // device's rule; 2026-12-02: dm1's newton,
                                                        // blast, bongo and xcol nearer the JIT's)
    // subpixel(FALSE): the ends nudged 1/16 pixel out, the corners' depth and varyings carried on
    // past them (past_ends: the colours linear in the screen, the rest over w), so that
    // each vertex's values fall 1/16 pixel past it the way the line runs, along the major axis:
    // where the GEs' planes put them.  INFERRED 2026-12-05 from gt5's igl polymode LINE triangle
    // (IRIX 6.2's ge.u, RERAST_REGLOG): its edges' start values (R 4268.88 at the start pixel x 66,
    // -163.80 a column; G 4267.72 at row 962, -163.80 a row; B 4268.19 at row 989, the rows down)
    // put 4095 at 67.0615, 963.0545 and 987.9427, the snapped vertices (67, 963, 988) + 0.06,
    // + 0.05 and - 0.06 the way each edge runs, and 0 at 92.0615, 988.0545 and 962.9427: 25 pixels
    // on, the vertex's 4095 / 25 a pixel.  The GEs step a line's planes from its start pixel
    // (docs/re-raster.md "Edge primitives' fragments").  Before: the vertices' values at the
    // nudged ends (each edge's colours spread over its length + 1/8, up to 19 of 4095 off at a
    // 24-pixel edge's far end), then at the vertices (gt5's hol1: 13 off on a HOLLOW band's line
    // side, at 195 a row)
    float M = max(abs(dv.x), abs(dv.y));
    float sf = M > 1e-6 ? (atb ? 1.0 : -0.125 / M) : (atb ? 1.0 : 0.0);
    past_ends(A, B, sf, atb, q);
}

// Whether polygons drawn as lines or points take OpenGL's polygon offset (the fragment block's [5],
// [6]: hlegl.asm pof_on; IRIS GL's polymode never)
bool pm_offs(uint flags)
{
    if ((flags & GL_F_FRAG) == 0u) return false;
    uint fk = blk(flags, GL_F_FRAG);
    return f(fk + GL_FB_POF) != 0.0 || f(fk + GL_FB_POB) != 0.0;
}

// That offset, in steps of depth: the factor x the polygon's largest depth slope a pixel, along x or
// along y, + the constant.  The GEs work it out from the polygon's vertices in the window and add it
// to each before they make the lines and points, which so keep their own slope (6.5.22's
// sub_FFEC4C20, CONFIRMED from its code and by drawing: docs/re/hle-opengl.md "Polygon offset").  a, b, c
// the vertices' positions; the plane z = A x + B y + C w through them, so a w of 0 or less does no
// harm; a polygon seen edge on has no slope
float pm_offset(vec4 a, vec4 b, vec4 c, uint flags)
{
    uint h = pc.base, fk = blk(flags, GL_F_FRAG);
    vec3 z = vec3(a.z, b.z, c.z), wc = vec3(a.w, b.w, c.w), x = vec3(a.x, b.x, c.x);
    vec3 yw = cross(vec3(a.y, b.y, c.y), wc);
    float det = dot(x, yw), s = 0.0;
    if (det != 0.0) {
        vec2 g = abs(vec2(dot(z, yw), dot(x, cross(z, wc))) / det) / vec2(W, H);
        s = 4.0 * abs(f(h + GL_ZSCALE)) * max(g.x, g.y);    // (gl.frag's depth: 2 z / w x the scale;
    }                                                       // a pixel 2 / W of x)
    return f(fk + GL_FB_POF) * s + f(fk + GL_FB_POB);
}

// A vertex's place p on the screen where the GEs have it, on their grid (multiples of 1/32 pixel:
// its trip through NDC rounds it), and a hair lower under subpixel(FALSE)
vec2 ge_place(vec2 p, uint flags)
{
    if ((flags & (GL_F_SNAP | GL_F_CENTRE)) != 0u) p = round(p * 32.0) / 32.0;
    return (flags & GL_F_CENTRE) != 0u ? p - GE_HAIR : p;
}

// The unit vector from a to b, or along x where they are one
vec2 along(vec2 a, vec2 b)
{
    vec2 d = b - a;
    float L = length(d);
    return L > 1e-6 ? d / L : vec2(1.0, 0.0);
}

// Corner k of the rectangle about the segment A -> B, pa and pb on the screen: hw pixels to each
// side of it, e past each end; the depth and varyings are the line's own carried on past the ends
// (past_ends), a vertex's values reached back pixels past it
void rect(V A, V B, vec2 pa, vec2 pb, uint k, float hw, float e, float back)
{
    vec2 dir = along(pa, pb);
    float L = length(pb - pa);
    bool atb = corner_b(k);
    past_ends(A, B, L > 1e-6 ? (atb ? 1.0 + (e - back) / L : -(e + back) / L) : (atb ? 1.0 : 0.0), atb,
              (atb ? pb + e * dir : pa - e * dir) + corner_side(k) * hw * vec2(-dir.y, dir.x));
}

// The corner sd (each -1 or 1) of the square about c, S pixels to each side, the depth and varyings
// the point A's
void square(V A, vec2 c, vec2 sd, float S)
{
    float w = max(A.pos.w, 1e-20);
    gl_Position = vec4(clip_xy(c + sd * S, w), A.pos.z, w);
    vary(A);
}

// A smooth line's corner (kind 5; gfx.inc DRAW_GL, the smooth block): the RE's band
// (docs/re-raster.md "Antialiasing", CONFIRMED from the GEs' edges): S pixels to each side of the
// segment and half a pixel past each end, and in msa the segment's ends as the GEs place them, for
// gl.frag's coverage.  A corner's depth and varyings are half a pixel back along the line: the GEs'
// planes for a smooth line are GL's interpolation (its colour and depth steps along the segment,
// over its length) taken half a pixel towards A, a vertex's values reached half a pixel past it
// (probe ln1, venice JIT's raster words, 2026-12-05: five lines, x- and y-major either way, the
// start pixel's colour GL's less 0.5000 +- 0.0001 of a pixel's step, the depth's within 1/10,000;
// gt6's prim 15 and 19)
void smooth_line(V A, V B, vec2 pa, vec2 pb, uint k, uint flags)
{
    float h = (flags & GL_F_CENTRE) != 0u ? HAIR : 0.0; // (subpixel(FALSE): as band's)
    rect(A, B, pa - h, pb - h, k, f(blk(flags, GL_F_SMOOTH) + GL_SB_S), 0.5, 0.5);
    msa = vec4(ge_place(pa, flags), ge_place(pb, flags));
}

// A smooth point's corner sd (kind 6; the smooth block): the RE's square (docs/re-raster.md
// "Antialiasing", CONFIRMED from the GEs' edges), S pixels to each side of its middle c on the RE's
// grid, which msa has for gl.frag's coverage
void smooth_point(V A, vec2 c, vec2 sd, uint flags)
{
    square(A, c, sd, f(blk(flags, GL_F_SMOOTH) + GL_SB_S));
    msa.xy = ge_place(c, flags);
}

// A smooth triangle's corner (kind 7: polysmooth, OpenGL's POLYGON_SMOOTH; docs/re-raster.md
// "Antialiasing"; and a multisampled record's triangle, kind 0 with [7] bit 29, in a pipeline of
// one sample a pixel, its samples' places eighths of a pixel from the middle): triangle t = vertex
// index / 3, k its corner, grown so that every pixel with one of the RE's 64 samples or its places
// inside the triangle has its middle inside the grown one (gl.frag counts them; the samples, the
// middles of an 8 x 8 grid's cells, lie within 7/16 of the pixel's middle in x and in y, the places
// within 1/2): each edge moved out by 9/16 (|nx| + |ny|) along its unit normal n, which a pixel
// reaching a sample's 1/2 (|nx| + |ny|) clears by at least 1/16 of a pixel, the corners where the
// moved edges meet.  pta / ptb: the vertices as the GEs place them in 1/1024 pixels (exact
// integers) and the winding.  The corners' depth and varyings are the triangle's carried on past
// its edges, as past_ends carries a line's: the depth and the noperspective colours linear in the
// screen, the rest linear in clip space (their value over w, and 1 / w, linear in the screen).  A
// triangle with a vertex at or behind the eye (w <= 0), more than 65536 pixels out, or a corner so
// sharp (its edges' normals' cross product under 1e-4) that its moved corner would be thousands of
// pixels out, is drawn plain (ptb.z = 0: each of its pixels counts 64; the vertices as they are,
// Vulkan clipping them); one with no area isn't drawn (null_vtx).  Every corner's invocation reads
// all three vertices and decides the same.
void smooth_tri(V v0, V v1, V v2, uint k, uint flags)
{
    V v[3] = V[3](v0, v1, v2);
    vec4 P[3]; vec2 s[3]; ivec2 q[3];
    bool plain = false;
    for (int m = 0; m < 3; m++) {
        P[m] = snap(v[m], flags);
        if (!(P[m].w > 1e-6)) plain = true;
        s[m] = win_xy(P[m], 1e-6);
        if (!(abs(s[m].x) < 65536.0 && abs(s[m].y) < 65536.0)) plain = true;   // (NaNs as well)
        q[m] = plain ? ivec2(0) : ivec2(round(ge_place(s[m], flags) * 1024.0));
    }
    int64_t ar = int64_t(q[1].x - q[0].x) * int64_t(q[2].y - q[0].y) - int64_t(q[1].y - q[0].y) * int64_t(q[2].x - q[0].x);
    float wd = ar > 0 ? 1.0 : -1.0;
    vec2 n[3];                                          // edge e (vertex e -> e + 1): its inward unit
    for (int e = 0; e < 3; e++) {                       // normal (the left one, counter-clockwise
        vec2 de = s[(e + 1) % 3] - s[e];                // with y up)
        float L = length(de);
        n[e] = L > 0.0 ? wd * vec2(-de.y, de.x) / L : vec2(0.0);
    }
    for (int e = 0; e < 3 && !plain && ar != 0; e++)
        if (abs(n[(e + 2) % 3].x * n[e].y - n[(e + 2) % 3].y * n[e].x) < 1e-4) plain = true;
    if (plain) {
        gl_Position = P[k];
        vary(v[k]);
        pta = ivec4(0); ptb = ivec4(0);
        return;
    }
    pta = ivec4(q[0], q[1]); ptb = ivec4(q[2], ar > 0 ? 1 : -1, 0);
    if (ar == 0) {
        null_vtx();
        return;
    }
    // corner k: edges k - 1 (into it) and k (out of it), each moved out: n1 . x = -d1, n2 . x = -d2
    vec2 n1 = n[(k + 2u) % 3u], n2 = n[k];
    float d1 = 0.5625 * (abs(n1.x) + abs(n1.y)), d2 = 0.5625 * (abs(n2.x) + abs(n2.y));
    float det = n1.x * n2.y - n1.y * n2.x;
    vec2 c = s[k] + vec2(d2 * n1.y - d1 * n2.y, d1 * n2.x - d2 * n1.x) / det;
    // its barycentrics in the screen triangle, then the varyings as past_ends'
    float af = (s[1].x - s[0].x) * (s[2].y - s[0].y) - (s[1].y - s[0].y) * (s[2].x - s[0].x);
    float u0 = ((s[1].x - c.x) * (s[2].y - c.y) - (s[1].y - c.y) * (s[2].x - c.x)) / af;
    float u1 = ((s[2].x - c.x) * (s[0].y - c.y) - (s[2].y - c.y) * (s[0].x - c.x)) / af;
    vec3 mu = vec3(u0, u1, 1.0 - u0 - u1);
    vec3 iws = vec3(1.0 / P[0].w, 1.0 / P[1].w, 1.0 / P[2].w);
    float iw = dot(mu, iws);
    if (!(iw > 0.0)) iw = iws[k];
    float w = 1.0 / iw;
    vec3 pm = mu * iws;                                 // (each vertex's weight over its w)
    float zn = dot(pm, vec3(P[0].z, P[1].z, P[2].z));
    gl_Position = vec4(clip_xy(c, w), zn * w, w);
    col = mu.x * v[0].col + mu.y * v[1].col + mu.z * v[2].col;
    colb = mu.x * v[0].colb + mu.y * v[1].colb + mu.z * v[2].colb;
    fz = (pm.x * v[0].fz + pm.y * v[1].fz + pm.z * v[2].fz) * w;
    tc = (pm.x * v[0].tc + pm.y * v[1].tc + pm.z * v[2].tc) * w;
    cda = (pm.x * v[0].cda + pm.y * v[1].cda + pm.z * v[2].cda) * w;
    cdb = (pm.x * v[0].cdb + pm.y * v[1].cdb + pm.z * v[2].cdb) * w;
}

// A multisampled line's corner (kind 11: lines in a multisampled record, [7] bit 29): the RE's true
// rectangle, which the GEs send under COVGCtl's line field 2 (docs/re-raster.md "Multisampling": E1
// and E2 parallel to the segment [17] pixels apart, E3 and E3 + E4 across its ends; CONFIRMED by
// injection), grown by g = 9/16 (|dx| + |dy|) of its unit direction on every side, so that every
// pixel one of whose samples (within 1/2 of its middle in x and in y) may be inside has its middle
// inside the grown one; msa its ends and msb.x half its width, for gl.frag's samples (ms_rect); the
// depth and varyings GL's interpolation, each vertex's values at it
void ms_line(V A, V B, vec2 pa, vec2 pb, uint k, uint flags)
{
    vec2 dir = along(pa, pb);
    float g = 0.5625 * (abs(dir.x) + abs(dir.y)), hw = 0.5 * f(pc.base + GL_SIZE);
    rect(A, B, pa, pb, k, hw + g, g, 0.0);
    msa = vec4(ge_place(pa, flags), ge_place(pb, flags));
    msb.x = hw;
}

// A multisampled point's corner sd (kind 12: points in a multisampled record, [7] bit 29): the RE's
// square, [17] pixels a side about its middle c on the RE's grid (the GEs' under any COVGCtl:
// docs/re-raster.md "Multisampling", CONFIRMED by injection), grown by 9/16 of a pixel on every
// side (g's for a square) for gl.frag's samples (ms_rect: msa.xy the centre, msb.x half the side).
//
// A round point ([7] GL_F_RPT, msshape) covers its footprint instead, D x D pixels (the round point
// block's D) from its lower left pixel F, grown the same way, and gives gl.frag F, D and the place
// of its middle c (the vertex on the RE's grid, in raster pixels) in pta: the GEs' (6.5.22's
// round point routines, 0xFFE67D40 on; CONFIRMED by injection, 1800 points of 4, 8 and 16 samples,
// OpenGL's grid and both of IRIS GL's):
//   D = 2: F = floor(c - 1/2), the place (floor(6 (c - 1/2 - F))) in 6 x 6;
//   D = 3, 5: F = floor(c) - (D - 1) / 2, the place (7 - floor(8 fract(c))) in 8 x 8,
// y the place's row.  Under subpixel(FALSE) the GEs' centre is a hair low, 1/1024 (their biased
// floats' step: ge_place), which picks the place below and left of the centre's
void ms_point(V A, vec2 c, vec2 sd, uint flags)
{
    float S = 0.5 * f(pc.base + GL_SIZE);
    c = ge_place(c, flags);
    msa = vec4(c, c);
    msb.x = S;
    if ((flags & GL_F_RPT) != 0u) {
        int D = int(d[blk(flags, GL_F_RPT) + GL_RB_D]);
        if (D != 2 && D != 3 && D != 5) {
            null_vtx();
            return;
        }
        vec2 F = D == 2 ? floor(c - 0.5) : floor(c) - float(D / 2);
        vec2 pl = D == 2 ? floor(6.0 * (c - 0.5 - F)) : 7.0 - floor(8.0 * fract(c));
        int np = D == 2 ? 6 : 8;
        ivec2 ab = clamp(ivec2(pl), ivec2(0), ivec2(np - 1));
        pta = ivec4(ivec2(F), D, ab.y * np + ab.x);
        S = 0.5 * float(D);
        c = F + S;
    }
    square(A, c, sd, S + 0.5625);
}

// Polygon mode LINE and POINT (GL_K_POLY): the GEs clip a polygon first and draw the outline of
// what is left, a cut along a plane like the other edges, its ends as corners (CONFIRMED by
// injection 2027-01-01, near, far and user planes, IRIX 6.2, both libraries: docs/re-hle.md
// "Polygon modes").  A piece of it is an edge, or a corner (cut).  The triangle's first vertex's
// word 11 over 2 (hlegl.asm emask) says what isn't drawn: bits 2:0 the boundaries between a
// polygon's triangles, 5:3 the corners that another triangle draws.
//
// Whether the triangle v0 v1 v2 is culled, as the filled one would be; a clockwise one's lines and
// points have the back face's colour under two-sided lighting (CONFIRMED, as above).  One with no
// area, seen edge-on, is counter-clockwise, one a 64th of a pixel wide what its corners say
// (CONFIRMED, as above): here what is under about 1/2000 pixel wide has none, which is more than
// its places' rounding
bool pm_face(inout V v0, inout V v1, inout V v2, uint flags)
{
    vec3 P[3] = vec3[3](v0.pos.xyw, v1.pos.xyw, v2.pos.xyw);
    for (uint i = 0u; i < 3u; i++) if (P[i].z > 1e-6) P[i] /= P[i].z;   // (on the screen, if before the eye)
    vec3 a = P[1] - P[0], b = P[2] - P[0];
    bool ccw = dot(P[0], cross(a, b)) >= -2e-7 * (length(a) + length(b));
    if (!ccw) { v0.col = v0.colb; v1.col = v1.colb; v2.col = v2.colb; }
    return (flags & (ccw ? GL_F_CULLF : GL_F_CULLB)) != 0u;
}

// The stipple count at edge m of its outline of c corners (cut): the GEs draw it as a fan about its
// first corner, and each triangle of the fan counts the pixels of its edges that are drawn, in
// order, from 0 (CONFIRMED, as above: docs/re-raster.md "Line stipple"), as hlegl.asm ls_seg counts
// a line's
float pm_count(V v0, V v1, V v2, uint c, uint m, uint hide, uint flags)
{
    float n = 0.0;
    vec2 a = vec2(0.0);
    hide <<= 1u;
    for (uint i = 0u; i <= m; i++) {                    // (edge i - 1, hide's bit i now, is from a to b)
        vec2 b = win_xy(snap(vmix(v0, v1, v2, cu[i]), flags), 1e-20);
        if (i != 0u && clamp(i - 1u, 1u, c - 2u) == clamp(m, 1u, c - 2u) && ((hide >> i) & 1u) == 0u)
            n += ls_d(a, b, flags, 0.0).w;
        a = b;
    }
    return n;
}

void main()
{
    uint h = pc.base;
    uint flags = d[h + GL_FLAGS] & SP_FLAGS;
    pta = ivec4(0); ptb = ivec4(0);
    lsd = vec3(0.0);
    msa = vec4(0.0); msb = vec2(0.0);
    if ((flags & GL_F_SPH) != 0u) {                     // a fast sphere's depth, depth radius and
        uint sv = h + d[h + GL_VTX] + uint(gl_VertexIndex) * d[h + GL_STRIDE];   // colour (hlegl.asm
        pta = ivec4(uvec4(d[sv + GL_V_SPH], d[sv + GL_V_SPH + 1u], d[sv + GL_V_SPH + 2u],   // hgl_sphdraw:
                          d[sv + GL_V_SPH + 3u]));      // every vertex of the sphere the same)
    }
    // What this vertex is part of: corner k of a triangle, of a line's rectangle or of a point's square,
    // the primitive's n vertices from `first`; under polygon mode of piece m of a triangle's outline.
    // vtx stands here alone: inlined at every kind's own call it made most of the stage's code
    uint kd = d[h + GL_KIND], i = uint(gl_VertexIndex), k = 0u, m = 0u, n = 1u;
    bool tri = is_kind(kd, 0u) || is_kind(kd, 7u), poly = is_poly(kd);
    bool line = is_shape(kd, 5u) || is_shape(kd, 9u) || is_shape(kd, 11u);
    bool grown = is_kind(kd, 7u) || (tri && SP_RS == 0u && (flags & GL_F_MS) != 0u);
    if (tri) { k = i % 3u; i /= 3u; n = 3u; }
    else if (!is_shape(kd, 2u)) { k = i % 6u; i /= 6u; }
    if (line) n = 2u;
    if (poly) {
        uint np = 3u + planes(flags);                   // (vk.asm gl_draw counts the same)
        m = i % np; i /= np; n = 3u;
    }
    uint first = i * n;
    bool one = tri && !grown;                           // (a triangle's corner needs its vertex alone)
    V v0 = vtx(one ? first + k : first), v1 = v0, v2 = v0;
    if (n > 1u && !one) v1 = vtx(first + 1u);
    if (n > 2u && !one) v2 = vtx(first + 2u);
    if (grown) smooth_tri(v0, v1, v2, k, flags);
    else if (one) {
        gl_Position = snap(v0, flags);
        vary(v0);
    } else {                                            // a line's ends or a point, clipped, then on
        uint hide = 0u;                                 // the RE's grid
        bool drawn = true;
        if (poly) {
            hide = uint(f(h + d[h + GL_VTX] + first * d[h + GL_STRIDE] + GL_V_LIT)) >> 1u;
            hide = (hide & 7u) | (hide & 56u) << 13;
            drawn = !pm_face(v0, v1, v2, flags);
        }
        uint c = cut(v0, v1, v2, n, flags, hide);
        if (m >= c || ((hide >> (line ? m : m + 16u)) & 1u) != 0u) drawn = false;
        V A = vmix(v0, v1, v2, cu[m]), B = vmix(v0, v1, v2, cu[(m + 1u) % max(c, 1u)]);
        A.pos = snap(A, flags);
        B.pos = snap(B, flags);
        vec2 pa = win_xy(A.pos, 1e-20), pb = win_xy(B.pos, 1e-20);
        vec2 sd = vec2(corner_b(k) ? 1.0 : -1.0, corner_side(k));   // (a square's corner)
        if (!drawn) null_vtx();
        else if (is_shape(kd, 5u)) smooth_line(A, B, pa, pb, k, flags);
        else if (is_shape(kd, 9u)) band(A, B, pa, pb, k, flags);
        else if (is_shape(kd, 11u)) ms_line(A, B, pa, pb, k, flags);
        else if (is_shape(kd, 6u)) smooth_point(A, pa, sd, flags);
        else if (is_shape(kd, 12u)) ms_point(A, pa, sd, flags);
        else { gl_Position = A.pos; vary(A); }
        if (line && (flags & GL_F_STIP) != 0u) lsd = ls_d(pa, pb, flags, poly ? pm_count(v0, v1, v2, c, m, hide, flags)
                                                                            : ls_count(flags, i)).xyz;
        if (poly && pm_offs(flags)) msb.y = pm_offset(v0.pos, v1.pos, v2.pos, flags);
    }
    tc.xy += ge_toff(flags, first, n) * tc.w;           // (the GEs' move, a detail draw's)
    gl_PointSize = f(h + GL_SIZE);
    // The framebuffer turned half a turn: the device's pixel x is the raster's W - 1 - x and its row
    // H - 1 - y (gl.frag turns them back; vk.asm turns the scissor).  A pixel centre on an edge
    // shared by two triangles goes to one of them, by a rule Vulkan leaves to the device: this one
    // (NVIDIA's) gives it to the triangle whose inside lies towards +x of the edge, or towards +y
    // when the edge is level, in the framebuffer's coordinates.  The reference model gives it to
    // the one towards -x, or -y when level, in raster coordinates (docs/re-raster.md "Fill from the
    // edge functions", a GUESS for the RE), so turned the device's rule is the model's.  It decides
    // the 1/16 grid's ties (subpixel(FALSE)'s have none: snap's hair).  2026-12-02, turned against
    // not: click6's frame 12 pixels nearer the JIT's and 1 further, shadow62's 6 nearer; SGI's
    // newtoy images 3 pixels nearer in ci_mess_xor, 2 in pat_grid and a run of 21 in round_pnts
    // (docs/re-hle.md "GL draws").  The turn keeps the winding (gl_FrontFacing) and the device's
    // 2 x 2 quads' pixel pairs (W and H are even), so the derivatives gl.frag takes are the
    // same up to their sign, which it drops; the colours' interpolation rounds differently (a step
    // of 4095 here and there)
    gl_Position.xy = -gl_Position.xy;
    // In an N-sample pipeline (SP_RS) the primitive moved 1/16 of a pixel towards -x and -y of the
    // framebuffer, with the device's samples (vk.asm gl_places: the RE's places, signed eighths of a
    // pixel from its middle, would reach the device pixel's edge turned; gl.frag at_mid)
    if (SP_RS != 0u) gl_Position.xy -= 0.125 / vec2(W, H) * gl_Position.w;
}
