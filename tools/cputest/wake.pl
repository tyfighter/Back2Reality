# wake.pl [TIMES | load N | busy | comps]: wake.c's tests in perl, for an IRIX 6.5 disk without a
# compiler (its own /usr/sbin/perl will do): what one process waits for another costs.  Each line: the
# test, how many times round, the time, the time of one.  perl's own work is in every figure (some 10 us
# a round), so compare them only with other runs of this file.
#   TIMES   so many times the usual number of rounds
#   load N  the tests with N processes computing all the while
#   busy    1, 4, 12 and 22 processes at once: computing, in system calls, in stat, forking
#   comps   computing alone and six at once, again and again
use POSIX;
$SIG{'ALRM'} = sub { print "T alarm\n"; exit 1; };
$| = 1;

sub ticks { my @t = POSIX::times(); return $t[0]; }     # the clock processor's interrupts, 10 ms each
sub now {                                               # in 10 ms: gettimeofday, the system call
  my $tv = "\0" x 8;
  syscall(1128, $tv, 0);
  my ($s, $u) = unpack("LL", $tv);
  $s0 = $s if !defined $s0;
  return ($s - $s0) * 100 + $u / 10000;
}
$n0 = now(); $k0 = ticks();
sub bye {
  my $n = (now() - $n0) * 10; my $k = (ticks() - $k0) * 10;
  printf "T clock %d ms, ticks %d ms: %d lost\nT end\n", $n, $k, $n - $k;
  exit 0;
}
sub done {
  my ($name, $n, $t) = @_;
  $t = now() - $t;
  printf "T %-6s %6d  %7.1f ms  %8.1f us each\n", $name, $n, $t * 10, $t * 10000 / $n;
}

