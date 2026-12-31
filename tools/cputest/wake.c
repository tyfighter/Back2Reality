/* wake.c [BUSY [ROUNDS]]: what it costs when one process waits for another, with BUSY processes
   computing all the while.  Each line: the test, how many times round, the time, the time of one.

     ping    two processes, two pipes, a byte each way
     sem     the same with System V semaphores
     ring8   a byte round eight processes
     pings3  three pairs of ping at once
     farm4/7 a round of work for 4 or 7 processes, each some 20,000 loops, and back
     fork    a process that ends at once; exec: the same running /bin/ls
     spawn4/8  4 or 8 processes that compute 400,000 loops, started and waited for
     disk    a sector from the root disk's raw device
     callsN  N processes at once, each a byte through a pipe of its own: two system calls a round
     compN   N processes computing at once (on cycle time, docs/timing.md, as long as one)
     xfonts, xtree, xprop  X clients run one after another (when DISPLAY's server answers)

   The last line compares the time of day with the clock's ticks: what is lost, the CPU with the
   clock didn't count.  Not on IRIX 5.3 on the Power Series, whose time of day is those ticks: only
   the host's clock shows a lost one there.  Builds with cc on IRIX 5.3 and later.  wake.pl is most
   of this in perl, for a 6.5 disk without a compiler. */
#include <stdio.h>
#include <stdlib.h>
#include <fcntl.h>
#include <unistd.h>
#include <signal.h>
#include <string.h>
#include <sys/types.h>
#include <sys/time.h>
#include <sys/times.h>
#include <sys/wait.h>
#include <sys/ipc.h>
#include <sys/sem.h>

static char b[1];
static volatile int sink;

static double now(void) {           /* ms */
  struct timeval t;
  gettimeofday(&t, 0);
  return (t.tv_sec % 100000) * 1e3 + t.tv_usec / 1e3;
}
static double ticks(void) { struct tms b; return times(&b) * 10.0; }
static void done(char *name, int n, double t) {
  t = now() - t;
  printf("T %-7s %6d  %8.1f ms  %9.1f us each\n", name, n, t, t * 1000 / n);
  fflush(stdout);
}
static void nap(long us) { struct timeval t; t.tv_sec = 0; t.tv_usec = us; select(0, 0, 0, 0, &t); }
static int up(int s, int i, int v) {
  struct sembuf o;
  o.sem_num = i;
  o.sem_op = v;
  o.sem_flg = 0;
  return semop(s, &o, 1);
}
static void work(int n) { int i; for (i = 0; i < n; i++) sink += i; }
static void reap(int *p, int n) { int i; for (i = 0; i < n; i++) waitpid(p[i], 0, 0); }

static void pingpong(int n, int report) {
  int a[2], c[2], i, p;
  double t;
  pipe(a);
  pipe(c);
  if (!(p = fork())) {
    for (i = 0; i < n; i++) { read(a[0], b, 1); write(c[1], b, 1); }
    _exit(0);
  }
  t = now();
  for (i = 0; i < n; i++) { write(a[1], "x", 1); read(c[0], b, 1); }
  if (report) done("ping", n, t);
  waitpid(p, 0, 0);
  close(a[0]); close(a[1]); close(c[0]); close(c[1]);
}

static void semas(int n) {
  int s = semget(IPC_PRIVATE, 2, 0600 | IPC_CREAT), i, p;
  double t;
  if (s < 0) { printf("T sem none\n"); return; }
  if (!(p = fork())) { for (i = 0; i < n; i++) { up(s, 0, -1); up(s, 1, 1); } _exit(0); }
  t = now();
  for (i = 0; i < n; i++) { up(s, 0, 1); up(s, 1, -1); }
  done("sem", n, t);
  waitpid(p, 0, 0);
  semctl(s, 0, IPC_RMID, 0);
}

static void ring(int n) {
  int f[9][2], p[8], k, i;
  double t;
  for (k = 0; k < 9; k++) pipe(f[k]);
  for (k = 0; k < 8; k++) if (!(p[k] = fork())) {
    for (i = 0; i < n; i++) { read(f[k][0], b, 1); write(f[k + 1][1], b, 1); }
    _exit(0);
  }
  t = now();
  for (i = 0; i < n; i++) { write(f[0][1], "x", 1); read(f[8][0], b, 1); }
  done("ring8", n, t);
  reap(p, 8);
  for (k = 0; k < 9; k++) { close(f[k][0]); close(f[k][1]); }
}

static void pings(int n, int np) {
  int p[8], q;
  char nm[16];
  double t = now();
  for (q = 0; q < np; q++) if (!(p[q] = fork())) { pingpong(n, 0); _exit(0); }
  reap(p, np);
  sprintf(nm, "pings%d", np);
  done(nm, n, t);
}

