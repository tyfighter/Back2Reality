/* arrive.c [WORKERS [ROUNDS]]: how late the processes that one wakes arrive (IRIX 6.5: sproc,
   blockproc, unblockproc).

   A program that shares its work with processes of its own lets them sleep while it has none for
   them: blockproc.  Process 0 wakes WORKERS (4) of them with unblockproc, one after the other, as a
   game does at the start of every frame, and waits in a loop until the last has stored the time at
   which it ran again; ROUNDS (200) times for each length of the sleep, which process 0 spends
   computing or, in the lines that say so, asleep itself (select).  It prints, in us,

     a call      what one unblockproc takes process 0
     first       from the start of the first call to the first process there
     last        ... to the last one there: the median, what 90% of the rounds stay under, the most

   Times come from the machine's own counter, mapped (SGI_QUERY_CYCLECNTR).
   cc -n32 -mips3 -O2 arrive.c */
#include <stdio.h>
#include <stdlib.h>
#include <fcntl.h>
#include <unistd.h>
#include <signal.h>
#include <sys/types.h>
#include <sys/time.h>
#include <sys/mman.h>
#include <sys/prctl.h>
#include <sys/syssgi.h>

#define MAXP 16
#define MAXR 2000

static struct {                     /* a worker's words, in cache lines of their own */
  volatile int go, there;
  volatile double at;
  pid_t pid;
  char pad[256 - 24];
} W[MAXP];
static volatile unsigned long long *clk;
static double per;                  /* us a tick */
static double first[MAXR], last[MAXR], call[MAXR];

static double now(void) { return *clk * per; }
static void clock_init(void) {
  unsigned val;
  long m = getpagesize() - 1;
  unsigned long pa = syssgi(SGI_QUERY_CYCLECNTR, &val);
  int fd = open("/dev/mmem", O_RDONLY);
  char *p = mmap(0, m + 1, PROT_READ, MAP_PRIVATE, fd, pa & ~(unsigned long)m);
  if (p == (char *)-1) { perror("/dev/mmem"); exit(1); }
  clk = (volatile unsigned long long *)(p + (pa & m));
  per = val * 1e-6;                 /* val: picoseconds */
}
static int up(const void *a, const void *b) {
  double d = *(double *)a - *(double *)b;
  return d < 0 ? -1 : d > 0;
}
static void worker(void *a, size_t n) {
  int me = (int)(long)a, seen = 0;
  (void)n;
  W[me].pid = getpid();
  prctl(PR_TERMCHILD);
  for (;;) {
    while (W[me].go == seen) blockproc(W[me].pid);
    seen = W[me].go;
    W[me].at = now();
    W[me].there = seen;
  }
}
static void pause_us(double us, int asleep) {
  double t = now();
  if (asleep) {
    struct timeval v;
    v.tv_sec = 0; v.tv_usec = (long)us;
    select(0, 0, 0, 0, &v);
  } else while (now() - t < us);
}

int main(int argc, char **argv) {
  static double gap[] = { 50, 200, 1000, 5000, 16000 };
  int n = argc > 1 ? atoi(argv[1]) : 4, rounds = argc > 2 ? atoi(argv[2]) : 200, i, r, g, asleep, round = 0;

  if (n < 1 || n > MAXP || rounds < 1 || rounds > MAXR) { printf("arrive [WORKERS [ROUNDS]]\n"); return 1; }
  clock_init();
  prctl(PR_SETEXITSIG, SIGTERM);
  for (i = 0; i < n; i++)
    if (sprocsp(worker, PR_SALL, (void *)(long)i, NULL, 65536) < 0) { perror("sproc"); return 1; }
  for (i = 0; i < n; i++) while (!W[i].pid) pause_us(100, 1);
  printf("%d workers, %d rounds each; us\n", n, rounds);
  printf("%-26s %8s  %21s  %21s\n", "asleep for", "a call", "first: median 90% most", "last: median 90% most");
  for (asleep = 0; asleep < 2; asleep++)
    for (g = 0; g < 5; g++) {
      double c = 0;
      for (r = 0; r < rounds; r++) {
        double t, a = 1e30, b = 0;
        pause_us(gap[g], asleep);
        round++;
        t = now();
        for (i = 0; i < n; i++) { W[i].go = round; unblockproc(W[i].pid); }
        c += (now() - t) / n;
        for (i = 0; i < n; i++) while (W[i].there != round);
        for (i = 0; i < n; i++) {
          if (W[i].at < a) a = W[i].at;
          if (W[i].at > b) b = W[i].at;
        }
        first[r] = a - t; last[r] = b - t;
      }
      qsort(first, rounds, sizeof(double), up);
      qsort(last, rounds, sizeof(double), up);
      printf("%6.0f us, %-14s %8.1f  %7.1f %7.1f %6.0f  %7.1f %7.1f %6.0f\n", gap[g], asleep ? "asleep too" : "computing",
             c / rounds, first[rounds / 2], first[rounds * 9 / 10], first[rounds - 1],
             last[rounds / 2], last[rounds * 9 / 10], last[rounds - 1]);
      fflush(stdout);
    }
  return 0;
}
