/* sys.c [-p N] [MS [ROUNDS [TEST...]]]: what the kernel's own code costs: one process makes a system call
   over and over, for about MS milliseconds each (50), ROUNDS times (3); the fastest round of each is
   printed.  With -p N (2 to 24) N processes make the same call side by side, each with files, pipes and
   sockets of its own, and the mean of their times is printed beside what one alone needs: what
   they wait for each other, in IRIX's locks or in the emulator's.  Every test, or the named ones:

     getppid   next to nothing but the way in and out
     gettime   gettimeofday (IRIX 6.2: always 1 us, as its clock goes on by 1 us a call that comes sooner)
     lseek     a file's position
     sigmask   sigprocmask, twice
     signal    kill(itself): the handler runs and returns
     select    on 16 descriptors, nothing to wait for
     stat      /usr/include/sys/types.h
     open      the same: open and close
     zero1     a byte from /dev/zero; zero16k: 16 KB
     file1     a byte of a file in memory; file16k: 16 KB
     write16k  16 KB over the same place of a file
     pipe1     a byte through a pipe and back out; pipe4k: 4 KB
     sock1     the same through a pair of sockets
     map       four pages of /dev/zero mapped, touched and unmapped
     brk       the heap 64 KB up and down
     fork      a child that ends at once

   Without a call, to compare with (not among "every test"; IRIX 6.x):
     compute   1,000 steps of integer arithmetic in registers
     memory    64 KB of its own read
     own       100 atomic additions to a word of its own
     shared    100 to one word of all the processes

   Nothing else may run on the host meanwhile.  Builds with cc on IRIX 5.3 and later. */
#include <stdio.h>
#include <stdlib.h>
#include <fcntl.h>
#include <unistd.h>
#include <signal.h>
#include <string.h>
#include <sys/types.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <sys/wait.h>
#include <sys/mman.h>
#include <sys/socket.h>

static char buf[16384], name[64];
static int zero, file, p[2], s[2];
static volatile int got;
static sigset_t set, old;

static double now(void) {           /* us */
  struct timeval t;
  gettimeofday(&t, 0);
  return (t.tv_sec % 100000) * 1e6 + t.tv_usec;
}
static void handler() { got++; }

static void t_getppid(void) { getppid(); }
static void t_gettime(void) { struct timeval t; gettimeofday(&t, 0); }
static void t_lseek(void) { lseek(file, 0, SEEK_SET); }
static void t_sigmask(void) { sigprocmask(SIG_BLOCK, &set, &old); sigprocmask(SIG_SETMASK, &old, 0); }
static void t_signal(void) { kill(getpid(), SIGUSR1); }
static void t_select(void) {
  fd_set f;
  struct timeval t;
  int i;
  FD_ZERO(&f);
  for (i = 0; i < 16; i++) FD_SET(p[0], &f);
  FD_SET(s[0], &f);
  t.tv_sec = t.tv_usec = 0;
  select(16, &f, 0, 0, &t);
}
static void t_stat(void) { struct stat b; stat("/usr/include/sys/types.h", &b); }
static void t_open(void) { close(open("/usr/include/sys/types.h", O_RDONLY)); }
static void t_zero1(void) { read(zero, buf, 1); }
static void t_zero16k(void) { read(zero, buf, 16384); }
static void t_file1(void) { lseek(file, 5, SEEK_SET); read(file, buf, 1); }
static void t_file16k(void) { lseek(file, 0, SEEK_SET); read(file, buf, 16384); }
static void t_write16k(void) { lseek(file, 0, SEEK_SET); write(file, buf, 16384); }
static void t_pipe1(void) { write(p[1], buf, 1); read(p[0], buf, 1); }
static void t_pipe4k(void) { write(p[1], buf, 4096); read(p[0], buf, 4096); }
static void t_sock1(void) { write(s[1], buf, 1); read(s[0], buf, 1); }
static void t_map(void) {
  int i, n = getpagesize();
  char *m = (char *)mmap(0, 4 * n, PROT_READ | PROT_WRITE, MAP_PRIVATE, zero, 0);
  for (i = 0; i < 4; i++) m[i * n] = 1;
  munmap(m, 4 * n);
}
static void t_brk(void) { sbrk(65536); sbrk(-65536); }
static void t_fork(void) { int c = fork(); if (!c) _exit(0); waitpid(c, 0, 0); }

