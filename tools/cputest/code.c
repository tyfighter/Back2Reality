/* code.c [SECONDS [CALLERS [FIRST [SECOND]]]]: does every CPU run the newest of code that another one
   keeps rewriting?

   Small functions return a number that stands in their code, in the first instruction or in the
   return's delay slot.  One process writes new numbers into two functions of a page, one shortly
   after the other, flushes the caches (cacheflush) and only then says what they are; the others
   (CALLERS, 3 unless given, at most 7) call the functions all the while.  A call that begins once a
   number is said must return that one or a later one: an earlier one is old code that some CPU still
   runs.  An emulator that translates code throws its translation away when the code is written; the
   first of the two stores does that for the whole page, so the second one comes while the others
   have the page translated again: the waits between the two and after them (rounds of a loop, at
   most FIRST and SECOND, 2000 and 20000) are drawn at random to find that moment.

   Builds with cc on IRIX 5.3 and on 6.5 (cc -n32 -mips3). */
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>
#include <sys/types.h>
#include <sys/time.h>
#include <sys/wait.h>
#include <sys/prctl.h>
#include <sys/cachectl.h>

#define PAGES 4
#define EACH  2                     /* functions in a page */
#define FUNCS (PAGES * EACH)
#define WORDS 32                    /* a function's length */
#define MAXC  7                     /* (a share group with the C library's locks: 8 processes) */

#define ORI_V0 0x34020000           /* ori v0, zero, n */
#define ADDU   0x01094021           /* addu t0, t0, t1 */
#define JR_RA  0x03e00008

typedef int (*fn_t)(void);

static unsigned mem[(PAGES + 1) * 1024];
static unsigned *code[FUNCS];       /* where each function is, and the word its number is in */
static unsigned *word[FUNCS];
static volatile unsigned said[FUNCS];
static volatile int stop;
static struct { volatile unsigned calls, old, f, got, want; char pad[108]; } res[MAXC];

static double now(void) {
  struct timeval t;
  gettimeofday(&t, 0);
  return (t.tv_sec % 100000) + t.tv_usec / 1e6;
}

static void caller(void *arg) {
  int k = (int)(long)arg, i;
  unsigned n = 0, old = 0, r, v;
  prctl(PR_TERMCHILD);
  while (!stop) {
    for (i = 0; i < FUNCS; i++) {
      v = said[i];
      r = ((fn_t)code[i])();
      if ((short)(r - v) < 0 && !old++) { res[k].f = i; res[k].got = r; res[k].want = v & 0xffff; }
      n++;
    }
  }
  res[k].old = old;
  res[k].calls = n;
  _exit(0);
}

static unsigned seed = 1;
static void pause_for(int most) {   /* a wait of 0 to most rounds */
  volatile int i;
  seed = seed * 1103515245 + 12345;
  for (i = (seed >> 12) % most; i > 0; i--) ;
}

int main(int argc, char **argv) {
  int secs = argc > 1 ? atoi(argv[1]) : 3, callers = argc > 2 ? atoi(argv[2]) : 3, i, j, k;
  int first = argc > 3 ? atoi(argv[3]) : 2000, second = argc > 4 ? atoi(argv[4]) : 20000;
  unsigned calls = 0, old = 0, rounds = 0, number[FUNCS];
  char *m = (char *)(((unsigned long)mem + 4095) & ~4095UL);
  double end;
  if (callers < 1 || callers > MAXC || first < 1 || second < 1) {
    printf("code [SECONDS [CALLERS [FIRST [SECOND]]]], at most %d callers\n", MAXC);
    return 1;
  }
  for (i = 0; i < FUNCS; i++) {
    unsigned *p = code[i] = (unsigned *)(m + 4096 * (i / EACH)) + 256 * (i % EACH);
    for (j = 0; j < WORDS; j++) p[j] = ADDU;
    p[WORDS - 2] = JR_RA;
    p[WORDS - 1] = 0;
    word[i] = p + (i & 1 ? WORDS - 1 : 0);
    *word[i] = ORI_V0;
    number[i] = 0;
  }
  cacheflush(m, PAGES * 4096, BCACHE);
  setbuf(stdout, 0);
  for (k = 0; k < callers; k++)
    if (sproc(caller, PR_SALL, (void *)(long)k) < 0) { perror("sproc"); return 1; }
  end = now() + secs;
  do {
    for (j = 0; j < 200; j++, rounds++) {
      int a = EACH * (rounds % PAGES), b = a + 1;
      if (seed & 0x10000) { a++; b--; }
      *(volatile unsigned *)word[a] = ORI_V0 | (++number[a] & 0xffff);
      pause_for(first);
      *(volatile unsigned *)word[b] = ORI_V0 | (++number[b] & 0xffff);
      cacheflush((char *)((unsigned long)code[a] & ~4095UL), 4096, BCACHE);
      said[a] = number[a];
      said[b] = number[b];
      pause_for(second);
    }
  } while (now() < end);
  stop = 1;
  while (wait(0) > 0) ;
  for (k = 0; k < callers; k++) { calls += res[k].calls; old += res[k].old; }
  printf("%u numbers written, %u calls from %d processes, %u ran old code\n", 2 * rounds, calls, callers, old);
  for (k = 0; k < callers; k++)
    if (res[k].old) printf("  process %d: %u, the first at function %u: %u, not %u\n", k, res[k].old, res[k].f, res[k].got, res[k].want);
  return old != 0;
}