sub ping {                              # two processes, two pipes, a byte each way
  my ($n) = @_;
  pipe(A, B); pipe(C, D);
  if (!($p = fork)) {
    for ($i = 0; $i < $n; $i++) { sysread(A, $b, 1); syswrite(D, $b, 1); }
    exit 0;
  }
  my $t = now();
  for ($i = 0; $i < $n; $i++) { syswrite(B, "x", 1); sysread(C, $b, 1); }
  done("ping", $n, $t);
  waitpid($p, 0);
  close A; close B; close C; close D;
}
sub semas {                             # the same with System V semaphores
  my ($n) = @_;
  $s = semget(0, 2, 0600 | 01000);
  if (!defined $s) { print "T sem none\n"; return; }
  $up0 = pack("sss", 0, 1, 0); $dn0 = pack("sss", 0, -1, 0);
  $up1 = pack("sss", 1, 1, 0); $dn1 = pack("sss", 1, -1, 0);
  if (!($p = fork)) {
    for ($i = 0; $i < $n; $i++) { semop($s, $dn0); semop($s, $up1); }
    exit 0;
  }
  my $t = now();
  for ($i = 0; $i < $n; $i++) { semop($s, $up0); semop($s, $dn1); }
  done("sem", $n, $t);
  waitpid($p, 0);
  semctl($s, 0, 0, 0);
}
sub ring {                              # a byte round 8 processes
  my ($n) = @_; my @p;
  for $k (0..8) { pipe("R$k", "W$k"); }
  for $k (0..7) {
    if (!($p = fork)) {
      $o = $k + 1;
      for ($i = 0; $i < $n; $i++) { sysread("R$k", $b, 1); syswrite("W$o", $b, 1); }
      exit 0;
    }
    push @p, $p;
  }
  my $t = now();
  for ($i = 0; $i < $n; $i++) { syswrite(W0, "x", 1); sysread(R8, $b, 1); }
  done("ring8", $n, $t);
  for (@p) { waitpid($_, 0); }
}
sub pings {                             # four pairs of ping at once
  my ($n) = @_; my @p; my $t = now();
  for $q (0..3) {
    if (!($p = fork)) {
      pipe(A, B); pipe(C, D);
      if (!($c = fork)) {
        for ($i = 0; $i < $n; $i++) { sysread(A, $b, 1); syswrite(D, $b, 1); }
        exit 0;
      }
      for ($i = 0; $i < $n; $i++) { syswrite(B, "x", 1); sysread(C, $b, 1); }
      waitpid($c, 0);
      exit 0;
    }
    push @p, $p;
  }
  for (@p) { waitpid($_, 0); }
  done("ping4", $n, $t);
}
sub farm {                              # a round of work for four processes, some 0.2 ms each, and back
  my ($n) = @_; my @p;
  $s = semget(0, 2, 0600 | 01000);
  if (!defined $s) { return; }
  for $q (0..3) {
    if (!($p = fork)) {
      for ($i = 0; $i < $n; $i++) {
        semop($s, $dn0);
        for ($j = 0; $j < 300; $j++) { $x += $j; }
        semop($s, $up1);
      }
      exit 0;
    }
    push @p, $p;
  }
  $up4 = pack("sss", 0, 4, 0); $dn4 = pack("sss", 1, -4, 0);
  my $t = now();
  for ($i = 0; $i < $n; $i++) { semop($s, $up4); semop($s, $dn4); }
  done("farm4", $n, $t);
  for (@p) { waitpid($_, 0); }
  semctl($s, 0, 0, 0);
}
sub forks {
  my ($n) = @_; my $t = now();
  for ($i = 0; $i < $n; $i++) { if (!($p = fork)) { POSIX::_exit(0); } waitpid($p, 0); }
  done("fork", $n, $t);
}
sub execs {
  my ($n) = @_; my $t = now();
  for ($i = 0; $i < $n; $i++) {
    if (!($p = fork)) { exec "/sbin/ls", "/etc/passwd" if open(STDOUT, ">/dev/null"); }
    waitpid($p, 0);
  }
  done("exec", $n, $t);
}
sub spawn4 {                            # four processes that compute, started and waited for
  my ($n) = @_; my $t = now();
  for ($i = 0; $i < $n; $i++) {
    my @p;
    for $k (0..3) {
      if (!($p = fork)) { for ($j = 0; $j < 3000; $j++) { $x += $j; } POSIX::_exit(0); }
      push @p, $p;
    }
    for (@p) { waitpid($_, 0); }
  }
  done("four", $n, $t);
}
sub together {                          # $np processes at once, all started by the end of a pipe
  my ($name, $np, $n, $f) = @_; my @p;
  pipe(G, H);
  for $q (1..$np) {
    if (!($p = fork)) { close H; pipe(A, B); sysread(G, $b, 1); &$f($n); exit 0; }
    push @p, $p;
  }
  select(undef, undef, undef, 0.3);
  my $t = now();
  close H;
  for (@p) { waitpid($_, 0); }
  done("$name$np", $n, $t);
  close G;
}
sub calls { my ($n) = @_; for ($i = 0; $i < $n; $i++) { syswrite(B, "x", 1); sysread(A, $b, 1); } }
sub stats { my ($n) = @_; for ($i = 0; $i < $n; $i++) { @s = stat("/etc/passwd"); } }
sub forkn {
  my ($n) = @_;
  for ($i = 0; $i < $n; $i++) { if (!($c = fork)) { POSIX::_exit(0); } waitpid($c, 0); }
}
sub comp { my ($n) = @_; for ($i = 0; $i < $n; $i++) { $x += $i; } }
sub raw {
  my ($n) = @_;
  open(F, "</dev/rdsk/dks0d1s0") || return;
  my $t = now();
  for ($i = 0; $i < $n; $i++) { sysseek(F, ($i * 7919 % 20000) * 512, 0); sysread(F, $b, 512); }
  done("disk", $n, $t);
  close F;
}
sub prog {
  my ($name, $n, @c) = @_; my $t = now();
  for ($i = 0; $i < $n; $i++) { system("@c > /dev/null 2>&1"); }
  done($name, $n, $t);
}
sub clients {                           # X clients, one after another
  my ($k) = @_;
  if (!$ENV{'DISPLAY'} || system("/usr/bin/X11/xprop -root > /dev/null 2>&1")) { return; }
  prog("xfonts", 6 * $k, "/usr/bin/X11/xlsfonts", "-l");
  prog("xtree", 10 * $k, "/usr/bin/X11/xwininfo", "-root", "-tree");
  prog("xprop", 15 * $k, "/usr/bin/X11/xprop", "-root");
}

alarm 100;
if ($ARGV[0] eq 'comps') {
  for $r (1..2) { for $np (1, 1, 1, 1, 6) { together("comp", $np, 2000000, \&comp); } }
  bye();
}
if ($ARGV[0] eq 'busy') {
  for $np (1, 4, 12, 22) {
    together("comp", $np, 200000, \&comp);
    together("calls", $np, 20000, \&calls);
    together("stat", $np, 10000, \&stats);
    together("forks", $np, 100, \&forkn);
  }
  bye();
}
if ($ARGV[0] eq 'load') {
  my @b;
  for $q (1..$ARGV[1]) { if (!($p = fork)) { while (1) { $x++; } } push @b, $p; }
  select(undef, undef, undef, 1.0);
  ping(1000); semas(1000); ring(200); farm(200); forks(100); execs(40); spawn4(20); raw(200); clients(1);
  kill 9, @b;
  for (@b) { waitpid($_, 0); }
  bye();
}
$k = $ARGV[0] || 1;
for $r (1..2) {
  ping(2000 * $k); semas(2000 * $k); ring(400 * $k); pings(1000 * $k); farm(500 * $k);
  forks(150 * $k); execs(60 * $k); spawn4(40 * $k); raw(300 * $k);
  prog("dd32", 4, "dd", "if=/dev/rdsk/dks0d1s0", "of=/dev/null", "bs=256k", "count=128");
  clients($k);
}
bye();
