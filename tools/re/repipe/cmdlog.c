// cmdlog.c -- repipe --cmdlog: what each FIFO command does at every stage, gathered over a trace.
//
// Every command the CP dispatches (a FIFO command entry, an in-band one, or one the GEs feed back
// through FeedCP) is a key (CP ucode image, tag, CP handler): the image is the CP RAM's words
// hashed (FNV-1a) when the CP starts, since the PROM's textport ucode and cp.u differ.  Until the next dispatch, everything the pipe does
// belongs to it, since the GEs run inside the CP's sends (pipe.c run_ge); per key:
//   - how often it ran, the CP states it was dispatched in (register 0x1d) and the dispatch index;
//   - the FIFO words its handler consumed (the command entry's own word counts as the first);
//   - the CP registers that changed between its dispatch and the next one (and the last values);
//   - the GE packets it sent: the command word, the slots set, to one GE or to all of them;
//   - the GE memory the GEs wrote (DRAM and GEF RAM, word addresses, not the MMIO window);
//   - the GEF registers written (0x01000000+) and the output stores (side, conversion code,
//     register: the store address's bits 16, 15:10, 9:3);
//   - what reached the Triangle Bus: the registers, and for 0x7F the passthrough addresses.
// The output is text, one block per key (tools/re/cmdmap.py reads it and merges traces):
//   key IMAGE TAG PC count N idx IDX inband N fed N
//   state S...          words W:count...      sample w0 w1 ...
//   cpreg RR=last...    pkt CMD mask M all|one count N...
//   gemem A-B...        gefreg A...           gefout side.code.reg...
//   tb RR...            pt AAAA...
//   ptbits AAAA:BITS... (the bits of each passthrough the command's writes changed)
// and for each CP image, its dispatch table: the handler most entries share ("bad cp cmd", GE
// command 0x4E4) and every entry that differs (index:handler; re-cp.md has the index):
//   table IMAGE words N default PC
//   ent IDX:PC ...
// Off unless --cmdlog is given: the hooks cost a flag test.
#include "repipe.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

int cmdlog_on;
int cmdlog_feeding;                             // pipe.c: the CP's entries come from FeedCP

typedef struct { uint32_t *a; size_t n, cap; } Set;     // open addressing, 0xFFFFFFFF empty
static void set_add(Set *s, uint32_t v)
{
    if (2 * (s->n + 1) > s->cap) {
        size_t oc = s->cap; uint32_t *oa = s->a;
        s->cap = oc ? 2 * oc : 64; s->a = malloc(s->cap * 4); memset(s->a, 0xff, s->cap * 4); s->n = 0;
        for (size_t i = 0; i < oc; i++) if (oa[i] != M32) set_add(s, oa[i]);
        free(oa);
    }
    size_t m = s->cap - 1, h = (v * 2654435761u) & m;
    while (s->a[h] != M32) { if (s->a[h] == v) return; h = (h + 1) & m; }
    s->a[h] = v; s->n++;
}
static int cmpu(const void *x, const void *y) { uint32_t a = *(const uint32_t *)x, b = *(const uint32_t *)y; return a < b ? -1 : a > b; }
static size_t set_sorted(const Set *s, uint32_t **out)
{
    uint32_t *v = malloc((s->n + 1) * 4); size_t k = 0;
    for (size_t i = 0; i < s->cap; i++) if (s->a[i] != M32) v[k++] = s->a[i];
    qsort(v, k, 4, cmpu); *out = v; return k;
}

typedef struct { uint32_t cmd, mask; int all; uint64_t n; } Pk;
typedef struct {
    uint32_t image, tag; int pc;
    uint64_t count, inband, fed;
    uint32_t idx;
    Set state, words, gemem, gefreg, gefout, tb, pt;
    uint64_t wcount[64];                        // words consumed: 0..62, 63 = more
    uint32_t regmask[4], regval[128];
    uint32_t sample[12]; int nsample;
    Pk *pk; size_t npk, pkcap;
    struct { uint32_t a, bits; } *pb; size_t npb, pbcap;   // passthrough -> the bits it changed
} Key;

static Key *keys; static size_t nkeys, keycap;
static Key *cur;                                // the command running
static uint32_t snap[128];                      // the CP's registers at its dispatch
static uint32_t nwords;
static uint32_t image;                          // the CP ucode running (cmdlog_image)
typedef struct { uint32_t image; size_t nwords; uint16_t *tab; size_t ntab; } Img;
static Img imgs[16]; static int nimgs;

