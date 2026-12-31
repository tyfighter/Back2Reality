// tracescan.c -- tracescan.exe: find things in an MPG trace at disk speed, with no replay.
//
//   tracescan TRACE [--tag LIST] [--min N] [--big] [--colormaps] [--vc[=LO-HI]] [--mpg] [--words N]
//                   [--from BYTE] [--to BYTE] [--limit N] [--summary]
//
// What it answers: where in a long session did this happen?  A trace can be 15 GB, and repipe takes
// an hour over one because it runs the CP and the GEs; most questions ("when did this program load
// its colormap?", "where are the big images?") only need the FIFO commands themselves, and those
// are in the file as they are.  The bug that prompted this was found in seconds this way
// (2026-11-06).  Every position printed is a byte offset in the trace, for --from / --to, for
// getest -r's stop position, or for cutting the trace.
//
// The trace (sys/mpg.asm, docs/re-mpg.md): 8-byte records, little-endian,
//     u32  kind << 28 | be << 24 | offset (24 bits)      u32 data
// kind 1 FIFO store, 2 register write, 3 register read, 4 VC bus write, 5 VC bus read, 6 GE MPG-side
// store (offset = register | high word << 8), 7 GEF interrupt, 8 3-way special write.
//
// A command, as tools/re/repipe/pipe.c and mpgtrace.py group them: a kind 1 record with a non-zero
// tag starts one (tag = offset >> 3, 10 bits: 0x000-0x0FF u.lo, 0x100-0x1FF u.hi, 0x200-0x2FF p.lo,
// 0x300-0x3FF p.hi), its own data word is its first word, and every later kind 1 record with tag 0
// joins it, whatever other kinds come between.  The length printed counts all of them.
//
// What this can't see (it runs no CP): OpenGL's in-band batches.  A data word that reaches an idle
// CP is a command, its low 10 bits the tag (GUESS: docs/re-cp.md), so those commands sit inside the
// tag-0 words of whatever came before (p.hi FC's IDMA restores, 3-way transfers) and are counted in
// its length.  Only the CP knows where a handler ends.  repipe --cmdseq tells them apart, slowly.
//
// Listing lines (only what is selected; with nothing selected, every command and VC write):
//     BYTE  u.lo E7  WORDS  w w w ...      a command, at its first record; its first words
//     BYTE  vc ADDR  VALUE                 a VC bus write by the CPU
//     BYTE  mpg REG  VALUE [hi]            a GE MPG-side store (the GE's own colormap and display-ID
//                                          loads reach the DG2 this way, registers 0x41 / 0x42)
//     BYTE  RESET                          an MPG RESET (register 0x008, bit 0): always in a listing,
//                                          one line for a run of them
// A VC or MPG-side line inside a long command comes after that command's line: the command can only
// be printed once its length is known (they are held back in order, up to 64K of them).
//
// Selecting:
//     --tag LIST     commands of these tags: comma-separated, each hex (E7 = 0x0E7, u.lo E7; 18B =
//                    u.hi 8B) or named (u.hi:8B)
//     --min N        commands of at least N words (with --tag: both must hold)
//     --big          --min 1024: the big image commands, whatever their tag
//     --colormaps    --tag E7,E8 (u.lo E7 venInstallColormap / venStoreColors, u.lo E8 venStoreColors:
//                    docs/re/commands.md); --mpg shows what the GEs then write to the DG2
//     --vc[=LO-HI]   VC bus writes, optionally of this address range (hex)
//     --mpg          GE MPG-side stores to 0x41 / 0x42
// Limits: --words N first words shown (default 6), --from / --to a window of the file in bytes
// (--from may start inside a command: its words before the first command are shown as tag "cont"),
// --limit N stops after N lines.  --summary: per tag the commands, words, longest, first and last
// byte; per kind the records; nothing else is listed unless something is selected too.
//
// Time: one pass over the file, 64 MB at a time, no decoding beyond this; the loop costs well under
// a nanosecond a record, so the disk sets the pace (docs/tools.md has the measurements).
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <time.h>

#define CHUNK       (64u << 20)                 // bytes read at a time: a multiple of the record size
#define TAGS        1024
#define HOLD_MAX    65536                       // VC / MPG-side lines held back during a command
#define WORDS_MAX   64

typedef struct { uint64_t n, words, longest, first, last; } TagStat;
typedef struct { uint64_t pos; uint32_t a, v; } Held;

static uint8_t  want_tag[TAGS];                 // --tag
static int      any_tag;
static uint64_t min_words;                      // --min
static int      list_vc, list_mpg, list_all;    // what the listing has in it
static uint32_t vc_lo, vc_hi = 0xffffffff;
static int      show_words = 6;
static uint64_t limit = UINT64_MAX, lines;
static int      summary, listing;              // listing: anything is selected (or all of it)
static uint64_t last_reset = UINT64_MAX - 8;
static TagStat  stat[TAGS];
static uint64_t kinds[16];

