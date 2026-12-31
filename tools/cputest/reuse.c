/* reuse.c [MB [PASSES]]: is a store into memory that other programs have given back as fast as any?

   The emulator keeps a decoded copy of every page of RAM that programs have run from, and a store
   there has to mark what it changes.  The pages of a program that has ended become another one's
   data.  Five rounds over MB megabytes (160 unless given), each page PASSES times (16) before the
   next; prints nanoseconds a store.  Run it once after the machine has started, then run many
   programs (the compiler, a few dozen of /usr/bin/X11), then run it again with most of the memory.
   The first round may be slower, the others must be as fast as before.

   Builds with cc on IRIX 5.3 and on 6.5 (cc -n32 -mips3). */
#include <stdio.h>
#include <stdlib.h>
#include <sys/types.h>
#include <sys/time.h>

static double now(void)
{
  struct timeval t;
  gettimeofday(&t, 0);
  return t.tv_sec + t.tv_usec * 1e-6;
}

int main(int argc, char **argv)
{
  int mb = argc > 1 ? atoi(argv[1]) : 160, passes = argc > 2 ? atoi(argv[2]) : 16;
  int pages = mb * 256, r, i, k, j;
  unsigned *m = malloc((size_t)(pages + 1) * 4096), *p;
  double t;
  if (!m) {
    printf("no memory\n");
    return 1;
  }
  m = (unsigned *)(((unsigned long)m + 4095) & ~4095ul);
  for (i = 0; i < pages; i++) m[i * 1024] = i;
  for (r = 1; r <= 5; r++) {
    t = now();
    for (i = 0; i < pages; i++) {
      p = m + i * 1024;
      for (k = 0; k < passes; k++)
        for (j = 0; j < 1024; j += 8) {
          p[j] = k; p[j + 1] = k; p[j + 2] = k; p[j + 3] = k;
          p[j + 4] = k; p[j + 5] = k; p[j + 6] = k; p[j + 7] = k;
        }
    }
    t = now() - t;
    printf("round %d: %.2f s, %.2f ns a store\n", r, t, t * 1e9 / ((double)pages * 1024 * passes));
  }
  return 0;
}
