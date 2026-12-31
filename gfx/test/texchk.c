// texchk.c: does every draw get the texels that texture memory has when its record is made?  For a
// build with raster.asm assembled with RASTER_CHECK (build.ps1 -Check: build\getest_chk.exe), whose
// tex_find, tex_decode, raster_gl_tex and tc_flush call in here (docs/re-raster.md "Which textures
// stay decoded").  Without the graphics card: texdec.comp's work isn't looked at, only what it is
// given and when.
//
// The checker keeps, for every place at TEXR, what was last decoded there (a hash of the level's
// words, its size and format), and works out on its own, from texture memory and the registers,
// what a draw must find.  It checks that
//   - when a record gets a texture, each of its levels is at its place, decoded from the words
//     that texture memory has now (chk_put: venice HLE's GL records; chk_find: venice JIT's
//     triangles);
//   - when a decode is recorded, no draw still in the list has its texture where it goes (chk_tex:
//     the list goes first, or the draw would get the new texels);
//   - when a copy into texture memory is recorded, no draw is in the list (chk_tcopy).
// A difference is a line "texchk: ERROR" in the log (the first 40), with what was expected where.
// The counts so far come at every power of two of textured draws ("texchk: errors 0 draws ...").
// Their "said" is a hash of the filter and size words the draws got, the same for two builds that
// answer alike.  No C library: the program it is linked with has none.

typedef unsigned u32;
typedef unsigned long long u64;

extern void log_str(const char *), log_hex32(u32), log_hex64(u64), log_dec(u64), log_nl(void);

// gfx\layout.py's and gfx.inc's
enum { DW = 28, DRAW_TRI = 9, DRAW_GL = 12, GL_F_TEX = 0x80, GL_F_XMAG = 0x8000000 };
enum { TB = 26, XB = 66, XB_101E = 64, XB_DETAIL = 65, DETAIL_TEXELS = 65536 };
#define TEXELS (1u << 24)               // TEX_TEXELS
#define WORDS (1u << 22)                // TEXM_WMAX

static u64 con[TEXELS], con2[TEXELS];   // a level that starts at this texel: its words' hash (con2: a
static u32 len[TEXELS];                 // bicubic texture's odd half), its texels
static u64 start[TEXELS / 64];          // which texels one starts at
static u32 gid[WORDS];                  // a word that a copy made on the GPU: which copy
u32 chk_wgen;                           // counts the writes (raster.asm tex_mark, .ldata, tc_bulk)
static u64 said, draws, tris, untex, details, levels, hashed, decodes, texels, copies, errors;
static struct { u32 index, count, key, gen; u64 h; } cache[8192];   // hashes of texture memory's levels

static u64 mix(u64 h, u64 v) { h ^= v; h *= 0x9E3779B97F4A7C15ull; return h ^ (h >> 29); }

// A level's hash: its size, format and layout (n8, flags: texdec.comp's header), its words w, and
// for a word that own marks as the GPU's, which copy made it.  own: texture memory's marks, the
// level's from bit index on, or (packed) the level's alone, from bit 0 on.
static u64 level(u32 n8, u32 flags, u32 index, u32 count, const u32 *w, const u32 *own, int packed) {
    u64 h = mix(mix(mix(0x1234567, n8), flags), count);
    u32 i = 0;
    for (; i + 2 <= count; i += 2) h = mix(h, *(const u64 *)(w + i));
    if (i < count) h = mix(h, w[i]);
    for (i = 0; i < count; i++) {
        u32 b = packed ? i : index + i;
        if (!(b & 31) && i + 32 <= count && !own[b >> 5]) { i += 31; continue; }
        if (own[b >> 5] >> (b & 31) & 1) h = mix(h, (u64)gid[index + i] << 32 | i);
    }
    return h;
}

