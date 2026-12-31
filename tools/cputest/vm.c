/* vm.c [SECONDS [PROCESSES]]: does a program always see the memory it has mapped now?

   The emulator keeps the R4000's translations longer than the hardware's TLB could (docs/r4k.md
   "Kept translations") and drops them when IRIX takes a page away.  If it ever missed one, a
   program would read what was there before, or store where it may not.  PROCESSES (8 unless given)
   each do this for SECONDS (10), everything at the same addresses, with other pages read in
   between so that the TLB's entries get replaced:
     map     a file's pages where another file's were (mmap over them), then nothing but zeros
     fork    parent and child each store into what they shared: neither may see the other's
     protect pages made read-only or unreadable: every store or load there must fail (SIGSEGV)
     heap    the heap given back and taken again (sbrk): zeros
     share   (sproc) one process maps files at an address in turn while two others read it
   Prints the rounds of each and what was wrong, which must be nothing; ends with "vm: good".

   Builds with cc on IRIX 5.3 (-mips1), 6.2 and 6.5 (-n32 -mips3). */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <fcntl.h>
#include <signal.h>
#include <setjmp.h>
#include <sys/types.h>
#include <sys/time.h>
#include <sys/wait.h>
#include <sys/mman.h>
#include <sys/prctl.h>

#define NPG   24                                  /* pages of the place everything happens at */
#define NPUSH 160                                 /* pages read to push entries out of the TLB */
#define NKIND 5

static long pgsz;
static char *place, *push;
static int fd[4], fdzero;
static double until;
static volatile unsigned sink;

/* what the processes found, in memory they share */
struct tally { int rounds[NKIND], wrong[NKIND], first[NKIND][4]; };
static struct tally *T, *my;
static const char *kind[NKIND] = { "map", "fork", "protect", "heap", "share" };

static double now(void)
{
  struct timeval t;
  gettimeofday(&t, 0);
  return t.tv_sec + t.tv_usec * 1e-6;
}

static void wrong(int k, int where, int got, int want)
{
  if (!my->wrong[k]++) {
    my->first[k][0] = where; my->first[k][1] = got; my->first[k][2] = want;
  }
}

static void pressure(int n)
{
  int i;
  for (i = 0; i < n; i++) sink += *(volatile unsigned *)(push + (long)i * pgsz);
}

#define WORD(p, i, o) (*(volatile unsigned *)((p) + (long)(i) * pgsz + (o)))

static void *map_at(char *at, int n, int prot, int flags, int f)
{
  void *p = mmap(at, n * pgsz, prot, flags | MAP_FIXED, f, 0);
  if (p == (void *)-1) { perror("mmap"); exit(2); }
  return p;
}

/* page i of file f holds (f + 1) << 16 | i in every word */
static int make_file(int f)
{
  char name[64];
  unsigned *b = malloc(pgsz);
  int d, i, j;
  sprintf(name, "/usr/tmp/vm%d.%d", (int)getpid(), f);
  d = open(name, O_RDWR | O_CREAT | O_TRUNC, 0600);
  if (d < 0) { perror(name); exit(2); }
  for (i = 0; i < NPG; i++) {
    for (j = 0; j < pgsz / 4; j++) b[j] = (unsigned)(f + 1) << 16 | i;
    if (write(d, b, pgsz) != pgsz) { perror("write"); exit(2); }
  }
  unlink(name);
  free(b);
  return d;
}

static void t_map(int r)
{
  int f = r % 4, i, o = (r * 148) % (pgsz / 4) * 4;
  map_at(place, NPG, PROT_READ, MAP_SHARED, fd[f]);
  for (i = 0; i < NPG; i++) if (WORD(place, i, o) != ((unsigned)(f + 1) << 16 | i)) wrong(0, i, WORD(place, i, o), (f + 1) << 16 | i);
  pressure(NPUSH);
  for (i = 0; i < NPG; i++) if (WORD(place, i, o) != ((unsigned)(f + 1) << 16 | i)) wrong(0, i, WORD(place, i, o), (f + 1) << 16 | i);
  if (r % 3 == 0) {
    map_at(place, NPG, PROT_READ | PROT_WRITE, MAP_PRIVATE, fdzero);
    for (i = 0; i < NPG; i++) if (WORD(place, i, o)) wrong(0, 1000 + i, WORD(place, i, o), 0);
    for (i = 0; i < NPG; i++) WORD(place, i, o) = r + i;
    pressure(NPUSH / 2);
    for (i = 0; i < NPG; i++) if (WORD(place, i, o) != r + i) wrong(0, 2000 + i, WORD(place, i, o), r + i);
  }
  my->rounds[0]++;
}