// the command in progress: where it began, its tag, its length, its first words
static uint64_t c_pos; static uint32_t c_tag; static uint64_t c_n; static uint32_t c_w[WORDS_MAX];
static int c_open;
static Held held[HOLD_MAX]; static int nheld;

static const char *region(uint32_t tag)
{
    static const char *const r[4] = {"u.lo", "u.hi", "p.lo", "p.hi"};
    return r[tag >> 8];
}

static void line_done(void)
{
    if (++lines >= limit) { fflush(stdout); exit(0); }
}

static void print_held(void)
{
    for (int i = 0; i < nheld; i++) {
        const Held *h = &held[i];
        uint32_t k = h->a >> 28, off = h->a & 0xffffff;
        if (k == 4) printf("%13llu  vc   %04x  %08x\n", (unsigned long long)h->pos, off, h->v);
        else if (k == 6) printf("%13llu  mpg  %02x    %08x%s\n", (unsigned long long)h->pos, off & 0xff, h->v, off & 0x100 ? " hi" : "");
        else printf("%13llu  RESET\n", (unsigned long long)h->pos);
        line_done();
    }
    nheld = 0;
}

// a VC / MPG-side / RESET line: printed at once with no command open, else after that command
static void hold(uint64_t pos, uint32_t a, uint32_t v)
{
    if (nheld == HOLD_MAX) print_held();        // (a long command with very many: out of order, but
    held[nheld].pos = pos;                      // each line still carries its own position)
    held[nheld].a = a; held[nheld].v = v; nheld++;
    if (!c_open) print_held();
}

// the command in progress ends (the next one starts, or the file does)
static void end_command(void)
{
    if (!c_open) return;
    c_open = 0;
    if (c_tag < TAGS) {
        TagStat *s = &stat[c_tag];
        s->n++; s->words += c_n; s->last = c_pos;
        if (s->n == 1) s->first = c_pos;
        if (c_n > s->longest) s->longest = c_n;
    }
    int show = (list_all || (any_tag && want_tag[c_tag & (TAGS - 1)]) || (!any_tag && min_words))
               && c_n >= min_words;
    if (c_tag == TAGS) {                        // tag-0 words before the window's first command
        if (list_all) {
            printf("%13llu  cont     %8llu ", (unsigned long long)c_pos, (unsigned long long)c_n);
            for (int i = 0; i < show_words && (uint64_t)i < c_n; i++) printf(" %08x", c_w[i]);
            printf("\n");
            line_done();
        }
    } else if (show) {
        printf("%13llu  %s %02x  %8llu ", (unsigned long long)c_pos, region(c_tag), c_tag & 0xff, (unsigned long long)c_n);
        for (int i = 0; i < show_words && (uint64_t)i < c_n; i++) printf(" %08x", c_w[i]);
        printf("\n");
        line_done();
    }
    print_held();
}

// One buffer of records.  The loop is the whole cost of a pass, so it stays this plain: the common
// case by far is a kind 1 data word, one compare and a store.
static void scan(const uint32_t *r, size_t nrec, uint64_t pos)
{
    for (size_t i = 0; i < nrec; i++, pos += 8) {
        uint32_t a = r[2 * i], v = r[2 * i + 1];
        uint32_t k = a >> 28;
        kinds[k]++;
        if (k == 1) {
            uint32_t tag = (a >> 3) & 0x3ff;
            if (tag == 0) {
                if (!c_open) { c_pos = pos; c_tag = TAGS; c_n = 0; c_open = 1; }
                if (c_n < WORDS_MAX) c_w[c_n] = v;
                c_n++;
            } else {
                end_command();
                c_pos = pos; c_tag = tag; c_w[0] = v; c_n = 1; c_open = 1;
            }
        } else if (k == 4) {
            uint32_t off = a & 0xffffff;
            if (list_vc && off >= vc_lo && off <= vc_hi) hold(pos, a, v);
        } else if (k == 6) {
            uint32_t reg = a & 0xff;
            if (list_mpg && (reg == 0x41 || reg == 0x42)) hold(pos, a, v);
        } else if (k == 2) {
            // (the PROM writes RESET many times in a row: one line for a run of them)
            if ((a & 0xffffff) == 0x008 && (v & 1)) {
                if (listing && pos != last_reset + 8) hold(pos, 2u << 28, v);
                last_reset = pos;
            }
        }
    }
}

// a tag: hex (E7, 18B), or named (u.hi:8B)
static int parse_tag(const char *s)
{
    int base = 0;
    const char *colon = strchr(s, ':');
    if (colon) {
        size_t n = (size_t)(colon - s);
        static const char *const r[4] = {"u.lo", "u.hi", "p.lo", "p.hi"};
        int i;
        for (i = 0; i < 4; i++) if (strlen(r[i]) == n && !memcmp(s, r[i], n)) break;
        if (i == 4) return -1;
        base = i << 8;
        s = colon + 1;
    }
    char *end;
    long v = strtol(s, &end, 16);
    if (*end || v < 0 || base + v >= TAGS) return -1;
    return base + (int)v;
}