static void err(const char *what, u32 a, u32 b, u32 c, u32 d) {
    if (errors++ >= 40) return;
    log_str("texchk: ERROR, "); log_str(what);
    log_str(" "); log_hex32(a); log_str(" "); log_hex32(b); log_str(" "); log_hex32(c); log_str(" "); log_hex32(d);
    log_str(", draw "); log_dec(draws); log_str(" decode "); log_dec(decodes); log_nl();
}

static void count(void) {
    draws++;
    if (draws & (draws - 1)) return;
    log_str("texchk: errors "); log_dec(errors); log_str(" draws "); log_dec(draws);
    log_str(" (JIT "); log_dec(tris); log_str(", untextured "); log_dec(untex); log_str(", detail "); log_dec(details);
    log_str(") levels "); log_dec(levels); log_str(" hashed "); log_dec(hashed); log_str(" decodes "); log_dec(decodes);
    log_str(" texels "); log_dec(texels); log_str(" copies "); log_dec(copies); log_str(" said "); log_hex64(said); log_nl();
}

// The texels of a texture from level 0 to L; dims: log2 W, log2 H << 4, log2 D << 12
static u32 chain(u32 dims, u32 L) {
    u32 w = dims & 15, h = dims >> 4 & 15, t = 0;
    for (u32 l = 0; l <= L; l++) t += 1u << ((w > l ? w - l : 0) + (h > l ? h - l : 0));
    return t << (dims >> 12 & 15);
}

// The levels with texels from a to b are gone
static void drop(u32 a, u32 b) {
    for (u32 p = a; p < b;) {
        if (!(p & 63) && b - p >= 64) { start[p >> 6] = 0; p += 64; continue; }
        start[p >> 6] &= ~(1ull << (p & 63));
        p++;
    }
    u32 i = a >> 6;                     // and the one before, if it goes past a
    u64 s = a & 63 ? start[i] & ((1ull << (a & 63)) - 1) : 0;
    while (!s && i) s = start[--i];
    if (!s) return;
    u32 p = i * 64 + 63 - __builtin_clzll(s);
    if (p + len[p] > a) start[i] &= ~(1ull << (p & 63));
}

static int meet(u32 p, u32 n, u32 q, u32 m) { return q < p + n && p < q + m; }

// vk_tex(n, w, words) is being called: a level's decode is recorded (raster.asm tex_stage has what
// w holds).  list: the nl entries not sent yet
void chk_tex(u32 n, const u32 *w, u32 words, const u32 *list, u32 nl) {
    u32 p = n >> 8, W = n & 15, H = w[0] >> 24 & 15, D = w[0] >> 20 & 15, half = w[0] >> 29 & 1, odd = w[0] >> 30 & 1;
    u32 T = 1u << (W + H + D + half);   // (a half: both, side by side in one place)
    decodes++;
    texels += T;
    if (p + T > TEXELS) { err("a decode past the room at TEXR", p, T, n, 0); return; }
    for (u32 e = 0, k; e < nl; e += k) {
        const u32 *r = list + e * DW;
        k = 1;
        if (r[0] == DRAW_GL) {
            if (!(k = r[1])) break;
            const u32 *b = r + r[27];
            if (!(r[7] & GL_F_TEX) || !b[19]) continue;
            if (meet(p, T, b[17], chain(b[19], b[18] >> 8 & 15))) err("a decode where a record in the list has its texture", p, T, b[17], b[19]);
            if ((r[7] & GL_F_XMAG) && (b[18] & 0x18) == 0x10 && meet(p, T, b[TB + XB_DETAIL], DETAIL_TEXELS))
                err("a decode where a record in the list has its detail texture", p, T, b[TB + XB_DETAIL], 0);
        } else if (r[0] == DRAW_TRI && (r[10] & 2) && meet(p, T, r[15], chain(r[12], r[16] >> 8 & 15)))
            err("a decode where a triangle in the list has its texture", p, T, r[15], r[12]);
    }
    u64 h = level(n & 0xff, w[0], w[1], words, w + 2, w + 2 + words, 1);
    if (odd) { con2[p] = h; return; }
    drop(p, p + T);
    start[p >> 6] |= 1ull << (p & 63);
    con[p] = h;
    len[p] = T;
}