static void t_fork(int r)
{
  int a[2], b[2], i, st, o = (r * 52) % (pgsz / 4) * 4;
  char c = 0;
  pid_t p;
  map_at(place, NPG, PROT_READ | PROT_WRITE, MAP_PRIVATE, fdzero);
  for (i = 0; i < NPG; i++) WORD(place, i, o) = 100000 + r + i;
  pressure(NPUSH);
  for (i = 0; i < NPG; i++) WORD(place, i, o)++;
  if (pipe(a) < 0 || pipe(b) < 0) { perror("pipe"); exit(2); }
  p = fork();
  if (p < 0) { perror("fork"); exit(2); }
  if (p == 0) {                                   /* the child: waits until the parent has stored */
    for (i = 0; i < NPG; i += 2) WORD(place, i, o) = 300000 + r + i;
    pressure(NPUSH / 4);
    write(b[1], &c, 1);
    read(a[0], &c, 1);
    for (i = 0; i < NPG; i++) {
      int w = i & 1 ? 100001 + r + i : 300000 + r + i;
      if (WORD(place, i, o) != w) wrong(1, i, WORD(place, i, o), w);
    }
    _exit(0);
  }
  if (r & 1) read(b[0], &c, 1);
  for (i = 0; i < NPG; i++) if (WORD(place, i, o) != 100001 + r + i) wrong(1, 1000 + i, WORD(place, i, o), 100001 + r + i);
  for (i = 0; i < NPG; i++) WORD(place, i, o) = 200000 + r + i;
  write(a[1], &c, 1);
  if (!(r & 1)) read(b[0], &c, 1);
  waitpid(p, &st, 0);
  for (i = 0; i < NPG; i++) if (WORD(place, i, o) != 200000 + r + i) wrong(1, 2000 + i, WORD(place, i, o), 200000 + r + i);
  close(a[0]); close(a[1]); close(b[0]); close(b[1]);
  my->rounds[1]++;
}

static sigjmp_buf back;
static void caught(int s) { siglongjmp(back, 1); }

static int faults(char *p, int store)             /* 1: the access was refused */
{
  if (sigsetjmp(back, 1)) return 1;
  if (store) *(volatile unsigned *)p = 0xbad;
  else sink += *(volatile unsigned *)p;
  return 0;
}

static void t_protect(int r)
{
  int i, o = (r * 20) % (pgsz / 4) * 4;
  map_at(place, NPG, PROT_READ | PROT_WRITE, MAP_PRIVATE, fdzero);
  for (i = 0; i < NPG; i++) WORD(place, i, o) = 7 * r + i;
  pressure(r % NPUSH);
  if (mprotect(place, NPG * pgsz, PROT_READ)) { perror("mprotect"); exit(2); }
  for (i = r % 3; i < NPG; i += 3) {
    if (!faults(place + i * pgsz + o, 1)) wrong(2, i, 1, 0);
    if (WORD(place, i, o) != 7 * r + i) wrong(2, 1000 + i, WORD(place, i, o), 7 * r + i);
  }
  pressure(NPUSH - r % NPUSH);
  if (mprotect(place, NPG * pgsz, PROT_NONE)) { perror("mprotect"); exit(2); }
  for (i = r % 5; i < NPG; i += 5) if (!faults(place + i * pgsz + o, 0)) wrong(2, 2000 + i, 1, 0);
  if (mprotect(place, NPG * pgsz, PROT_READ | PROT_WRITE)) { perror("mprotect"); exit(2); }
  for (i = 0; i < NPG; i++) WORD(place, i, o) += 1;
  for (i = 0; i < NPG; i++) if (WORD(place, i, o) != 7 * r + i + 1) wrong(2, 3000 + i, WORD(place, i, o), 7 * r + i + 1);
  my->rounds[2]++;
}

static void t_heap(int r)
{
  int i, o = (r * 36) % (pgsz / 4) * 4;
  char *h = sbrk(NPG * pgsz), *p;
  if (h == (char *)-1) { perror("sbrk"); exit(2); }
  p = (char *)(((unsigned long)h + pgsz - 1) & ~(pgsz - 1));
  for (i = 0; i < NPG - 1; i++) {
    if (WORD(p, i, o)) wrong(3, i, WORD(p, i, o), 0);
    WORD(p, i, o) = r + 1;
  }
  pressure(NPUSH / 2);
  for (i = 0; i < NPG - 1; i++) if (WORD(p, i, o) != r + 1) wrong(3, 1000 + i, WORD(p, i, o), r + 1);
  for (i = 0; i < NPG - 1; i++) WORD(p, i, o) = 0x5a5a;
  sbrk(-(NPG * pgsz));
  my->rounds[3]++;
}