void cmdlog_image(const uint32_t *w, size_t n)
{
    uint32_t h = 2166136261u;
    for (size_t i = 0; i < n; i++) for (int b = 0; b < 32; b += 8) h = (h ^ (w[i] >> b & 0xff)) * 16777619u;
    image = h;
    for (int i = 0; i < nimgs; i++) if (imgs[i].image == h) return;
    if (nimgs == 16) return;
    Img *m = &imgs[nimgs++];                    // the table as cp.c reads it (cp_new)
    m->image = h; m->nwords = n; m->tab = malloc(2 * n * sizeof *m->tab); m->ntab = 0;
    size_t lim = n;
    for (size_t i = 0; i < n && i < lim; i++) {
        m->tab[m->ntab++] = w[i] & 0xffff; m->tab[m->ntab++] = (uint16_t)(w[i] >> 16);
        if ((w[i] & 0xffff) < lim) lim = w[i] & 0xffff;
        if ((w[i] >> 16) < lim) lim = w[i] >> 16;
    }
    if (lim * 2 < m->ntab) m->ntab = lim * 2;
}

static Key *key_for(uint32_t tag, int pc)
{
    for (size_t i = 0; i < nkeys; i++) if (keys[i].image == image && keys[i].tag == tag && keys[i].pc == pc) return &keys[i];
    if (nkeys == keycap) {                      // (pointers into keys don't survive a grow: cur is
        size_t off = cur ? (size_t)(cur - keys) : 0; int had = cur != NULL;   // re-pointed)
        keycap = keycap ? 2 * keycap : 256; keys = realloc(keys, keycap * sizeof *keys);
        if (had) cur = keys + off;
    }
    Key *k = &keys[nkeys++]; memset(k, 0, sizeof *k);
    k->image = image; k->tag = tag; k->pc = pc;
    return k;
}

FILE *cmdlog_seq;                               // --cmdseq: every command in order (pipe.c opens it):
static long seqn;                               // "n state tag [i][f] words...": i in-band, f fed by
                                                // the GEs; the words its handler consumed
static void finish(const uint32_t *reg)
{
    if (!cur) return;
    if (cmdlog_seq) fputc('\n', cmdlog_seq);
    cur->wcount[nwords < 63 ? nwords : 63]++;
    for (int r = 0; r < 128; r++)
        if (reg[r] != snap[r]) { cur->regmask[r >> 5] |= 1u << (r & 31); cur->regval[r] = reg[r]; }
    cur = NULL;
}

void cmdlog_flush(const uint32_t *reg) { finish(reg); }   // the CP goes away (a reset, a ucode load)

void cmdlog_dispatch(uint32_t tag, int inband, uint32_t state, uint32_t idx, int pc, uint32_t first, const uint32_t *reg)
{
    finish(reg);
    cur = key_for(tag, pc);
    cur->count++; cur->idx = idx;
    if (inband) cur->inband++;
    if (cmdlog_feeding) cur->fed++;
    set_add(&cur->state, state);
    memcpy(snap, reg, sizeof snap);
    nwords = 0;
    (void)first;
    if (cmdlog_seq) fprintf(cmdlog_seq, "%ld %02x %03x %s%s", seqn++, state, tag, inband ? "i" : "-", cmdlog_feeding ? "f" : "");
}
void cmdlog_word(uint32_t v)
{
    if (!cur) return;
    nwords++;
    if (cur->count == 1 && cur->nsample < 12) cur->sample[cur->nsample++] = v;   // (the words its
    if (cmdlog_seq) fprintf(cmdlog_seq, " %08x", v);                             // handler took)
}
void cmdlog_packet(uint32_t cmd, uint32_t mask, int all)
{
    if (!cur) return;
    for (size_t i = 0; i < cur->npk; i++)
        if (cur->pk[i].cmd == cmd && cur->pk[i].all == all) { cur->pk[i].mask |= mask; cur->pk[i].n++; return; }
    if (cur->npk == cur->pkcap) { cur->pkcap = cur->pkcap ? 2 * cur->pkcap : 4; cur->pk = realloc(cur->pk, cur->pkcap * sizeof *cur->pk); }
    Pk p = {cmd, mask, all, 1}; cur->pk[cur->npk++] = p;
}
void cmdlog_gemem(uint32_t a) { if (cur) set_add(&cur->gemem, a & ~3u); }
void cmdlog_mmio(uint32_t a)
{
    if (!cur) return;
    if (a >= GEF_BASE && a < GEF_BASE + GEF_SIZE) set_add(&cur->gefreg, a);
    else if (a >= 0x2000000 && a < 0x3000000) set_add(&cur->gefout, (a >> 16 & 1) << 16 | (a >> 10 & 63) << 8 | (a >> 3 & 127));
}
static uint32_t ptval[65536];                   // each passthrough's value as the raster has it
void cmdlog_tb(int side, int reg, uint64_t w)
{
    if (!cur) return;
    set_add(&cur->tb, (uint32_t)side << 8 | (uint32_t)reg);
    if (side || reg != 0x7f) return;
    uint32_t a = (uint32_t)(w >> 32) & 0xffff, v = (uint32_t)w, d = ptval[a] ^ v;
    set_add(&cur->pt, a);
    ptval[a] = v;
    if (!d) return;                             // the bits this command changed ("ptbits"): which
    for (size_t i = 0; i < cur->npb; i++)       // fields of a register a command sets
        if (cur->pb[i].a == a) { cur->pb[i].bits |= d; return; }
    if (cur->npb == cur->pbcap) { cur->pbcap = cur->pbcap ? 2 * cur->pbcap : 8; cur->pb = realloc(cur->pb, cur->pbcap * sizeof *cur->pb); }
    cur->pb[cur->npb].a = a; cur->pb[cur->npb].bits = d; cur->npb++;
}