// vk_tcopy(buf, runs) is being called: a copy into texture memory is recorded, its runs of words
// {first, count} behind the header
void chk_tcopy(const u32 *buf, u32 runs, u32 nl) {
    if (nl) err("a copy into texture memory with draws in the list", nl, runs, 0, 0);
    copies++;
    for (u32 i = 0; i < runs; i++)
        for (u32 j = 0; j < buf[16 + 2 * i + 1]; j++) gid[buf[16 + 2 * i] + j] = (u32)copies;
}

// A level must be at place: n8 and flags as texdec.comp's header has them, its words from index
static void want(u32 place, u32 n8, u32 flags, u32 index, u32 words, const u32 *mem, const u32 *own, u32 gen, const char *what) {
    u32 T = 1u << ((n8 & 15) + (flags >> 24 & 15) + (flags >> 20 & 15) + (flags >> 29 & 1)), key = n8 | flags;
    u32 c = (index * 0x9E3779B1u ^ key * 0x85EBCA6Bu) >> 19;
    levels++;
    if (cache[c].gen != gen || cache[c].index != index || cache[c].count != words || cache[c].key != key) {
        hashed++;
        cache[c].gen = gen; cache[c].index = index; cache[c].count = words; cache[c].key = key;
        cache[c].h = level(n8, flags, index, words, mem + index, own, 0);
    }
    if (place >= TEXELS || !(start[place >> 6] >> (place & 63) & 1)) err("nothing decoded there", place, index, flags, n8);
    else if (len[place] != T) err("another size decoded there", place, index, len[place], T);
    else if ((flags >> 30 & 1 ? con2[place] : con[place]) != cache[c].h) err(what, place, index, flags, n8);
}

// A level's words as stored (a side of 1 as 2), in raster.asm's formats (tex_fmt)
static u32 stored(u32 lw, u32 lh, u32 fmt) {
    u32 t = 1u << ((lw ? lw : 1) + (lh ? lh : 1));
    return fmt == 8 || fmt == 9 ? t : fmt == 12 || fmt == 14 ? 2 * t : t / 2;
}

// The bound texture's registers (3D and bicubic or not, 0x1005, 0x3010, 0x1011 on, 0x101E) against
// what the raster found: the place, the filter word (bits 11:8 the last level), the size, the
// detail texture's place.  tbank: a bank's words
static void bound(u32 fmt, u32 t3, u32 bc, u32 size, u32 p3010, const u32 *lv, u32 p101e, u32 place, u32 lf, u32 dims, u32 dplace, u32 detail,
                  const u32 *mem, const u32 *own, u32 tbank, u32 gen) {
    u32 W = size & 15, H = size >> 4 & 15, D = t3 ? size >> 8 & 15 : 0, last = lf >> 8 & 15, m = W > H ? W : H;
    u32 bank = p3010 >> 20 & 1, ask = t3 || bc ? 0 : size >> 12 & 15, end = 0;
    if ((dims & 0xf1ff) != (W | H << 4 | 0x100 | D << 12)) { err("another size than bound", dims, size, 0, 0); return; }
    if (!t3 && !bc) for (u32 L = 1; L <= ask && L <= m; L++) {   // the levels go to 1 x 1, or to memory's end
        if ((lv[L - 1] & 0xfffff) * 2 + (bank ^ (L & 1) ? tbank : 0) + stored(W > L ? W - L : 0, H > L ? H - L : 0, fmt) + 2 > 2 * tbank) break;
        end = L;
    }
    if (last != end) { err("another last level", last, ask, m, end); return; }
    if (bc) {
        for (u32 h = 0; h < 2; h++)
            want(place, (W - 1) | fmt << 4, H << 24 | 1u << 29 | h << 30, (h ? (p101e & 0xfffff) * 2 + (bank ? 0 : tbank) : (p3010 & 0xfffff) * 2 + (bank ? tbank : 0)),
                 stored(W - 1, H, fmt), mem, own, gen, "a bicubic half with other words");
        return;
    }
    for (u32 L = 0, p = place; L <= last; L++) {
        u32 w = W > L ? W - L : 0, h = H > L ? H - L : 0, o = (L ? lv[L - 1] : p3010) & 0xfffff;
        want(p, w | fmt << 4, h << 24 | (t3 ? D << 20 | 1u << 28 : 0), o * 2 + (bank ^ (L & 1) ? tbank : 0), stored(w, h, fmt) << D, mem, own, gen, "a level with other words");
        p += 1u << (w + h + D);
    }
    if (!detail) return;
    details++;
    want(dplace, 8 | fmt << 4, 8u << 24, (p101e & 0xfffff) * 2 + (bank ? 0 : tbank), stored(8, 8, fmt), mem, own, gen, "a detail texture with other words");
}