/* share: gen odd while the mapper changes the pages, even when they are file (gen / 2) % 4's */
static volatile unsigned *gen;
static volatile int *stop;
static void reader(void *a)
{
  int i = 0, n = 0;
  unsigned g, v, want;
  while (!*stop) {
    g = *gen;
    if (g & 1) continue;
    i = (i + 5) % NPG;
    v = WORD(place, i, (n * 12) % 4096);
    want = (g / 2 % 4 + 1) << 16 | i;
    if (*gen == g && v != want) wrong(4, i, v, want);
    if (++n % 64 == 0) pressure(40);
  }
  _exit(0);
}

static void t_share(double t)
{
  int i, st, k;
  pid_t p[2];
  *gen = 0; *stop = 0;
  map_at(place, NPG, PROT_READ, MAP_SHARED, fd[0]);
  for (i = 0; i < 2; i++) if ((p[i] = sproc(reader, PR_SADDR, 0)) < 0) { perror("sproc"); exit(2); }
  while (now() < t) {
    k = *gen / 2 + 1;
    ++*gen;
    map_at(place, NPG, PROT_READ, MAP_SHARED, fd[k % 4]);
    ++*gen;
    for (i = 0; i < NPG; i += 3) if (WORD(place, i, 8) != ((unsigned)(k % 4 + 1) << 16 | i)) wrong(4, 1000 + i, WORD(place, i, 8), (k % 4 + 1) << 16 | i);
    pressure(24);
    my->rounds[4]++;
  }
  *stop = 1;
  for (i = 0; i < 2; i++) waitpid(p[i], &st, 0);
}

static void worker(int n)
{
  struct sigaction sa;
  int r = n * 7, i;
  my = T + n;
  memset(&sa, 0, sizeof sa);
  sa.sa_handler = caught;
  sigaction(SIGSEGV, &sa, 0);
  sigaction(SIGBUS, &sa, 0);
  for (i = 0; i < 4; i++) fd[i] = make_file(i);
  gen = (unsigned *)mmap(0, pgsz, PROT_READ | PROT_WRITE, MAP_SHARED, fdzero, 0);
  stop = (int *)gen + 64;
  if (n % 4 == 3) t_share(until);
  else while (now() < until) {
    t_map(r); t_protect(r); t_heap(r); t_fork(r);
    r++;
  }
  exit(0);
}

int main(int argc, char **argv)
{
  double s = argc > 1 ? atof(argv[1]) : 10;
  int n = argc > 2 ? atoi(argv[2]) : 8, i, k, j, st, bad = 0, died = 0;
  pgsz = getpagesize();
  fdzero = open("/dev/zero", O_RDWR);
  T = (struct tally *)mmap(0, (n * sizeof *T + pgsz) & ~(pgsz - 1), PROT_READ | PROT_WRITE, MAP_SHARED, fdzero, 0);
  place = mmap(0, NPG * pgsz, PROT_READ | PROT_WRITE, MAP_PRIVATE, fdzero, 0);
  push = mmap(0, NPUSH * pgsz, PROT_READ | PROT_WRITE, MAP_PRIVATE, fdzero, 0);
  if (T == (void *)-1 || place == (char *)-1 || push == (char *)-1) { perror("mmap"); return 2; }
  for (i = 0; i < NPUSH; i++) WORD(push, i, 0) = i;
  printf("vm: pages of %ld bytes, %d processes for %g s\n", pgsz, n, s);
  fflush(stdout);
  until = now() + s;
  for (i = 0; i < n; i++) if (fork() == 0) worker(i);
  while (wait(&st) > 0) if (st) { died++; printf("a process ended with status %#x\n", st); }
  for (k = 0; k < NKIND; k++) {
    int r = 0, w = 0;
    for (i = 0; i < n; i++) { r += T[i].rounds[k]; w += T[i].wrong[k]; }
    printf("%-8s %7d rounds, %d wrong\n", kind[k], r, w);
    for (i = j = 0; i < n && w && j < 4; i++) if (T[i].wrong[k]) {
      printf("         process %d: %d wrong, the first at %d: %#x, not %#x\n", i, T[i].wrong[k], T[i].first[k][0], T[i].first[k][1], T[i].first[k][2]);
      j++;
    }
    bad += w;
  }
  if (bad || died) printf("vm: %d WRONG, %d processes died\n", bad, died);
  else printf("vm: good\n");
  return bad || died;
}