static void farm(int n, int np, int w) {
  int s = semget(IPC_PRIVATE, 2, 0600 | IPC_CREAT), p[8], q, i;
  char nm[16];
  double t;
  if (s < 0) return;
  for (q = 0; q < np; q++) if (!(p[q] = fork())) {
    for (i = 0; i < n; i++) { up(s, 0, -1); work(w); up(s, 1, 1); }
    _exit(0);
  }
  t = now();
  for (i = 0; i < n; i++) { up(s, 0, np); up(s, 1, -np); }
  sprintf(nm, "farm%d", np);
  done(nm, n, t);
  reap(p, np);
  semctl(s, 0, IPC_RMID, 0);
}

static void forks(int n) {
  int i, p;
  double t = now();
  for (i = 0; i < n; i++) { if (!(p = fork())) _exit(0); waitpid(p, 0, 0); }
  done("fork", n, t);
}

static void execs(int n) {
  int i, p;
  double t = now();
  for (i = 0; i < n; i++) {
    if (!(p = fork())) {
      close(1);
      open("/dev/null", 1);
      execl("/bin/ls", "ls", "/etc/passwd", (char *)0);
      _exit(1);
    }
    waitpid(p, 0, 0);
  }
  done("exec", n, t);
}

static void spawn(int n, int np, int w) {
  int i, q, p[8];
  char nm[16];
  double t = now();
  for (i = 0; i < n; i++) {
    for (q = 0; q < np; q++) if (!(p[q] = fork())) { work(w); _exit(0); }
    reap(p, np);
  }
  sprintf(nm, "spawn%d", np);
  done(nm, n, t);
}

static void disk(int n) {
  static char buf[4096];
  int f = open("/dev/rdsk/dks0d1s0", 0), i;
  double t;
  if (f < 0) return;
  t = now();
  for (i = 0; i < n; i++) { lseek(f, (i * 7919L % 20000) * 512, 0); read(f, buf, 512); }
  done("disk", n, t);
  close(f);
}

/* np processes at once, all started by the end of a pipe: each computes (calls 0) or makes system calls */
static void together(char *name, int np, int n, int calls) {
  int p[8], q, a[2], c[2], i;
  char nm[16];
  double t;
  pipe(a);
  for (q = 0; q < np; q++) if (!(p[q] = fork())) {
    close(a[1]);
    if (calls) pipe(c);
    read(a[0], b, 1);
    if (calls) for (i = 0; i < n; i++) { write(c[1], "x", 1); read(c[0], b, 1); }
    else work(n);
    _exit(0);
  }
  nap(300000);
  t = now();
  close(a[0]);
  close(a[1]);
  reap(p, np);
  sprintf(nm, "%s%d", name, np);
  done(nm, calls ? n : 1, t);
}

static void prog(char *nm, int n, char *c) {
  int i;
  double t = now();
  for (i = 0; i < n; i++) system(c);
  done(nm, n, t);
}

static void stall(int s) { printf("T alarm\n"); exit(1); }

int main(int argc, char **argv) {
  double n0 = now(), k0 = ticks(), n, k;
  int r, q, p[8], bg = argc > 1 ? atoi(argv[1]) : 0, rounds = argc > 2 ? atoi(argv[2]) : 2;
  signal(SIGALRM, stall);
  alarm(100);
  for (q = 0; q < bg && q < 8; q++) if (!(p[q] = fork())) { for (;;) sink++; }
  if (bg) sleep(1);
  for (r = 0; r < rounds; r++) {
    pingpong(2000, 1);
    semas(2000);
    ring(400);
    pings(1000, 3);
    farm(500, 4, 20000);
    farm(500, 7, 20000);
    forks(150);
    execs(60);
    spawn(40, 4, 400000);
    spawn(20, 8, 400000);
    disk(300);
    together("calls", 1, 10000, 1);
    together("calls", 4, 10000, 1);
    together("calls", 8, 10000, 1);
    together("comp", 1, 20000000, 0);
    together("comp", 8, 20000000, 0);
    if (getenv("DISPLAY") && system("/usr/bin/X11/xprop -root > /dev/null 2>&1") == 0) {
      prog("xfonts", 6, "/usr/bin/X11/xlsfonts -l > /dev/null 2>&1");
      prog("xtree", 10, "/usr/bin/X11/xwininfo -root -tree > /dev/null 2>&1");
      prog("xprop", 15, "/usr/bin/X11/xprop -root > /dev/null 2>&1");
    }
  }
  for (q = 0; q < bg && q < 8; q++) kill(p[q], 9);
  n = now() - n0;
  k = ticks() - k0;
  printf("T clock %.0f ms, ticks %.0f ms: %.0f lost\nT end\n", n, k, n - k);
  return 0;
}
