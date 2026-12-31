/* par.c: how fast N processes compute side by side (IRIX 6.5: sproc, a share group).

   Each round, process 0 starts all N with one store; each computes a piece of the same length and
   says so with one store; process 0 waits for the last.  All waiting is in plain loops on a word,
   as a game's or a numeric library's workers wait.  For pieces of 1,000 and 5,000 us it prints

     wall        from the start to the last process's end (median of the rounds)
     each        what a process's own piece took, on average
     longest     the slowest piece of a round (median)
     start late  when the last process began, after the start (median)
     faster      how many times the work of one process got done in the time

   Times come from the machine's own counter, mapped (SGI_QUERY_CYCLECNTR).
   cc -n32 -mips3 -O2 par.c */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <fcntl.h>
#include <unistd.h>
#include <signal.h>
#include <sys/types.h>
#include <sys/mman.h>
#include <sys/prctl.h>
#include <sys/syssgi.h>
#include <sys/sysmp.h>

#define MAXP 24
#define MAXR 400

typedef struct {
  volatile int ready, fin;
  volatile unsigned spins;
  unsigned x;
  volatile double t0, t1;
  pid_t pid;
  char pad[128 - 40];
} proc_t;

static proc_t P[MAXP + 1];
static struct {                     /* each word the processes wait on in a cache line of its own */
  char a[128];
  volatile int go;
  char b[124];
  volatile int n;
  char c[124];
  volatile int size;
  char d[124];
} w;
static volatile unsigned long long *clk;
static double per;                  /* us a tick */

static double now(void) { return *clk * per; }

static void clock_init(void) {
  unsigned val;
  unsigned long pa = syssgi(SGI_QUERY_CYCLECNTR, &val);
  int m = getpagesize() - 1, fd = open("/dev/mmem", O_RDONLY);
  char *p = mmap(0, m, PROT_READ, MAP_PRIVATE, fd, pa & ~(unsigned long)m);
  if (p == (char *)MAP_FAILED) { perror("clock"); exit(1); }
  clk = (volatile unsigned long long *)(p + (pa & m));
  per = val / 1e6;
  printf("clock %d bits, %u ps\n", (int)syssgi(SGI_CYCLECNTR_SIZE), val);
}

static unsigned work(int n) {
  unsigned x = 1;
  int i;
  for (i = 0; i < n; i++) x = (x << 3) + (x >> 5) + i;
  return x;
}

static void worker(void *arg, size_t sz) {
  proc_t *p = arg;
  int me = p - P, seen = 0;
  prctl(PR_TERMCHILD);
  p->pid = getpid();
  if (getppid() == 1) _exit(0);
  for (;;) {
    while (w.n <= me) { p->ready = 0; blockproc(p->pid); }
    seen = w.go;
    p->ready = 1;
    while (w.n > me) {
      if (w.go == seen) { p->spins++; continue; }
      seen = w.go;
      p->t0 = now();
      p->x = work(w.size);
      p->t1 = now();
      __synchronize();
      p->fin = seen;
    }
  }
}

static int cmp(const void *a, const void *b) {
  double d = *(double *)a - *(double *)b;
  return d < 0 ? -1 : d > 0;
}
static double med(double *v, int n) { qsort(v, n, sizeof *v, cmp); return v[n / 2]; }

static void procs(int n) {          /* n processes wait for work from here on, the rest are blocked */
  int i, old = w.n;
  w.n = n;
  for (i = old; i < n; i++) unblockproc(P[i].pid);
  for (i = 1; i < n; i++) while (!P[i].ready) P[0].spins++;
}

static double one[16];              /* a piece's time with one process */

static void test(int n, int size, int rounds, int k) {
  static double wall[MAXR], most[MAXR], late[MAXR];
  double sum = 0, tg, te, m, l, c, first = 0;
  int r, i;
  w.size = size;
  for (r = 0; r < rounds; r++) {
    tg = now();
    w.go++;
    P[0].t0 = now();
    P[0].x = work(size);
    P[0].t1 = now();
    for (i = 1; i < n; i++) while (P[i].fin != w.go) P[0].spins++;
    te = now();
    m = l = 0;
    for (i = 0; i < n; i++) {
      c = P[i].t1 - P[i].t0;
      sum += c;
      if (c > m) m = c;
      if (P[i].t0 - tg > l) l = P[i].t0 - tg;
    }
    wall[r] = te - tg;
    most[r] = m;
    late[r] = l;
    if (!r) first = te - tg;
  }
  m = med(wall, rounds);
  if (n == 1) one[k] = m;
  printf("%2d procs  piece %6.0f us: wall %6.0f (first %6.0f)  each %6.0f  longest %6.0f"
         "  start late %6.1f  faster %5.2f\n",
         n, one[k], m, first, sum / rounds / n, med(most, rounds), med(late, rounds), n * one[k] / m);
  fflush(stdout);
}

int main(int argc, char **argv) {
  static int counts[] = {1, 2, 4, 8, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23};
  static int rounds[] = {100, 40};
  static double len[] = {1000, 5000};
  int i, k, j, cpus = sysmp(MP_NAPROCS), most = cpus - 1 > 23 ? 23 : cpus - 1;
  double t, rate;
  unsigned s;
  char *stack;
  clock_init();
  prctl(PR_SETEXITSIG, 0);
  w.n = 1;
  P[0].pid = getpid();
  for (i = 1; i < most; i++) {
    P[i].pid = -1;
    stack = malloc(65536);
    /* (PR_NOLIBC: libc's locks are made for 8 processes of a share group) */
    if (sprocsp(worker, PR_SALL | PR_NOLIBC, (void *)&P[i], stack + 65536 - 64, 65536 - 64) < 0) {
      perror("sproc");
      exit(1);
    }
  }
  for (i = 1; i < most; i++) while (*(volatile pid_t *)&P[i].pid < 0) ;
  sginap(20);
  for (i = 0; i < 3; i++) {
    t = now();
    P[0].x = work(10000000);
    t = now() - t;
    rate = 10000000 / t;
  }
  printf("%d CPUs, one process: %.1f rounds a us\n", cpus, rate);
  for (j = 0; j < 2; j++) for (i = 0; i < sizeof counts / sizeof *counts && counts[i] <= most; i++) {
    procs(1);
    sginap(2);
    for (k = 0; k < 2; k++) {
      if (k == 0) procs(counts[i]);
      test(counts[i], (int)(len[k] * rate), rounds[k], k);
    }
  }
  printf("done\n");
  s = 0;
  for (i = 0; i < most; i++) s += P[i].x;
  return s == 12345;
}