/* what the processes share: each on a line of its own */
static struct { volatile int n; char fill[252]; } *word;
static volatile int *sync_n, *sync_go;
static double *each;
static int me, procs = 1;
static volatile int sink;
static int walk[16384];
static void t_compute(void) { int i, x = me; for (i = 0; i < 1000; i++) x = x * 5 + (x >> 3) + i; sink = x; }
static void t_memory(void) { int i, x = 0; for (i = 0; i < 16384; i += 8) x += walk[i]; sink = x; }
#if defined(__mips) && defined(_ABIN32) && _MIPS_SIM == _ABIN32
static void t_own(void) { int i; for (i = 0; i < 100; i++) __add_and_fetch(&word[1 + me].n, 1); }
static void t_shared(void) { int i; for (i = 0; i < 100; i++) __add_and_fetch(&word[0].n, 1); }
static int add(volatile int *a) { return __add_and_fetch(a, 1); }
#else
static void t_own(void) {}
static void t_shared(void) {}
static int add(volatile int *a) { return ++*a; }    /* (one process only) */
#endif
static void meet(void) {            /* all the processes are here */
  int turn = *sync_go;
  if (procs == 1) return;
  if (add(sync_n) == procs) { *sync_n = 0; *sync_go = turn + 1; }
  else while (*sync_go == turn);
}

static struct { char *name; void (*f)(void); } t[] = {
  { "getppid", t_getppid }, { "gettime", t_gettime }, { "lseek", t_lseek }, { "sigmask", t_sigmask }, { "signal", t_signal },
  { "select", t_select }, { "stat", t_stat }, { "open", t_open }, { "zero1", t_zero1 }, { "zero16k", t_zero16k }, { "file1", t_file1 },
  { "file16k", t_file16k }, { "write16k", t_write16k }, { "pipe1", t_pipe1 }, { "pipe4k", t_pipe4k }, { "sock1", t_sock1 },
  { "map", t_map }, { "brk", t_brk }, { "fork", t_fork },
  { "compute", t_compute }, { "memory", t_memory }, { "own", t_own }, { "shared", t_shared }
};
#define CALLS 19                    /* the tests with a call */

int main(int argc, char **argv) {
  double ms, best, d, a, sum = 0, alone;
  int rounds, i, r, k, n;
  char *m;
  struct sigaction sa;
  if (argc > 2 && !strcmp(argv[1], "-p")) { procs = atoi(argv[2]); argc -= 2; argv += 2; }
  ms = argc > 1 ? atof(argv[1]) : 50;
  rounds = argc > 2 ? atoi(argv[2]) : 3;
  if (procs < 1 || procs > 24) procs = 1;
  m = (char *)mmap(0, 65536, PROT_READ | PROT_WRITE, MAP_SHARED, open("/dev/zero", O_RDWR), 0);
  word = (void *)(m + 32768);
  sync_n = (int *)m; sync_go = (int *)(m + 256); each = (double *)(m + 512);
  for (i = 1; i < procs; i++) if (!fork()) { me = i; break; }
  memset(&sa, 0, sizeof sa);
  sa.sa_handler = handler;
  sigaction(SIGUSR1, &sa, 0);
  sigemptyset(&set);
  sigaddset(&set, SIGUSR2);
  sprintf(name, "/tmp/sys.%d", (int)getpid());
  zero = open("/dev/zero", O_RDWR);
  file = open(name, O_RDWR | O_CREAT, 0600);
  write(file, buf, sizeof buf);
  pipe(p);
  socketpair(AF_UNIX, SOCK_STREAM, 0, s);
  for (i = 0; i < (int)(sizeof t / sizeof *t); i++) {
    for (k = 3; k < argc && strcmp(argv[k], t[i].name); k++);
    if (argc > 3 ? k == argc : i >= CALLS) continue;
    meet();
    if (!me) {                          /* (the first one alone, the others wait) */
      for (n = 16;; n *= 4) {           /* how many fit a fourth of the time */
        a = now();
        for (k = 0; k < n; k++) t[i].f();
        d = now() - a;
        if (d > ms * 250) break;
      }
      n = (int)(n * ms * 1000 / d) + 1;
      each[30] = n;
      for (alone = 1e30, r = 0; procs > 1 && r < rounds; r++) {
        a = now();
        for (k = 0; k < n; k++) t[i].f();
        d = (now() - a) / n;
        if (d < alone) alone = d;
      }
    }
    meet();
    n = (int)each[30];
    best = 1e30;
    for (r = 0; r < rounds; r++) {
      meet();
      a = now();
      for (k = 0; k < n; k++) t[i].f();
      each[me] = (now() - a) / n;
      meet();
      for (d = 0, k = 0; k < procs; k++) d += each[k] / procs;
      if (d < best) best = d;
    }
    if (me) continue;
    if (procs == 1) printf("S %-8s %8.3f us\n", t[i].name, best);
    else printf("S %-8s %8.3f us with %d processes, %8.3f alone: %.2f times\n", t[i].name, best, procs, alone, best / alone);
    fflush(stdout);
    sum += best;
  }
  unlink(name);
  if (me) return 0;
  while (wait(0) > 0);
  printf("sys: done\n");
  return 0;
}