// raster_gl_tex is done with the k entries at r: each GL record's texture block (gfx.inc DRAW_GL)
// has its place, filter word and size.  The format is worked out from the type here too
void chk_put(const u32 *r, u32 k, const u32 *mem, const u32 *own, u32 tbank, u32 tex_gen) {
    for (u32 e = 0; e < k;) {
        const u32 *a = r + e * DW;
        if (a[0] != DRAW_GL) { e++; continue; }
        if (!a[1]) return;
        if ((a[7] & GL_F_TEX) && e + a[1] <= k && a[27] + TB <= a[1] * DW) {
            const u32 *b = a + a[27];
            u32 t = b[0], f = t & 0xf00, fmt = 0, t3 = 0, bc = 0, xm = (a[7] & GL_F_XMAG) && a[27] + TB + XB <= a[1] * DW;
            if (f == 0x500) { bc = 1; fmt = 6; }
            else {
                if (f == 0x100) { t &= 0xff; bc = 1; } else if (f == 0x200) { t &= 0xff; t3 = 1; }
                if (t) {
                    t &= ~0x30u;
                    if (t == 0x400) fmt = 6;
                    else if (t < 0x100 && !bc && !t3 && (t & 15) <= 2) fmt = (t & 15) == 2 ? 3 : 7;
                    else if (t == 3 || t == 4 || t == 5 || t == 8 || t == 9 || t == 0xc || t == 0xe) fmt = t;
                    else if (t == 6) fmt = 7;
                }
            }
            said = mix(mix(said, b[18] & (b[19] ? ~0u : 0)), b[19]);
            count();
            if (!b[19]) {
                untex++;
                if (fmt && b[1] && (b[1] & 0xff) && (b[1] & 15) < 10 && (b[1] >> 4 & 15) < 10 && !t3 && !bc) err("a record without its texture", b[0], b[1], b[3], 0);
            } else if (!fmt) err("a texture for a type that has none", b[0], b[1], b[3], 0);
            else bound(fmt, t3, bc, b[1], b[3], b + 4, xm ? b[TB + XB_101E] : 0, b[17], b[18], b[19], xm ? b[TB + XB_DETAIL] : 0, xm && (b[18] & 0x18) == 0x10,
                       mem, own, tbank, tex_gen + chk_wgen + 1);
        }
        e += a[1];
    }
}

// tex_setup has found a triangle's texture (venice JIT), from the registers themselves
void chk_find(u32 fmt, u32 t3, u32 bc, u32 size, u32 p3010, const u32 *lv, u32 p101e, u32 place, u32 lf, u32 dims, u32 dplace, const u32 *mem, const u32 *own, u32 tbank, u32 tex_gen) {
    said = mix(mix(said, lf), dims);
    tris++;
    count();
    if (!size) { size = dims & 0xff; p3010 = 0; }
    bound(fmt, t3, bc, size, p3010, lv, p101e, place, lf, dims, dplace, (lf & 0x18) == 0x10 && !bc, mem, own, tbank, tex_gen + chk_wgen + 1);
}
