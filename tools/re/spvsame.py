# tools/re/spvsame.py - do two versions of a shader do the same?  No graphics card (2026-12-28, for
# gfx/shrink.py).
#
#   python -I -X utf8 tools/re/spvsame.py OLD.spv NEW.spv [-t SECONDS, 30] [-n RUNS] [-s SEED]
#       [-j PROCESSES, 12: each with seeds of its own] [-r ROUNDS, 20000: a run's loops] [--missed]
#       [-w WORK_FOLDER, build/run/spvsame]
#
# Both modules are translated to C++ (what SPIR-V leaves open is settled the same way for both: a
# shift by its count's low bits, a division by zero gives all ones), compiled with clang-cl, and run
# on the same made-up data: the buffers, the image, the inputs, the push constants and the
# specialization constants are filled with small numbers, floats, flags and noise.  All that they
# write is compared, bit for bit (one NaN is like another).  A compute shader runs with its whole
# workgroup, a barrier being a switch between fibers; a derivative is a function of the value alone.
# A loop's rounds are counted, and a run that has too many is cut short; where only one of the two
# is, both run again with 32 times as many.  At the end it says how many of the blocks of each were
# reached (--missed: which of NEW's weren't): what wasn't reached wasn't compared.  In 30 seconds
# that is all of the small shaders, 99% of gl.vert and gl.frag, 81% of raster.comp.
import argparse, os, subprocess, sys
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__)))).replace("\\", "/")
sys.path.insert(0, ROOT + "/gfx")
import shrink as S

VS = "C:/Program Files/Microsoft Visual Studio/18/Professional/VC/Tools"
KIT, KV = "C:/Program Files (x86)/Windows Kits/10", "10.0.26100.0"
MSVC = VS + "/MSVC/14.51.36231"

HEAD = r'''
#include <windows.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>
#include <setjmp.h>
typedef uint8_t u8; typedef uint16_t u16; typedef uint32_t u32; typedef uint64_t u64;
typedef int16_t s16; typedef int32_t s32; typedef int64_t s64; typedef int8_t s8;
template<class T, int N> struct V { T v[N]; };
enum { WORDS = 1 << 12, BINDS = 8, SLOTS = 48, IMG = 32, LOG = 1 << 12 };
struct Env {
    u32 mem[BINDS][WORDS]; u16 img[BINDS][IMG][IMG][4]; u32 in[SLOTS][4], out[SLOTS][4], pc[64], spec[16];
    u32 n, log[LOG];                                    /* (which places of mem and img were written, n of them) */
};
static Env *E; static long long budget; static jmp_buf *enough;
static void barrier();
static inline void turn() { if (--budget < 0) longjmp(*enough, 1); }
template<class D, class A> static inline D bits(const A &a) {
    D d; static_assert(sizeof(D) == sizeof(A), "bitcast"); memcpy(&d, &a, sizeof d); return d; }
static inline float f_(u32 x) { return bits<float>(x); }
template<class T> static inline T sh_(T x) { return x; }
static inline u32 shl(u32 a, u32 b) { return a << (b & 31); }
static inline u64 shl(u64 a, u32 b) { return a << (b & 63); }
static inline u32 shr(u32 a, u32 b) { return a >> (b & 31); }
static inline u64 shr(u64 a, u32 b) { return a >> (b & 63); }
static inline u32 sar(u32 a, u32 b) { return s32(a) >> (b & 31); }
static inline u64 sar(u64 a, u32 b) { return s64(a) >> (b & 63); }
static inline u16 shl(u16 a, u32 b) { return a << (b & 15); }
static inline u16 shr(u16 a, u32 b) { return a >> (b & 15); }
static inline u32 shl(u32 a, u64 b) { return shl(a, u32(b)); }
static inline u64 shl(u64 a, u64 b) { return shl(a, u32(b)); }
static inline u32 shr(u32 a, u64 b) { return shr(a, u32(b)); }
static inline u64 shr(u64 a, u64 b) { return shr(a, u32(b)); }
static inline u64 sar(u64 a, u64 b) { return sar(a, u32(b)); }
template<class T> static inline T udiv(T a, T b) { return b ? T(a / b) : T(~T(0)); }
template<class T> static inline T umod(T a, T b) { return b ? T(a % b) : T(~T(0)); }
static inline u32 sdiv(u32 a, u32 b) { return !b ? ~0u : b == ~0u ? 0u - a : u32(s32(a) / s32(b)); }
static inline u64 sdiv(u64 a, u64 b) { return !b ? ~0ull : b == ~0ull ? 0ull - a : u64(s64(a) / s64(b)); }
static inline u32 smod(u32 a, u32 b) {
    if (!b || b == ~0u) return 0; s32 r = s32(a) % s32(b); return r && (r ^ s32(b)) < 0 ? r + b : r; }
static inline u32 bfu(u32 x, u32 o, u32 n) {
    return n == 0 ? 0 : n >= 32 ? x >> (o & 31) : (x >> (o & 31)) & ((1u << n) - 1); }
static inline u32 bfs(u32 x, u32 o, u32 n) {
    return n == 0 ? 0 : u32(s32(bfu(x, o, n) << (32 - n)) >> (32 - n)); }
static inline u32 f2s(float x) {
    return x != x ? 0 : x >= 2147483648.f ? 0x7fffffffu : x < -2147483648.f ? 0x80000000u : u32(s32(x)); }
static inline u32 f2u(float x) { return x != x || x <= 0 ? 0 : x >= 4294967296.f ? ~0u : u32(x); }
static inline u32 lsb(u32 x) { return x ? __builtin_ctz(x) : ~0u; }
static inline u32 msb(u32 x) { return x ? 31 - __builtin_clz(x) : ~0u; }
static inline float fmin_(float a, float b) { return b < a ? b : a; }
static inline float fmax_(float a, float b) { return a < b ? b : a; }
template<int N> static inline float dot(V<float, N> a, V<float, N> b) {
    float s = 0; for (int i = 0; i < N; i++) s += a.v[i] * b.v[i]; return s; }
template<int N> static inline float length_(V<float, N> a) { return sqrtf(dot(a, a)); }
static inline float length_(float a) { return fabsf(a); }
template<int N> static inline V<float, N> normalize_(V<float, N> a) {
    float l = sqrtf(dot(a, a)); for (int i = 0; i < N; i++) a.v[i] /= l; return a; }
static inline u32 hash(u32 a, u32 b) {
    a = (a ^ 0x9e3779b9u) * 0x85ebca6bu ^ (b + 0x7f4a7c15u) * 0xc2b2ae35u; return a ^ a >> 15; }
template<class T> static inline V<float, 4> texel(const T &c, u32 k) {
    u32 w[sizeof(T) / 4], h = k; memcpy(w, &c, sizeof c); for (u32 x : w) h = hash(h, x);
    V<float, 4> r; for (int i = 0; i < 4; i++) r.v[i] = (hash(h, i) & 255) / 255.f; return r; }
static inline float deriv(float x, float k) { return x * k + .011f; }
#define AT(b, i) E->mem[b][(i) & (WORDS - 1)]
#define PX(b, c) E->img[b][(c).v[1] & (IMG - 1)][(c).v[0] & (IMG - 1)]
static inline void note(const void *p) {
    if (E->n < LOG) E->log[E->n] = u32((const u8 *)p - (const u8 *)E); E->n++; }
#define PUT(at, x) do { auto &p_ = at; note(&p_); p_ = x; } while (0)
'''

