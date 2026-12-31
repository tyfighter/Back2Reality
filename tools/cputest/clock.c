/* clock.c [SECONDS [PROCESSES]]: are the clocks that a program can see right?

   gettimeofday, called over and over by one process: how long a call takes, the least it moves by,
     how often it went back.
   The machine's own counter, mapped (SGI_QUERY_CYCLECNTR: the IO3's 16 MHz on an IP15 or IP17, the bus
     clock on an IP19): its rate by gettimeofday, against the step the kernel names for it.
   Both, read in turn by PROCESSES processes, each when the one before it has noted what it read: a
     time that is less than the one noted went back between two CPUs.  IRIX 5.3 takes such a step for
     a whole turn of the counter, 268 s of a process's time.
   The time IRIX says each process had, while twice as many as PROCESSES compute, and while as many make
     system calls: none can have had more than the clock on the wall.

   Builds with cc on IRIX 5.3 (-mips1) and on 6.x (-n32 -mips3). */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/types.h>
#include <sys/time.h>
#include <sys/resource.h>
#include <sys/wait.h>
#include <sys/mman.h>
#include <sys/syssgi.h>
#include <sys/sysmp.h>

#define MAXP 48
static volatile struct {
  int turn, go;
  char a[120];
  double last, most;                /* the time noted, the furthest it went back (us) */
  int back;
  char b[100];
  double user[MAXP], sys[MAXP], wall[MAXP];
  unsigned calls[MAXP];
} *sh;
static volatile unsigned *c32;      /* the counter, if it has 32 bits, or 64 */
static volatile unsigned long long *c64;
static double per;                  /* us a step */
static int bad;

static double now(void) {           /* us */
  struct timeval t;
  gettimeofday(&t, 0);
  return (t.tv_sec % 1000000) * 1e6 + t.tv_usec;
}

static void counter_init(void) {
  unsigned val = 0;
  unsigned long pa = syssgi(SGI_QUERY_CYCLECNTR, &val);
  int m = getpagesize() - 1, fd, bits = 32;
  char *p;
  if (pa == (unsigned long)-1 || pa == 0) { printf("no counter\n"); return; }
#ifdef SGI_CYCLECNTR_SIZE
  bits = syssgi(SGI_CYCLECNTR_SIZE);
#endif
  fd = open("/dev/mmem", O_RDONLY);
  p = mmap(0, m, PROT_READ, MAP_PRIVATE, fd, pa & ~(unsigned long)m);
  if (p == (char *)-1) { perror("/dev/mmem"); return; }
  if (bits == 64) c64 = (volatile unsigned long long *)(p + (pa & m));
  else c32 = (volatile unsigned *)(p + (pa & m));
  per = val / 1e6;
  printf("the counter: %d bits, %u ps a step\n", bits, val);
}

/* the counter in us since *base, which a 32-bit one's turns are counted by: call it more than once a turn */
static double count(unsigned *base) {
  if (c64) return *c64 * per;
  return (double)(unsigned)(*c32 - *base) * per;
}

static void steps(void) {
  enum { N = 20000 };
  static double t[N];
  double least = 1e9, t0, t1;
  int i, back = 0, same = 0;
  for (i = 0; i < N; i++) t[i] = now();
  for (i = 1; i < N; i++) {
    double d = t[i] - t[i - 1];
    if (d < 0) back++;
    else if (d == 0) same++;
    else if (d < least) least = d;
  }
  printf("gettimeofday: %.2f us a call, moves by %.0f us at least, the same %d times, back %d times\n",
         (t[N - 1] - t[0]) / (N - 1), least, same, back);
  if (back) bad++;
}

/* The time is waited for by the counter, not by gettimeofday: when IRIX's time is behind what it has last
   said, as after a late tick, it says a us more than that.  So a loop of calls that take less than a us
   each makes it run ahead of the clock, and steps() is one. */
static void rate(void) {
  unsigned base;
  double t0, t1, c0, c1, off;
  if (!per) return;
  base = c32 ? *c32 : 0;
  c0 = count(&base);
  while (count(&base) - c0 < 1e5) ;
  t0 = now();                       /* (the start of a step of it) */
  while ((t1 = now()) == t0) ;
  c0 = count(&base);
  while (count(&base) - c0 < 2e6) ;
  t0 = now();
  c1 = count(&base);
  off = (c1 - c0) / (t0 - t1) - 1;
  printf("the counter: %.0f us in %.0f us of gettimeofday: %+.3f%%\n", c1 - c0, t0 - t1, off * 100);
  if (off > 0.001 || off < -0.001) { printf("WRONG: the counter's rate\n"); bad++; }
}

