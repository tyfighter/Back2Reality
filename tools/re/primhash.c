// primhash.c - primhash.exe: what a stream of venice HLE's draw records draws, as a hash that doesn't
// depend on how many records it comes in.
//
//   getest -r TRACE - | primhash            (GETEST_HLE=1)
//   primhash -p FROM TO                     also prints those primitives: kind, state, first vertex
//   primhash -w N                           also prints primitive N's state: header, matrix, blocks
//
// Neighbouring primitives go out in one record (gfx/hlegl.asm hgl_end_r, rec_split), and where the
// pipe's thread stops for more work decides how many.  With GETEST_ONE=1 each has its own.  Both must
// draw the same primitives, in the same order, in the same states, and so must two builds that
// join them differently (tools/re/joinchk.py runs them).  The records' words can't be compared, then:
// each GL record is taken apart, and its primitives (three vertices, two or one, by its kind) are
// hashed one after another, each with its record's header, matrix and blocks.  What depends on
// the record alone is left out:
//   - its counts of entries and vertices;
//   - whether it has lighting places (GL_F_LPOS): a vertex without one has its own position;
//   - the sign of a texture coordinate that is zero, which nothing drawn depends on: the sums of
//     products of a coordinate that goes through a matrix keep a -0.0 for some and not for others, and
//     vertex_r leaves the identity's out;
//   - the material colours that lmcolor or GL_COLOR_MATERIAL replaces, in the lighting block: the
//     current colour when the record went out, which gl.vert doesn't read (it takes the vertex's).
// A record with a line stipple block, which counts each segment's pixels, is hashed whole (and its
// segments counted).  So is every other group of the stream (downloads, copies, images, VC writes),
// in its place among the primitives.  The last entry's words past the vertices must be 0.  Exit 1 if
// a record is bad: it says what is wrong with the first eight.
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#ifdef _WIN32
#include <fcntl.h>
#include <io.h>
#endif

typedef uint32_t u32;
typedef uint64_t u64;

// gfx/layout.py's
enum { DW = 28, DRAW_GL = 12, V0 = DW + 16, VWORDS = 16 };
enum { N_ENT = 1, N_VERT = 2, KIND = 3, STRIDE = 4, VTX = 5, FLAGS = 7, LB = 25 };
enum { F_LIT = 32, F_STIP = 16384, F_LPOS = 65536 };
enum { LB_LMC = 29, LB_FRONT = 38, LB_BACK = 56 };
static const unsigned char per[13] = {3, 2, 1, 3, 3, 2, 1, 3, 3, 2, 3, 2, 1};   // a kind's vertices (RK_*)

static u64 mix(u64 h, u64 v) { h ^= v; h *= 0x9E3779B97F4A7C15ull; return h ^ (h >> 29); }
static u64 words(u64 h, const u32 *w, size_t n)
{
    size_t i = 0;
    for (; i + 2 <= n; i += 2) { u64 v; memcpy(&v, w + i, 8); h = mix(h, v); }
    return i < n ? mix(h, w[i]) : h;
}

static u64 H = 1, prims, recs, joined, others, bad, from = ~0ull, to, whole = ~0ull;

static void wrong(const u32 *r, const char *what, u32 x)
{
    if (bad++ < 8) printf("bad: record %llu (primitive %llu on): %s %u: kind %u, %u entries, %u vertices at word %u, flags %08x\n", (unsigned long long)recs, (unsigned long long)prims, what, x,
                          r[KIND], r[N_ENT], r[N_VERT], r[VTX], r[FLAGS]);
}

static void unused(u32 *m, u32 mode)                  // a material's colours that lmcolor replaces
{
    static const unsigned char a[6] = {0, 0, 3, 6, 10, 3}, n[6] = {0, 3, 3, 4, 3, 7};
    if (mode < 6) memset(m + a[mode], 0, n[mode] * 4);
}