TAIL = r'''
static u64 rs;
static inline u32 rnd() { rs ^= rs << 13; rs ^= rs >> 7; rs ^= rs << 17; return u32(rs >> 16); }
static u32 word() {                                                          /* a made-up word */
    u32 r = rnd(), x = rnd();
    switch (r & 15) {
    case 0: case 1: return 0;
    case 2: case 3: return x & 15;
    case 4: case 5: return x & 1023;
    case 6: return x & 0xffff;
    case 7: return bits<u32>(float(s32(x) >> 20) / 16.f);
    case 8: return bits<u32>(float(x & 0xffffff) / 16777216.f);
    case 9: return bits<u32>(float(s32(x) >> 24));
    case 10: return bits<u32>(1.f);
    case 11: return ~0u;
    case 12: return x & rnd() & rnd();
    case 13: return 1u << (x & 31);
    case 14: return x | rnd();
    default: return x; }
}
static float coord() {
    u32 x = rnd(); if ((x & 7) == 0) return float(s32(x) >> 12);
    return (x & 7) < 3 ? float((x >> 3) & 1023) / 1023.f : float(s32(x >> 3 & 0xffff) - 0x8000) / 64.f;
}
static Env base, a, b, *const two[2] = {&a, &b};
static struct { void (*setup)(), (*run)(); u8 *cov; int blocks; } side[2] = {
    {old_::setup, old_::run, old_::cov, sizeof old_::cov},
    {new_::setup, new_::run, new_::cov, sizeof new_::cov}};
static void *fib[GROUP + 1]; static bool done[GROUP]; static int which; static jmp_buf jb[GROUP];
static void barrier() {                                   /* the workgroup's next one that isn't done; none: back to go */
    for (int n = 0; n < GROUP; n++) {
        cur = (cur + 1) % GROUP; if (done[cur]) continue;
        enough = &jb[cur]; if (fib[cur] != GetCurrentFiber()) SwitchToFiber(fib[cur]);
        return;
    }
    SwitchToFiber(fib[GROUP]);
}
static void CALLBACK fiber(void *p) {
    int k = int(intptr_t(p));
    for (;;) { if (!setjmp(jb[k])) side[which].run(); done[k] = true; barrier(); }
}
static bool same(const u32 *x, const u32 *y, size_t n, bool fl) {
    for (size_t i = 0; i < n; i++) if (x[i] != y[i] && !(fl && (x[i] & 0x7fffffff) > 0x7f800000
        && (y[i] & 0x7fffffff) > 0x7f800000)) return false;
    return true;
}
static int go(int w, Env *e, int times = 1) {              /* 1: ended at too many rounds */
    if (GROUP > 1) *e = base;
    e->n = 0; memset(e->out, 0, sizeof e->out);
    which = w; E = e; budget = (long long)ROUNDS * times; side[w].setup();
    cur = 0;
    if (GROUP > 1) { memset(done, 0, sizeof done); cur = GROUP - 1; barrier(); return budget < 0; }
    enough = &jb[0]; if (setjmp(jb[0])) return 1;
    side[w].run(); return 0;
}
int main(int argc, char **argv) {
    long long n = atoll(argv[1]), bad = 0, cut = 0, r = 0;
    u64 seed = strtoull(argv[2], 0, 0); double most = argc > 3 ? atof(argv[3]) : 45;
    ULONGLONG t0 = GetTickCount64();
    if (GROUP > 1) {
        fib[GROUP] = ConvertThreadToFiber(0);
        for (int i = 0; i < GROUP; i++) fib[i] = CreateFiberEx(1 << 16, 1 << 20, 0, fiber, (void *)intptr_t(i));
    }
    for (; r < n && (r & 255 || GetTickCount64() - t0 < most * 1000); r++) {
        rs = (seed + r) * 0x9e3779b97f4a7c15ull | 1; for (int i = 0; i < 8; i++) rnd();
        if (GROUP > 1 || !(r & 63)) {                       /* all of it anew, or some words more, most in the record's header */
            for (auto &m : base.mem) for (u32 &x : m) x = word();
            for (u32 &x : base.pc) x = rnd() & 3 ? rnd() & 255 : word();
            for (auto &i : base.img) for (auto &y : i) for (auto &x : y) for (u16 &c : x) c = u16(word());
            if (GROUP == 1) a = base, b = base;
        } else for (int k = 0; k < 32; k++) {
            u32 m = k < 28 ? 1 : rnd() % BINDS;
            u32 i = (k < 24 ? base.pc[0] + rnd() % 48 : rnd()) & (WORDS - 1);
            a.mem[m][i] = b.mem[m][i] = base.mem[m][i] = word();
        }
        for (int s = 0; s < SLOTS; s++) for (u32 &x : base.in[s])
            x = INT_SLOT(s) ? (rnd() & 1 ? rnd() & 63 : word()) : bits<u32>(coord());
        SPECS
        if (rnd() & 1) {                                    /* (gl.frag counts pixels from there) */
            base.in[38][0] = bits<u32>(1279.5f - (rnd() & 31)); base.in[38][1] = bits<u32>(1023.5f - (rnd() & 7));
        }
        if (GROUP == 1) for (Env *e : two) {
            memcpy(e->in, base.in, sizeof base.in); memcpy(e->spec, base.spec, sizeof base.spec);
        }
        int ca = go(0, &a), cb = go(1, &b);
        if (ca != cb) { a = base; b = base; ca = go(0, &a, 32); cb = go(1, &b, 32); }  /* (a loop that one has unrolled) */
        cut += ca;
        const char *what = ca != cb ? "a loop's rounds" : 0; int slot = -1;
        if (GROUP > 1 || a.n > LOG || b.n > LOG) {
            if (!what && !ca && (memcmp(a.mem, b.mem, sizeof a.mem) || memcmp(a.img, b.img, sizeof a.img)))
                what = "memory";
        } else if (!ca) for (Env *e : two) for (u32 k = 0; k < e->n; k++)
            if (*(u16 *)((u8 *)&a + e->log[k]) != *(u16 *)((u8 *)&b + e->log[k])) what = "memory";
        if (!what && !ca) for (int s = 0; s < SLOTS && !what; s++)
            if (!same(a.out[s], b.out[s], 4, !INT_SLOT(s))) { what = "an output"; slot = s; }
        if (what && bad++ < 8) {
            printf("  seed %lld: %s differs", (long long)(seed + r), what);
            if (slot >= 0) {
                printf(" (%d):", slot);
                for (int c = 0; c < 4; c++) printf(" %08x/%08x", a.out[slot][c], b.out[slot][c]);
            } else if (ca == cb) for (int m = 0, k = 0; m < BINDS; m++) for (int i = 0; i < WORDS && k < 4; i++) {
                if (a.mem[m][i] == b.mem[m][i]) continue;
                printf(" [%d][%d] %08x/%08x", m, i, a.mem[m][i], b.mem[m][i]); k++;
            }
            printf("\n");
        }
        if (GROUP == 1 && a.n + b.n) {                      /* what was written, back as it was */
            if (a.n > LOG || b.n > LOG || what) a = base, b = base;
            else for (Env *e : two) for (u32 k = 0; k < e->n; k++) for (Env *f : two)
                memcpy((u8 *)f + e->log[k], (u8 *)&base + e->log[k], e->log[k] < sizeof base.mem ? 4 : 2);
        }
    }
    printf("%lld %lld %lld ", r, bad, cut);
    for (auto &s : side) { for (int i = 0; i < s.blocks; i++) putchar(48 + s.cov[i]); putchar(32); }
    return bad != 0;
}
'''