static void ring(int n, int rounds, int which) {
  unsigned base = c32 ? *c32 : 0;
  int i, r;
  double t;
  sh->turn = -1;
  sh->last = -1e30;
  sh->most = 0;
  sh->back = 0;
  for (i = 0; i < n; i++) if (!fork()) {
    for (r = 0; r < rounds; r++) {
      int spins = 0;
      while (sh->turn != i) if (++spins > 2000) { sginap(0); spins = 0; }
      t = which ? now() : count(&base);
      if (t < sh->last) {
        sh->back++;
        if (sh->last - t > sh->most) sh->most = sh->last - t;
      }
      sh->last = t;
      sh->turn = (i + 1) % n;
    }
    _exit(0);
  }
  t = now();
  sh->turn = 0;
  while (wait(0) > 0) ;
  printf("%s by %d processes in turn, %d times: back %d times, %.1f us at most (%.1f us a turn)\n",
         which ? "gettimeofday" : "the counter", n, n * rounds, sh->back, sh->most, (now() - t) / (n * rounds));
  if (sh->back) { printf("WRONG: it went back\n"); bad++; }
}

static unsigned work(int n) {
  unsigned x = 1;
  int i;
  for (i = 0; i < n; i++) x = (x << 3) + (x >> 5) + i;
  return x;
}

static void account(int n, double secs, int calls) {
  int i, cpus = sysmp(MP_NAPROCS), over = 0;
  double t0, t1, u = 0, s = 0, most = 0;
  unsigned k = 0;
  sh->go = 0;
  for (i = 0; i < n; i++) if (!fork()) {
    struct rusage a, b;
    unsigned x = 0, m = 0;
    while (!sh->go) sginap(1);
    t0 = now();
    getrusage(RUSAGE_SELF, &a);
    do {
      int j;
      if (calls) for (j = 0; j < 500; j++) getppid(), m++;
      else x += work(20000), m++;
    } while (now() - t0 < secs * 1e6);
    getrusage(RUSAGE_SELF, &b);
    t1 = now();
    sh->user[i] = (b.ru_utime.tv_sec - a.ru_utime.tv_sec) * 1e6 + b.ru_utime.tv_usec - a.ru_utime.tv_usec;
    sh->sys[i] = (b.ru_stime.tv_sec - a.ru_stime.tv_sec) * 1e6 + b.ru_stime.tv_usec - a.ru_stime.tv_usec;
    sh->wall[i] = t1 - t0;
    sh->calls[i] = m;
    _exit(x == 12345);
  }
  sginap(20);
  t0 = now();
  sh->go = 1;
  while (wait(0) > 0) ;
  t1 = now() - t0;
  for (i = 0; i < n; i++) {
    double c = (sh->user[i] + sh->sys[i]) / sh->wall[i];
    u += sh->user[i];
    s += sh->sys[i];
    k += sh->calls[i];
    if (c > most) most = c;
    if (c > 1.02) over++;
  }
  printf("%2d processes %s for %.2f s: user %.2f s, system %.2f s, %.1f%% of %d CPUs; most of one %.1f%%",
         n, calls ? "calling the kernel" : "computing", t1 / 1e6, u / 1e6, s / 1e6,
         (u + s) / t1 / (n < cpus ? n : cpus) * 100, n < cpus ? n : cpus, most * 100);
  if (calls) printf("; %.2f us a call", (u + s) / k);
  printf("\n");
  if (over) { printf("WRONG: %d processes had more time than there was\n", over); bad++; }
  fflush(stdout);
}

int main(int argc, char **argv) {
  double secs = argc > 1 ? atof(argv[1]) : 2;
  int n = argc > 2 ? atoi(argv[2]) : sysmp(MP_NAPROCS);
  int fd = open("/dev/zero", O_RDWR);
  if (n > MAXP / 2) n = MAXP / 2;
  sh = mmap(0, sizeof *sh, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
  setbuf(stdout, 0);
  counter_init();
  steps();
  rate();
  if (per && n > 1) ring(n, 5000, 0);
  if (n > 1) ring(n, 2000, 1);
  account(1, secs, 0);
  account(1, secs, 1);
  account(2 * n, secs, 0);
  account(n, secs, 1);
  if (bad) printf("clock: %d wrong\n", bad);
  else printf("clock: good\n");
  return bad != 0;
}