static void gl(const u32 *r, u32 entries)
{
    static u32 s[1 << 16];
    u32 n = r[N_VERT], v = r[VTX], end = v + n * VWORDS, k = r[KIND];
    if (r[N_ENT] != entries || k > 12 || r[STRIDE] != VWORDS || v < V0 || end > entries * DW) { wrong(r, "its header's counts against its group's entries,", entries); H = words(mix(H, 99), r, entries * DW); return; }
    const u32 *place = NULL;
    if (r[FLAGS] & F_LPOS) { place = r + end; end += 4 * n; }
    for (u32 i = end; i < entries * DW; i++) if (r[i]) { wrong(r, "its last entry isn't 0 from word", i); break; }
    if (entries * DW - end >= DW) wrong(r, "entries past its end, from word", end);
    memcpy(s, r, v * 4);
    s[N_ENT] = s[N_VERT] = 0; s[FLAGS] &= ~F_LPOS;
    if (r[FLAGS] & F_LIT) {
        u32 *b = s + r[LB], w = b[LB_LMC];
        if (w & 0x200) unused(b + LB_FRONT, w & 0xff);
        if (w & 0x400) unused(b + LB_BACK, w & 0xff);
    }
    u64 st = words(1, s, v);
    u32 p = r[FLAGS] & F_STIP ? n : per[k];
    recs++;
    if (n > p) joined++;
    if (p && n % p) { wrong(r, "vertices left over,", n % p); p = n; }
    for (u32 i = 0; i < n; i += p) {
        u64 h = mix(H, st);
        for (u32 j = i; j < i + p; j++) {
            u32 x[VWORDS];
            memcpy(x, r + v + j * VWORDS, sizeof x);
            for (u32 k = 12; k < 16; k++) if (x[k] == 0x80000000) x[k] = 0;
            h = words(h, x, VWORDS);
            h = words(h, place ? place + 4 * j : r + v + j * VWORDS, 4);
        }
        if (prims >= from && prims < to) {
            const float *f = (const float *)(r + v + i * VWORDS);
            printf("primitive %llu: kind %u flags %08x state %016llx record of %u: %g %g %g %g  colour %g %g %g %g  tex %g %g %g %g\n", (unsigned long long)prims, k, r[FLAGS],
                   (unsigned long long)st, n, f[0], f[1], f[2], f[3], f[4], f[5], f[6], f[7], f[12], f[13], f[14], f[15]);
        }
        if (prims == whole) {                         // (its state's words, as hashed)
            printf("state of primitive %llu:", (unsigned long long)prims);
            for (u32 j = 0; j < v; j++) printf(j % 16 ? " %08x" : "\n  %4u: %08x", j % 16 ? s[j] : j, s[j]);
            printf("\n");
        }
        H = h; prims += p / per[k];
    }
}

int main(int argc, char **argv)
{
    size_t cap = 1 << 24, have = 0, at = 0;
    u32 *b = malloc(cap * 4);
    if (argc == 4 && !strcmp(argv[1], "-p")) { from = strtoull(argv[2], 0, 0); to = strtoull(argv[3], 0, 0); }
    if (argc == 3 && !strcmp(argv[1], "-w")) whole = strtoull(argv[2], 0, 0);
#ifdef _WIN32
    _setmode(_fileno(stdin), _O_BINARY);
#endif
    for (;;) {
        size_t w = 2;
        if (have - at >= 2) {
            u32 t = b[at] >> 24, c = b[at] & 0xffffff;
            if (t == 0x0c) w = 2 + (size_t)c * DW;
            else if (t == 0x0b || t == 0x07 || t == 0x0a) w = 2 + (c + 1) / 2 * 2;
            if (have - at >= w) {
                if (t == 0x0c && b[at + 2] == DRAW_GL) gl(b + at + 2, c);
                else { H = words(mix(H, 7), b + at, w); others++; }
                at += w;
                continue;
            }
        }
        memmove(b, b + at, (have - at) * 4); have -= at; at = 0;
        if (w > cap) { while (cap < w) cap *= 2; b = realloc(b, cap * 4); }
        size_t g = fread(b + have, 4, cap - have, stdin);
        if (!g) break;
        have += g;
    }
    printf("primhash %016llx: %llu primitives in %llu records (%llu of several), %llu other groups, %llu bad, %zu words left over\n", (unsigned long long)H, (unsigned long long)prims,
           (unsigned long long)recs, (unsigned long long)joined, (unsigned long long)others, (unsigned long long)bad, have - at);
    return bad || have != at;
}
