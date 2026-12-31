// ms.glsl - a multisample layout's samples' colours, and the resolve (raster.c ms_px; docs/re-raster.md
// "Multisampling"), for frag.glsl and resolve.comp.  A sample in the store (vk.asm mss_buf): its colour
// R | G << 16, B | A << 16 (12 bits each), its depth, its stencil.

// Set in a sample's first word: venice HLE's pass has drawn the sample (gl.frag), and its pixel is yet
// to be resolved (resolve.comp, which clears it).  The store has it at no other time.
const uint MS_NEW = 0x8000u;
// Set in a sample's stencil word (bit 8, above the stencil): SGI's tag of the sample, glTagSampleBufferSGIX's
// (raster.c MS.stag; docs/re-raster.md "Multisampling"), venice JIT's alone (raster.comp).  It counts only
// in a pixel whose own tag is clear.
const uint MS_TAG = 0x100u;

// a sample's colour as a buffer's pixel (A in bits 15:4, RGB), and back; 8 bits widened to 12 (raster.c
// ms_w8)
uvec4 ms_col(uvec4 q) { return uvec4(q.x & 0xffffu, q.x >> 16, q.y & 0xffffu, (q.y >> 16) << 4); }
uvec2 ms_pack(uvec4 c) { return uvec2((c.r & 0xffffu) | (c.g << 16), (c.b & 0xffffu) | ((c.a >> 4) << 16)); }
uvec3 ms_w8(uvec3 b) { return (b << 4) | (b >> 4); }
// A sample's colour written (put_px's, over the sample's own) as the store keeps it: RGB 8/8/8 (m8)
// each component's top 8 bits, widened, the alpha 4095
uvec4 ms_keep(uvec4 v, bool m8)
{
    if (m8) v = uvec4(ms_w8(v.rgb >> 4), 4095u << 4);
    return v;
}
// The resolve: the samples' colours summed (ms_term: RGB 8/8/8's 8 bits, the alpha's 12), their
// average, truncated, as a buffer's pixel
uvec4 ms_term(uvec4 sc, bool m8) { return m8 ? uvec4(sc.rgb >> 4, sc.a >> 4) : uvec4(sc.rgb, sc.a >> 4); }
uvec4 ms_resolve(uvec4 sum, uint n, bool m8)
{
    uvec4 r = sum / n;
    if (m8) r = uvec4(ms_w8(r.rgb), 4095u);
    return uvec4(r.rgb, r.a << 4);
}
