/* start.c [PROCESSES [ROUNDS [LOOPS [AFFINITY]]]]: when new processes begin, where, and whether they run
   at once (IRIX 6.5).

   Process 0 forks PROCESSES (4) children one after the other, as make -j or a shell's pipe does; each
   stores when it first runs and on which CPU, computes LOOPS (400,000) loops and ends; process 0
   waits for them all.  ROUNDS (100) times.  It prints, in us, the medians

     fork        what the call took process 0
     begins      from the call's start until the child runs
     computes    the child's loops
     gone        from the child's last word until process 0 has it from wait (the last one alone)

   for each child, then the whole round and how many CPUs the children had between them.

   AFFINITY 0 turns IRIX's affinity off for them all (schedctl MPTS_AFFINITY_OFF; 1, as it is).  With it
   a process that has run and must give up its CPU is held there until the CPU's next clock tick, up to
   10 ms: no idle CPU takes it before that.  A fork's child runs first, on its parent's CPU, so the
   parent waits for the child's end or the tick, and starts its next child then.
   Times come from the machine's own counter, mapped (SGI_QUERY_CYCLECNTR); the CPU is the PRDA's.
   cc -n32 -mips3 -O2 start.c */
#include <stdio.h>
#include <stdlib.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <sys/mman.h>
#include <sys/prctl.h>
#include <sys/schedctl.h>
#include <sys/syssgi.h>

#define MAXP 16
#define MAXR 1000

typedef struct {                    /* a child's words, in cache lines of their own */
  volatile double from, to;
  volatile int cpu, cpu2;
  char pad[256 - 24];
} kid_t;
static kid_t *K;                    /* shared */
static volatile unsigned long long *clk;
static double per;                  /* us a tick */
static double forked[MAXP][MAXR], begins[MAXP][MAXR], computes[MAXP][MAXR], whole[MAXR], gone[MAXR];
static volatile int sink;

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
static double med(double *v, int n) { qsort(v, n, sizeof *v, up); return v[n / 2]; }

int main(int argc, char **argv) {
  int n = argc > 1 ? atoi(argv[1]) : 4, rounds = argc > 2 ? atoi(argv[2]) : 100;
  int loops = argc > 3 ? atoi(argv[3]) : 400000, r, i, j, fd, hist[MAXP + 1], same = 0, moved = 0;
  if (n < 1 || n > MAXP || rounds < 1 || rounds > MAXR) { printf("start [PROCESSES [ROUNDS [LOOPS [AFFINITY]]]]\n"); return 1; }
  if (argc > 4 && !atoi(argv[4]) && schedctl(MPTS_AFFINITY_OFF, 0) == -1) { perror("schedctl"); return 1; }
  clock_init();
  fd = open("/dev/zero", O_RDWR);
  K = mmap(0, 16384, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
  if (K == (kid_t *)-1) { perror("/dev/zero"); return 1; }
  for (i = 0; i <= n; i++) hist[i] = 0;
  for (r = 0; r < rounds; r++) {
    double at[MAXP], t0 = now(), end = 0;
    int me = PRDA->t_sys.t_cpu, cpus = 0;
    for (i = 0; i < n; i++) {
      at[i] = now();
      if (!fork()) {
        K[i].from = now();
        K[i].cpu = PRDA->t_sys.t_cpu;
        for (j = 0; j < loops; j++) sink++;
        K[i].cpu2 = PRDA->t_sys.t_cpu;
        K[i].to = now();
        _exit(0);
      }
      forked[i][r] = now() - at[i];
    }
    for (i = 0; i < n; i++) wait(0);
    whole[r] = now() - t0;
    for (i = 0; i < n; i++) {
      begins[i][r] = K[i].from - at[i];
      computes[i][r] = K[i].to - K[i].from;
      if (K[i].to > end) end = K[i].to;
      same += K[i].cpu == me;
      moved += K[i].cpu != K[i].cpu2;
      for (j = 0; j < i && K[j].cpu2 != K[i].cpu2; j++) ;
      cpus += j == i;
    }
    gone[r] = t0 + whole[r] - end;
    hist[cpus]++;
  }
  printf("%d processes, %d rounds, %d loops each, affinity %s; medians, us\n", n, rounds, loops,
         schedctl(MPTS_AFFINITY_GET, 0) ? "off" : "on");
  for (i = 0; i < n; i++)
    printf("  child %2d   fork %7.1f   begins %7.1f   computes %7.1f\n", i,
           med(forked[i], rounds), med(begins[i], rounds), med(computes[i], rounds));
  printf("  the round %.1f, its last wait %.1f after the last child's end\n", med(whole, rounds), med(gone, rounds));
  printf("  children on process 0's CPU at first %d of %d, moved later %d; rounds by CPUs used:", same, n * rounds, moved);
  for (i = 1; i <= n; i++) printf(" %d: %d", i, hist[i]);
  printf("\n");
  return 0;
}