# BuiltIn -> a slot of in[] or out[]; those below 32 are the Locations'.  Position, PointSize,
# ClipDistance,
# CullDistance, FragCoord, PointCoord, FrontFacing, SampleId, SampleMask, VertexIndex,
# NumWorkgroups, WorkgroupId
BUILTIN = {0: 32, 1: 33, 3: 34, 4: 35, 15: 38, 16: 39, 17: 40, 18: 41, 20: 42, 42: 43, 24: 45, 26: 46}
INTS = {40, 41, 42, 43, 45, 46}

SIGN = {"u16": "s16", "u32": "s32", "u64": "s64", "u8": "s8"}
CMP = {"Equal": "==", "NotEqual": "!=", "LessThan": "<", "LessThanEqual": "<=", "GreaterThan": ">",
       "GreaterThanEqual": ">="}
BIN = {"OpIAdd": "a + b", "OpISub": "a - b", "OpIMul": "a * b", "OpBitwiseAnd": "a & b",
       "OpBitwiseOr": "a | b", "OpBitwiseXor": "a ^ b", "OpFAdd": "a + b",
       "OpFSub": "a - b", "OpFMul": "a * b", "OpFDiv": "a / b", "OpLogicalAnd": "a && b", "OpLogicalOr": "a || b", "OpLogicalEqual": "a == b",
       "OpLogicalNotEqual": "a != b", "OpShiftLeftLogical": "shl(a, b)", "OpShiftRightLogical": "shr(a, b)", "OpShiftRightArithmetic": "sar(a, b)",
       "OpUDiv": "udiv(a, b)", "OpUMod": "umod(a, b)", "OpSDiv": "sdiv(a, b)", "OpSMod": "smod(a, b)", "OpNot": "~a", "OpSNegate": "0 - a", "OpFNegate": "-a",
       "OpLogicalNot": "!a", "OpBitCount": "__builtin_popcount(a)", "OpConvertFToS": "f2s(a)", "OpConvertFToU": "f2u(a)", "OpDPdxFine": "deriv(a, .37f)",
       "OpDPdyFine": "deriv(a, .73f)", "OpDPdx": "deriv(a, .37f)", "OpDPdy": "deriv(a, .73f)", "OpFwidth": "deriv(a, .9f)"}
