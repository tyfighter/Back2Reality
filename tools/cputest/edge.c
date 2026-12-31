/* edge.c SECONDS PAIRS: does a byte get lost when two CPUs write different bytes of one word?

   For each pair, three processes share a piece of memory: one stores unaligned words (SWL/SWR)
   or doublewords (SDL/SDR) into it, the other two count in the bytes right beside them.  Each
   process reads back only what it alone writes, so anything but its own value is a loss.  The R3000
   and the R4000 write only the bytes an instruction names; an emulator that reads the word,
   changes it and writes it back loses what another CPU stored in between.

   Builds with cc on IRIX 5.3 and on 6.5 (cc -n32 -mips3). */
#include <stdio.h>
#include <stdlib.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/types.h>
#include <sys/time.h>
#include <sys/wait.h>
#include <sys/mman.h>

#pragma pack(1)
struct w { unsigned char a; int b; unsigned char c; unsigned char pad[26]; };
struct d { unsigned char a[3]; long long b; unsigned char c; unsigned char pad[20]; };
#pragma pack(0)

static double end;                  /* when to stop */
static volatile unsigned *cnt;      /* two a process: stores made, values lost */

static double now(void) {
  struct timeval t;
  gettimeofday(&t, 0);
  return (t.tv_sec % 100000) + t.tv_usec / 1e6;
}

static void count(volatile unsigned char *p, int k) {
  unsigned char v = *p;
  unsigned n = 0, lost = 0;
  do {
    int i;
    for (i = 0; i < 20000; i++) {
      if (*p != v) { lost++; v = *p; }
      *p = ++v;
      n++;
    }
  } while (now() < end);
  cnt[2 * k] = n;
  cnt[2 * k + 1] = lost;
}

static void words(volatile struct w *p, int k) {
  int v = 0x01010101;
  unsigned n = 0, lost = 0;
  do {
    int i;
    for (i = 0; i < 20000; i++) {
      p->b = v;
      if (p->b != v) lost++;
      v += 0x01030507;
      n++;
    }
  } while (now() < end);
  cnt[2 * k] = n;
  cnt[2 * k + 1] = lost;
}

static void doubles(volatile struct d *p, int k) {
  long long v = 0x0101010101010101LL;
  unsigned n = 0, lost = 0;
  do {
    int i;
    for (i = 0; i < 20000; i++) {
      p->b = v;
      if (p->b != v) lost++;
      v += 0x0103050709LL;
      n++;
    }
  } while (now() < end);
  cnt[2 * k] = n;
  cnt[2 * k + 1] = lost;
}

int main(int argc, char **argv) {
  int f = open("/dev/zero", O_RDWR), i, k = 0, n, pairs;
  unsigned t[4], l[4];
  char *m;
  if (argc < 3) { printf("edge SECONDS PAIRS\n"); return 1; }
  pairs = atoi(argv[2]);
  m = mmap(0, 65536, PROT_READ | PROT_WRITE, MAP_SHARED, f, 0);
  cnt = (unsigned *)(m + 32768);
  end = now() + atoi(argv[1]);
  setbuf(stdout, 0);
  for (i = 0; i < pairs; i++) {
    volatile struct w *w = (struct w *)(m + 256 * i);
    volatile struct d *d = (struct d *)(m + 8192 + 256 * i);
    if (!fork()) { if (i & 1) words(w, k); else doubles(d, k); _exit(0); }
    k++;
    if (!fork()) { count(i & 1 ? &w->a : &d->a[2], k); _exit(0); }
    k++;
    if (!fork()) { count(i & 1 ? &w->c : &d->c, k); _exit(0); }
    k++;
  }
  while (wait(0) > 0) ;
  for (i = 0; i < 4; i++) t[i] = l[i] = 0;
  for (n = 0; n < k; n++) {
    i = (n / 3 & 1 ? 0 : 2) + (n % 3 ? 1 : 0);
    t[i] += cnt[2 * n];
    l[i] += cnt[2 * n + 1];
  }
  printf("unaligned words %u lost %u, bytes beside them %u lost %u\n", t[0], l[0], t[1], l[1]);
  printf("unaligned doublewords %u lost %u, bytes beside them %u lost %u\n", t[2], l[2], t[3], l[3]);
  return l[0] || l[1] || l[2] || l[3];
}