static void put_set(FILE *f, const char *name, const Set *s, int ranges, const char *fmt)
{
    if (!s->n) return;
    uint32_t *v; size_t n = set_sorted(s, &v);
    fprintf(f, "%s", name);
    for (size_t i = 0; i < n; i++) {
        size_t j = i;
        if (ranges) while (j + 1 < n && v[j + 1] == v[j] + 4) j++;
        fprintf(f, " "); fprintf(f, fmt, v[i]);
        if (j > i) { fprintf(f, "-"); fprintf(f, fmt, v[j]); i = j; }
    }
    fprintf(f, "\n"); free(v);
}

void cmdlog_write(const char *path, const uint32_t *reg)
{
    finish(reg);
    FILE *f = fopen(path, "w");
    if (!f) halt("can't write %s", path);
    for (size_t i = 0; i < nkeys; i++) {
        Key *k = &keys[i];
        fprintf(f, "key %08x %03x %04x count %llu idx %04x inband %llu fed %llu\n", k->image, k->tag, k->pc,
                (unsigned long long)k->count, k->idx, (unsigned long long)k->inband, (unsigned long long)k->fed);
        put_set(f, "state", &k->state, 0, "%02x");
        fprintf(f, "words");
        for (int w = 0; w < 64; w++) if (k->wcount[w]) fprintf(f, " %d%s:%llu", w, w == 63 ? "+" : "", (unsigned long long)k->wcount[w]);
        fprintf(f, "\nsample");
        for (int s = 0; s < k->nsample; s++) fprintf(f, " %08x", k->sample[s]);
        fprintf(f, "\n");
        if (k->regmask[0] | k->regmask[1] | k->regmask[2] | k->regmask[3]) {
            fprintf(f, "cpreg");
            for (int r = 0; r < 128; r++) if (k->regmask[r >> 5] >> (r & 31) & 1) fprintf(f, " %02x=%x", r, k->regval[r]);
            fprintf(f, "\n");
        }
        for (size_t p = 0; p < k->npk; p++)
            fprintf(f, "pkt %08x mask %08x %s count %llu\n", k->pk[p].cmd, k->pk[p].mask, k->pk[p].all ? "all" : "one", (unsigned long long)k->pk[p].n);
        put_set(f, "gemem", &k->gemem, 1, "%08x");
        put_set(f, "gefreg", &k->gefreg, 0, "%08x");
        put_set(f, "gefout", &k->gefout, 0, "%05x");
        put_set(f, "tb", &k->tb, 0, "%03x");
        put_set(f, "pt", &k->pt, 0, "%04x");
        if (k->npb) {
            fprintf(f, "ptbits");
            for (size_t i = 0; i < k->npb; i++) fprintf(f, " %04x:%08x", k->pb[i].a, k->pb[i].bits);
            fprintf(f, "\n");
        }
    }
    for (int i = 0; i < nimgs; i++) {
        Img *m = &imgs[i];
        static uint32_t cnt[65536]; memset(cnt, 0, sizeof cnt);
        uint32_t def = 0;
        for (size_t j = 0; j < m->ntab; j++) if (++cnt[m->tab[j]] > cnt[def]) def = m->tab[j];
        fprintf(f, "table %08x words %zu default %04x\nent", m->image, m->nwords, def);
        for (size_t j = 0; j < m->ntab; j++) if (m->tab[j] != def) fprintf(f, " %04zx:%04x", j, m->tab[j]);
        fprintf(f, "\n");
    }
    fclose(f);
}