EXT = {"Ceil": "ceilf(a)", "Exp": "expf(a)", "Exp2": "exp2f(a)", "FAbs": "fabsf(a)",
       "FClamp": "fmin_(fmax_(a, b), c)", "FMax": "fmax_(a, b)", "FMin": "fmin_(a, b)",
       "FMix": "a * (1.f - c) + b * c", "FindILsb": "lsb(a)", "FindUMsb": "msb(a)", "Floor": "floorf(a)", "Fract": "a - floorf(a)", "Log2": "log2f(a)", "Pow": "powf(a, b)",
       "Round": "nearbyintf(a)", "RoundEven": "nearbyintf(a)", "Trunc": "truncf(a)", "Sqrt": "sqrtf(a)", "SAbs": "s32(a) < 0 ? 0 - a : a", "SClamp": "u32(min(max(s32(a), s32(b)), s32(c)))",
       "SMax": "u32(max(s32(a), s32(b)))", "SMin": "u32(min(s32(a), s32(b)))", "UMax": "max(a, b)", "UMin": "min(a, b)", "UClamp": "min(max(a, b), c)", "Sin": "sinf(a)", "Cos": "cosf(a)",
       "InverseSqrt": "1.f / sqrtf(a)", "SSign": "u32(s32(a) > 0) - u32(s32(a) < 0)", "FSign": "float(a > 0) - float(a < 0)", "Step": "b < a ? 0.f : 1.f"}