static void add_tags(char *list)
{
    for (char *t = strtok(list, ","); t; t = strtok(NULL, ",")) {
        int g = parse_tag(t);
        if (g <= 0) { fprintf(stderr, "tracescan: bad tag %s\n", t); exit(1); }
        want_tag[g] = 1; any_tag = 1;
    }
}

static void print_summary(uint64_t bytes, double secs)
{
    static const char *const kn[9] = {"?", "fifo", "reg write", "reg read", "vc write", "vc read", "GE MPG-side store", "GEF interrupt", "3-way write"};
    printf("# %llu bytes, %.2f s, %.0f MB/s\n", (unsigned long long)bytes, secs, secs > 0 ? bytes / 1e6 / secs : 0.0);
    for (int k = 0; k < 16; k++) if (kinds[k]) printf("# kind %d %-18s %llu records\n", k, k < 9 ? kn[k] : "?", (unsigned long long)kinds[k]);
    printf("# tag      commands         words   longest     first byte      last byte\n");
    for (int t = 0; t < TAGS; t++) {
        const TagStat *s = &stat[t];
        if (!s->n) continue;
        printf("%s %02x %12llu %13llu %9llu %14llu %14llu\n", region(t), t & 0xff, (unsigned long long)s->n, (unsigned long long)s->words,
               (unsigned long long)s->longest, (unsigned long long)s->first, (unsigned long long)s->last);
    }
}

int main(int argc, char **argv)
{
    const char *path = NULL;
    uint64_t from = 0, to = UINT64_MAX;
    int selected = 0;
    for (int i = 1; i < argc; i++) {
        char *a = argv[i];
        #define VAL (i + 1 < argc ? argv[++i] : (fprintf(stderr, "tracescan: %s needs a value\n", a), exit(1), (char *)0))
        if (!strcmp(a, "--tag")) { add_tags(VAL); selected = 1; }
        else if (!strcmp(a, "--min")) { min_words = strtoull(VAL, NULL, 0); selected = 1; }
        else if (!strcmp(a, "--big")) { min_words = 1024; selected = 1; }
        else if (!strcmp(a, "--colormaps")) { want_tag[0x0e7] = want_tag[0x0e8] = 1; any_tag = 1; selected = 1; }
        else if (!strcmp(a, "--vc")) { list_vc = 1; selected = 1; }
        else if (!strncmp(a, "--vc=", 5)) { list_vc = 1; selected = 1; sscanf(a + 5, "%x-%x", &vc_lo, &vc_hi); }
        else if (!strcmp(a, "--mpg")) { list_mpg = 1; selected = 1; }
        else if (!strcmp(a, "--words")) { show_words = atoi(VAL); if (show_words > WORDS_MAX) show_words = WORDS_MAX; }
        else if (!strcmp(a, "--from")) from = strtoull(VAL, NULL, 0) & ~7ull;
        else if (!strcmp(a, "--to")) to = strtoull(VAL, NULL, 0);
        else if (!strcmp(a, "--limit")) limit = strtoull(VAL, NULL, 0);
        else if (!strcmp(a, "--summary")) summary = 1;
        else if (a[0] == '-') { path = NULL; break; }
        else path = a;
    }
    if (!path) {
        fprintf(stderr, "usage: tracescan TRACE [--tag LIST] [--min N] [--big] [--colormaps] [--vc[=LO-HI]] [--mpg]\n"
                        "                 [--words N] [--from BYTE] [--to BYTE] [--limit N] [--summary]\n");
        return 1;
    }
    if (!selected && !summary) { list_all = 1; list_vc = 1; }
    listing = selected || list_all;
    FILE *f = fopen(path, "rb");
    if (!f) { fprintf(stderr, "tracescan: can't open %s\n", path); return 1; }
    setvbuf(f, NULL, _IONBF, 0);                // (64 MB at a time: no second buffer)
    static char outbuf[1 << 20];
    setvbuf(stdout, outbuf, _IOFBF, sizeof outbuf);
    if (from && _fseeki64(f, (long long)from, SEEK_SET)) { fprintf(stderr, "tracescan: can't seek\n"); return 1; }
    uint32_t *buf = malloc(CHUNK);
    if (!buf) { fprintf(stderr, "tracescan: no memory\n"); return 1; }
    clock_t t0 = clock();
    uint64_t pos = from, bytes = 0;
    while (pos < to) {
        size_t want = CHUNK;
        if (to - pos < want) want = (size_t)(to - pos);
        size_t got = fread(buf, 1, want, f);
        size_t nrec = got / 8;
        if (!nrec) break;
        scan(buf, nrec, pos);
        pos += nrec * 8; bytes += nrec * 8;
        if (got % 8) break;                     // (a file cut mid-record: the rest isn't one)
    }
    end_command();
    print_held();
    double secs = (double)(clock() - t0) / CLOCKS_PER_SEC;
    if (summary) print_summary(bytes, secs);
    fflush(stdout);
    fclose(f);
    return 0;
}