class Cpp:
    """a module as C++, in a namespace of its own"""
    def __init__(s, m, name):
        s.m, s.name, s.out, s.dec, s.mem, s.t = m, name, [], {}, {}, {}
        s.d = m.defs()
        for i in m.glob:
            if i.op == "OpDecorate": s.dec.setdefault(i.w[0], {})[i.w[1]] = i.w[2:]
            if i.op == "OpMemberDecorate":
                s.mem.setdefault(i.w[0], {}).setdefault(i.w[1], {})[i.w[2]] = i.w[3:]
        s.group = 1
        for i in m.glob:
            if i.op == "OpExecutionMode" and i.w[1] == 17:
                s.group = i.w[2] * i.w[3] * i.w[4]
                s.size = i.w[2:5]

    def ty(s, t):
        i = s.d[t]; o = i.op
        if o == "OpTypeInt": return "u%d" % i.w[0]
        if o == "OpTypeFloat": assert i.w[0] == 32; return "float"
        if o == "OpTypeBool": return "bool"
        if o == "OpTypeVoid": return "void"
        if o in ("OpTypeVector", "OpTypeMatrix"): return "V<%s, %d>" % (s.ty(i.w[0]), i.w[1])
        if o == "OpTypeArray": return "V<%s, %d>" % (s.ty(i.w[0]), s.d[i.w[1]].w[0])
        if o == "OpTypeStruct": return "S%d" % t
        if o == "OpTypePointer": return s.ty(i.w[1]) + " *"
        if o in ("OpTypeImage", "OpTypeSampledImage"): return "int"
        raise ValueError(o)

    def memory(s, x):
        """is id x a pointer into a buffer or the push constants?  (what the word's place is of)"""
        i = s.d[x]
        return i.type and s.d[i.type].op == "OpTypePointer" and s.d[i.type].w[0] in (2, 9, 12)

    def words(s, t):
        """a value's words in a buffer: how many (its type of 32-bit parts)"""
        i = s.d[t]
        if i.op == "OpTypeVector": return i.w[1] * s.words(i.w[0])
        assert i.op in ("OpTypeInt", "OpTypeFloat") and i.w[0] in (32, 64), i.op
        return i.w[0] // 32

    def binding(s, x):
        i = s.d[x]
        while i.op in ("OpAccessChain", "OpInBoundsAccessChain"): i = s.d[i.w[0]]
        return -1 if s.d[i.type].w[0] == 9 else s.dec[i.id][33][0]

    def each(s, ty, f):
        """a statement for each part of a value of that type: f(part's suffix)"""
        n = s.d[ty].w[1] if s.d[ty].op == "OpTypeVector" else 0
        return " ".join(f(".v[%d]" % k) for k in range(n)) if n else f("")

    def part(s, x, k): return "r%d%s" % (x, k if s.d[s.d[x].type].op == "OpTypeVector" else "")

    def expr(s, i):
        """the statement for an instruction with a result"""
        o, r, w, d = i.op, "r%d" % i.id, i.w, s.d
        t = s.ty(i.type)
        if o in ("OpSelect",):
            return s.each(i.type, lambda k: "%s%s = %s ? %s : %s;" % (r, k, s.part(w[0], k), s.part(w[1], k),
                                                            s.part(w[2], k)))
        if o in ("OpCompositeExtract", "OpCompositeInsert"):
            v = w if o == "OpCompositeExtract" else w[1:]
            at = ""; c = d[d[v[0]].type]
            for k in v[1:]:
                at += ".m%d" % k if c.op == "OpTypeStruct" else ".v[%d]" % k
                c = d[c.w[k] if c.op == "OpTypeStruct" else c.w[0]]
            return "%s = r%d%s;" % (r, v[0],
                                    at) if o == "OpCompositeExtract" else "%s = r%d; %s%s = r%d;" % (r, v[0],
                                                            r, at, w[0])
        if o in ("OpCompositeConstruct", "OpConstantComposite", "OpSpecConstantComposite"):
            c = d[i.type]
            if c.op == "OpTypeStruct": return " ".join("%s.m%d = r%d;" % (r, k, x) for k, x in enumerate(w))
            out, k = [], 0
            for x in w:
                y = d[d[x].type]
                if c.op == "OpTypeVector" and y.op == "OpTypeVector":
                    for q in range(y.w[1]): out.append("%s.v[%d] = r%d.v[%d];" % (r, k, x, q)); k += 1
                else: out.append("%s.v[%d] = r%d;" % (r, k, x)); k += 1
            return " ".join(out)
        if o == "OpVectorShuffle":
            n = d[d[w[0]].type].w[1]
            return " ".join("%s.v[%d] = r%d.v[%d];" % (r, k, w[0] if x < n else w[1], x if x < n else x - n)
                            for k, x in enumerate(w[2:]) if x != 0xffffffff)
        if o == "OpBitcast": return "%s = bits<%s>(r%d);" % (r, t, w[0])
        if o in ("OpCopyObject",): return "%s = r%d;" % (r, w[0])
        if o in ("OpUndef", "OpConstantNull"): return "memset((void *)&%s, 0, sizeof %s);" % (r, r)
        if o == "OpVectorTimesScalar":
            return s.each(i.type, lambda k: "%s%s = r%d%s * r%d;" % (r, k, w[0], k, w[1]))
        if o == "OpMatrixTimesVector":
            n = d[d[w[0]].type].w[1]
            return s.each(i.type, lambda k: "%s%s = %s;" % (r, k, " + ".join("r%d.v[%d]%s * r%d.v[%d]"
                                                            % (w[0], q, k, w[1], q) for q in range(n))))
        if o == "OpDot": return "%s = dot(r%d, r%d);" % (r, w[0], w[1])
        if o in ("OpAny", "OpAll"):
            return "%s = %s;" % (r, (" || " if o == "OpAny" else " && ").join("r%d.v[%d]" % (w[0], k)
                                                            for k in range(d[d[w[0]].type].w[1])))
        if o == "OpGroupNonUniformAll": return "%s = r%d;" % (r, w[1])
        e = d[i.type].w[0] if d[i.type].op == "OpTypeVector" else i.type
        et = s.ty(e); src = None
        if w and i.ref[-1] and d.get(w[-1]) is not None and d[w[-1]].type:
            q = d[d[w[-1]].type]; src = s.ty(q.w[0] if q.op == "OpTypeVector" else d[w[-1]].type)
        if o in ("OpBitFieldUExtract", "OpBitFieldSExtract"):
            return s.each(i.type, lambda k: "%s%s = %s(%s, r%d, r%d);" % (r, k, "bfu" if "U" in o else "bfs",
                                                            s.part(w[0], k), w[1], w[2]))
        if o == "OpSConvert": f = "%s(%s(%s(a)))" % (et, SIGN[et], SIGN[src])
        elif o == "OpUConvert": f = "%s(a)" % et
        elif o == "OpConvertSToF": f = "float(%s(a))" % SIGN[src]
        elif o == "OpConvertUToF": f = "float(a)"
        elif o in BIN: f = BIN[o]
        elif o == "OpExtInst":
            n = S.G.ext[w[1]]; w = w[2:]
            if n == "Cross":
                return " ".join("%s.v[%d] = r%d.v[%d] * r%d.v[%d] - r%d.v[%d] * r%d.v[%d];" % (r, k, w[0], (k
                                                            + 1) % 3, w[1], (k + 2) % 3, w[1], (k + 1) % 3,
                                                            w[0], (k + 2) % 3) for k in range(3))
            if n in ("Length", "Normalize"): return "%s = %s_(r%d);" % (r, n.lower(), w[0])
            f = EXT[n]
        else:
            for p in ("OpFOrd", "OpFUnord", "OpI", "OpU", "OpS"):
                if o.startswith(p) and o[len(p):] in CMP:
                    c = CMP[o[len(p):]]; g = SIGN.get(src, src) if p == "OpS" else src
                    f = "%s(a) %s %s(b)" % (g, c, g)
                    if p == "OpFUnord" and c != "!=": f = "a != a || b != b || a %s b" % c
                    if p == "OpFOrd" and c == "!=": f = "a == a && b == b && a != b"
                    break
            else: raise ValueError(o)
        def part(k):
            a = "".join("const auto &%s = %s; " % (n, s.part(x, k)) for n, x in zip("abc", w))
            return "{ %s%s%s = %s(%s); }" % (a, r, k, et, f)
        return s.each(i.type, part)

    def chain(s, i):
        """an access chain: a word's place in a buffer, or a pointer"""
        d, base = s.d, i.w[0]
        x = d[base]; t = d[d[x.type].w[1]]
        if s.memory(i.id):
            at = ["0" if x.op == "OpVariable" else "r%d" % base]
            for k in i.w[1:]:
                if t.op == "OpTypeStruct":
                    n = d[k].w[0]; at.append("%d" % (s.mem[t.id][n][35][0] // 4)); t = d[t.w[n]]
                elif t.op in ("OpTypeRuntimeArray", "OpTypeArray"):
                    at.append("r%d * %d" % (k, s.dec[t.id][6][0] // 4))
                    t = d[t.w[0]]
                else: at.append("r%d" % k); t = d[t.w[0]]
            return "r%d = %s;" % (i.id, " + ".join(at))
        at = "(*r%d)" % base
        for k in i.w[1:]:
            if t.op == "OpTypeStruct": n = d[k].w[0]; at += ".m%d" % n; t = d[t.w[n]]
            else:
                n = d[t.w[1]].w[0] if t.op == "OpTypeArray" else t.w[1]
                at += ".v[r%d %% %d]" % (k, n); t = d[t.w[0]]
        return "r%d = &%s;" % (i.id, at)

    def statement(s, f, b, i):
        o, r, w, d = i.op, "r%d" % i.id, i.w, s.d

        def goto(x):
            to = next(y for y in f.blocks if y.id == x)
            ph = [p for p in to.ins if p.op == "OpPhi"]
            v = [(p.id, p.w[p.w[1::2].index(b.id) * 2], p.type) for p in ph]
            return "{ %s%s goto b%d; }" % ("".join("%s t%d = r%d; " % (s.ty(t), p, x_) for p, x_, t in v),
                                           "".join("r%d = t%d; " % (p, p) for p, x_, t in v), x)
        if o in ("OpPhi", "OpVariable", "OpSelectionMerge", "OpBeginInvocationInterlockEXT",
                 "OpEndInvocationInterlockEXT", "OpNop"):
            return ""
        if o == "OpLoopMerge": return "turn();"
        if o == "OpBranch": return goto(w[0])
        if o == "OpBranchConditional": return "if (r%d) %s else %s" % (w[0], goto(w[1]), goto(w[2]))
        if o == "OpSwitch":
            return "switch (r%d) { %s default: %s }" % (w[0], " ".join("case %du: %s" % (w[k], goto(w[k
                                                            + 1])) for k in range(2, len(w), 2)), goto(w[1]))
        if o == "OpReturn": return "return;"
        if o == "OpReturnValue": return "return r%d;" % w[0]
        if o == "OpUnreachable": return "abort();"
        if o in ("OpAccessChain", "OpInBoundsAccessChain"): return s.chain(i)
        if o == "OpLoad":
            t = d[i.type]
            if t.op in ("OpTypeImage", "OpTypeSampledImage"): return "%s = %d;" % (r, s.binding(w[0]))
            if s.memory(w[0]):
                b_ = s.binding(w[0]); n = s.words(i.type)
                return "{ u32 w_[%d]; for (u32 k = 0; k < %d; k++) w_[k] = %s; memcpy((void *)&%s, w_, %d); }" % (n, n, "E->pc[(r%d + k) & 63]" % w[0] if b_ < 0 else "AT(%d, r%d + k)" % (b_, w[0]), r, n * 4)
            return "%s = *r%d;" % (r, w[0])
        if o == "OpStore":
            if s.memory(w[0]):
                n = s.words(d[w[1]].type)
                return "{ u32 w_[%d]; memcpy(w_, &r%d, %d); for (u32 k = 0; k < %d; k++) PUT(AT(%d, r%d + k), w_[k]); }" % (n, w[1], n * 4, n, s.binding(w[0]), w[0])
            return "*r%d = r%d;" % (w[0], w[1])
        if o.startswith("OpAtomic"):
            p = "AT(%d, r%d)" % (s.binding(w[0]), w[0]) if s.memory(w[0]) else "(*r%d)" % w[0]
            v = "r%d" % w[3]
            n = {"OpAtomicExchange": v, "OpAtomicIAdd": "%s + %s" % (r, v), "OpAtomicOr": "%s | %s" % (r, v),
                 "OpAtomicSMin": "u32(min(s32(%s), s32(%s)))" % (r, v),
                 "OpAtomicUMin": "min(%s, %s)" % (r, v), "OpAtomicUMax": "max(%s, %s)" % (r, v)}[o]
            return ("%s = %s; PUT(%s, (%s));" if s.memory(w[0]) else "%s = %s; %s = %s;") % (r, p, p, n)
        if o == "OpArrayLength":
            t = d[d[d[w[0]].type].w[1]]
            return "%s = %d;" % (r, 4096 // (s.dec[t.w[w[1]]][6][0] // 4))
        if o == "OpImageRead":
            n = d[i.type].w[1]
            return " ".join("%s.v[%d] = PX(r%d, r%d)[%d];" % (r, k, w[0], w[1], k) for k in range(n))
        if o == "OpImageWrite":
            n = d[d[w[2]].type].w[1]; f_ = s.ty(d[d[w[2]].type].w[0]) == "float"
            return " ".join("PUT(PX(r%d, r%d)[%d], u16(%s));" % (w[0], w[1], k, "f2u(r%d.v[%d] * 65535.f)"
                                                            % (w[2], k) if f_ else "r%d.v[%d]" % (w[2], k))
                                                            for k in range(n))
        if o == "OpImage": return "%s = r%d;" % (r, w[0])
        if o in ("OpImageFetch", "OpImageSampleExplicitLod", "OpImageSampleImplicitLod"):
            return "%s = texel(r%d, %d);" % (r, w[1], o == "OpImageFetch")
        if o == "OpImageQuerySizeLod": return "%s.v[0] = 2048; %s.v[1] = 2048;" % (r, r)
        if o == "OpControlBarrier": return "{ Own o_; own(o_, true); barrier(); own(o_, false); }"
        if o == "OpMemoryBarrier": return ""
        if o == "OpFunctionCall":
            return "%sf%d(%s);" % ("" if s.ty(i.type) == "void" else r + " = ", w[0], ", ".join("r%d" % x
                                                            for x in w[1:]))
        return s.expr(i)

    def place(s, k):
        """block k: its function and what it has"""
        for n, f in enumerate(s.m.fns):
            if k < len(f.blocks):
                return "function %d block %d of %d: %s" % (n, k, len(f.blocks), " ".join(i.op[2:] + "(%s)"
                                                            % ",".join(str(s.d[x].w[0]) for x in i.ids()
                                                            if x in s.d and s.d[x].op == "OpConstant")
                                                            for i in f.blocks[k].ins)[:200])
            k -= len(f.blocks)

    def text(s):
        m, d, out = s.m, s.d, []
        put = out.append
        put("namespace %s {" % s.name)
        n = sum(len(f.blocks) for f in m.fns); put("static u8 cov[%d];" % n)
        up, ins, outs, own = [], [], [], []
        for i in m.glob:
            if i.op == "OpTypeStruct" and all(d[x].op != "OpTypeRuntimeArray" for x in i.w):
                put("struct S%d { %s };" % (i.id, " ".join("%s m%d;" % (s.ty(x), k) for k,
                                                           x in enumerate(i.w))))
            elif i.op in ("OpConstant", "OpSpecConstant"):
                t = s.ty(i.type); v = i.w[0] | (i.w[1] << 32 if len(i.w) > 1 else 0)
                if i.op == "OpSpecConstant":
                    put("static %s r%d;" % (t, i.id))
                    up.append("r%d = bits<%s>(E->spec[%d]);" % (i.id, t, s.dec[i.id][1][0]))
                elif t == "float": put("static const float r%d = f_(%du);" % (i.id, v))
                else: put("static const %s r%d = %s(%dull);" % (t, i.id, t, v))
            elif i.op in ("OpConstantTrue", "OpConstantFalse"):
                put("static const bool r%d = %d;" % (i.id, i.op == "OpConstantTrue"))
            elif i.op in ("OpConstantComposite", "OpSpecConstantComposite", "OpConstantNull", "OpUndef"):
                put("static %s r%d;" % (s.ty(i.type), i.id))
                up.append(s.expr(i))
            elif i.op == "OpSpecConstantOp":
                g = S.G.ops[i.w[0]]["opname"]
                put("static %s r%d;" % (s.ty(i.type), i.id))
                up.append(s.expr(S.Ins(g, i.type, i.id, i.w[1:], i.ref[1:])))
            elif i.op == "OpVariable" and not s.memory(i.id):
                t = d[i.type]; k = t.w[0]; c = s.ty(t.w[1])
                put("static %s x%d; static %s *const r%d = &x%d;" % (c, i.id, c, i.id, i.id))
                if len(i.w) > 1: ins.append("x%d = r%d;" % (i.id, i.w[1]))
                elif k in (4, 6):
                    (ins if k == 6 else up).append("memset((void *)&x%d, 0, sizeof x%d);" % (i.id, i.id))
                if k in (1, 3, 6): own.append((c, i.id))
                if k in (1, 3) and c != "int":
                    dst = ins if k == 1 else outs; st = d[t.w[1]]
                    def move(e, slot, ty_):
                        cp = "for (u32 k = 0; k < sizeof %s / 4; k++) ((u32 *)&%s)[k] = E->in[%d + k / 4][k %% 4];" % (e, e, slot) if k == 1 else "for (u32 k = 0; k < sizeof %s / 4; k++) E->out[%d + k / 4][k %% 4] = ((u32 *)&%s)[k];" % (e, slot, e)
                        dst.append("%s = E->in[%d][0] & 1;" % (e, slot) if s.ty(ty_) == "bool" else cp)
                    if st.op == "OpTypeStruct":
                        for q, x in enumerate(st.w):
                            move("x%d.m%d" % (i.id, q), BUILTIN[s.mem[st.id][q][11][0]], x)
                    else:
                        dc = s.dec[i.id]; bi = dc[11][0] if 11 in dc else None
                        if bi in (26, 27, 28, 29): dst.append("builtin(%d, (u32 *)&x%d);" % (bi, i.id))
                        else: move("x%d" % i.id, dc[30][0] if bi is None else BUILTIN[bi], t.w[1])
        # (what each of a workgroup has for itself)
        put("struct Own { %s };" % " ".join("%s x%d;" % c for c in own))
        put("static void own(Own &o, bool keep) { %s }" % " ".join("if (keep) o.x%d = x%d; else x%d = o.x%d;"
                                                            % ((x,) * 4) for c, x in own))
        put("static void setup() { %s }" % "\n  ".join(up))
        size = getattr(s, "size", [1, 1, 1])
        put("static void builtin(int k, u32 *x) { u32 l[3] = {cur_ %% %du, cur_ / %du %% %du, cur_ / %du}; if (k == 29) { *x = cur_; return; } for (int c = 0; c < 3; c++) x[c] = k == 26 ? E->in[46][c] & 127 : k == 27 ? l[c] : (E->in[46][c] & 127) * (c == 0 ? %du : c == 1 ? %du : %du) + l[c]; }"
            % (size[0], size[0], size[1], size[0] * size[1], *size))
        head = lambda f: "static %s f%d(%s)" % (s.ty(f.head.type), f.id, ", ".join("%s r%d" % (s.ty(p.type),
                                                            p.id) for p in f.params))
        for f in m.fns: put(head(f) + ";")
        at = 0
        for f in m.fns:
            put(head(f) + " {")
            for b in f.blocks:
                for i in b.ins:
                    if i.op == "OpVariable":
                        c = s.ty(d[i.type].w[1])
                        put("  %s x%d; memset((void *)&x%d, 0, sizeof x%d); %s *r%d = &x%d;" % (c, i.id, i.id,
                                                            i.id, c, i.id, i.id))
                    elif i.id and s.ty(i.type) != "void":
                        put("  %s r%d;" % ("u32" if s.memory(i.id) else s.ty(i.type), i.id))
            for n_, b in enumerate(f.blocks):
                put(" %scov[%d] = 1;" % ("b%d: " % b.id if n_ or True else "", at)); at += 1
                for i in b.ins:
                    x = s.statement(f, b, i)
                    if x: put("  " + x)
            put("}")
        main = next(i.w[1] for i in m.glob if i.op == "OpEntryPoint")
        put("static void run() { %s\n f%d();\n %s }" % ("\n  ".join(ins), main, "\n  ".join(outs)))
        put("}")
        return "\n".join(out)


def compiled(text, path):
    """The C++ text as path, an .exe or a .dll, its source and object file beside it -> path"""
    base = os.path.splitext(path)[0]
    open(base + ".cpp", "w", encoding="utf-8", newline="\n").write(text)
    inc = [MSVC + "/include", *(KIT + "/Include/%s/%s" % (KV, x) for x in ("ucrt", "um", "shared"))]
    lib = [MSVC + "/lib/x64", *(KIT + "/Lib/%s/%s/x64" % (KV, x) for x in ("ucrt", "um"))]
    r = subprocess.run([VS + "/Llvm/x64/bin/clang-cl.exe", "/nologo", "/O1", "/MT", "/GS-", "-w",
                        "-march=x86-64-v3", "/clang:-ffp-contract=off", *["-I" + x for x in inc],
                        *(["/LD"] if path.endswith(".dll") else []), base + ".cpp", "/Fe" + path,
                        "/Fo" + base + ".obj", "/link", "/stack:16777216", *["/libpath:" + x for x in lib]],
                       capture_output=True, text=True, errors="replace")
    if r.returncode: sys.exit((r.stdout + r.stderr)[:4000])
    return path


def main():
    p = argparse.ArgumentParser()
    p.add_argument("old")
    p.add_argument("new")
    p.add_argument("-n", type=int, default=10 ** 9)
    p.add_argument("-s", type=int, default=1)
    p.add_argument("-w", default=ROOT + "/build/run/spvsame")
    p.add_argument("-t", type=float, default=30, help="seconds at most")
    p.add_argument("-r", type=int, default=20000, help="a run's loop rounds")
    p.add_argument("-j", type=int, default=12, help="processes, each with seeds of its own")
    p.add_argument("--missed", action="store_true", help="name the blocks of NEW that weren't reached")
    a = p.parse_args()
    S.G = S.Grammar(); os.makedirs(a.w, exist_ok=True)
    name = os.path.splitext(os.path.basename(a.new))[0]
    A, B = (Cpp(S.Module(open(x, "rb").read()), n) for x, n in ((a.old, "old_"), (a.new, "new_")))
    assert A.group == B.group
    # the specialization constants, by their numbers in gfx/layout.py: the frame buffer's size,
    # samples, and masks that are all ones or a few bits
    spec = "for (int i = 0; i < 16; i++) base.spec[i] = rnd() & 3 ? ~0u : rnd(); { static const u32 n_[4] = {0, 4, 8, 16}; base.spec[0] = 1280; base.spec[1] = 1024; base.spec[2] = n_[rnd() & 3]; if (rnd() & 1) base.spec[5] = n_[rnd() & 3]; }"
    ints = {x for x in INTS} | {k for c in (A, B) for i in c.m.glob if i.op == "OpVariable"
                                and 30 in c.dec.get(i.id, {}) and "float" not in c.ty(c.d[i.type].w[1])
                                for k in c.dec[i.id][30]}
    text = HEAD + "enum { GROUP = %d, ROUNDS = %d };\nstatic int cur;\n#define cur_ u32(cur)\n" % (A.group,
                                                            a.r * A.group)
    text += "static inline bool INT_SLOT(int s) { return 0x%xull >> s & 1; }\n" % sum(1 << x for x in ints)
    text += A.text() + "\n" + B.text() + TAIL.replace("SPECS", spec)
    exe = compiled(text, a.w + "/%s.exe" % name)
    ps = [subprocess.Popen([exe, str(a.n), str(a.s + k * 10 ** 7), str(a.t)], stdout=subprocess.PIPE,
                           text=True) for k in range(a.j)]
    runs, blocks, said = [0] * 3, [[], []], []
    for p in ps:
        out = p.communicate()[0].splitlines()
        if p.returncode not in (0, 1): sys.exit("%s: stopped with %#x" % (name, p.returncode & 0xffffffff))
        w = out[-1].split()
        runs = [x + int(y) for x, y in zip(runs, w)]
        blocks = [b + [x] for b, x in zip(blocks, w[3:])]
        said += out[:-1]
    hit = [[max(c) == "1" for c in zip(*b)] for b in blocks]
    print("\n".join(said[:12] + ["%s: %d runs, %d differ, %d cut short; blocks reached: %s" % (name, *runs,
                                                            ", ".join("%d of %d" % (sum(h), len(h))
                                                            for h in hit))]))
    if a.missed: print("not reached:", *[B.place(k) for k, h in enumerate(hit[1]) if not h], sep="\n  ")
    return runs[1] != 0


if __name__ == "__main__": sys.exit(main())
