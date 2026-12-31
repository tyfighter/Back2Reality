#!/bin/sh
# r3kcorpus.sh - the test images of the R3000's fast core (docs/fast-core.md "Testing": r3ktest -F), on
# build/r3ktest.exe and build/r3ktest_rmw.exe.  The directed tests (build/tests, which build.ps1 makes), but
# those of what the fast core leaves out, and random programs (test/gen/fuzz.py --fast): on the interpreter,
# with the page JIT (-J), with the refills that the core does itself (-R), in slices (-Q) and with RAM
# through the bus (-g).
#   s*  --profile all         js*  the same with --jit-safe: for -J, whose R3010 operations leave
#   t*  --profile tlb         jt*  FCR31.Cause as it was
#   i*  --profile tlb --irix --jit-safe: IRIX 5.3's own refill handler
# A set that isn't there is made first, in build/corpus/r3000.  Every (executable, mode, set) is a run of
# its own, a dozen at a time; then a line a mode, the totals (the exit code: 1 with a failure), and the
# failing images' lines in build/corpus/r3kcorpus_fail.txt.  (Half of the images are made for one executable's
# partial stores: the other skips them.)  (2026-12-23)
cd "$(dirname "$0")/.." || exit 2
D=build/corpus/r3000
O=$D/out
mkdir -p $O
rm -f build/corpus/r3000/out/*.log
fail=build/corpus/r3kcorpus_fail.txt
: > $fail
list=$O/list.txt
: > $list
# what the fast core fails: docs/fast-core.md "Testing" says why
known='dbe_cached|fetch_int|user_tlb|cache_miss_bit|isolate|isolate_uncached|load_delay|parity|fpu_values|t_fpu|t_random'
fuzz() {                                          # NAME ARGS: a set, unless it is there
  d=$D/$1; shift
  if [ ! -d "$d" ]; then
    mkdir -p "$d"
    python -X utf8 test/gen/fuzz.py "$d" --fast "$@" > "$d.log" 2>&1 || echo "$d: $(tail -1 "$d.log")" &
  fi
}
run() {                                           # MODE SET...: to the list, for both executables
  mode=$1; shift
  for x in r3ktest r3ktest_rmw; do
    for d in "$@"; do echo "$x|$mode|$d" >> $list; done
  done
}
S= T= JS= JT= I=
for s in 1 2 3 4 5 6; do
  fuzz s$s --count 280 --len 400 --seed 10$s --profile all
  fuzz js$s --count 280 --len 400 --seed 20$s --profile all --jit-safe
  S="$S $D/s$s" JS="$JS $D/js$s"
done
for s in 1 2 3; do
  fuzz t$s --count 160 --seed 30$s --profile tlb
  fuzz jt$s --count 160 --seed 40$s --profile tlb --jit-safe
  fuzz i$s --count 160 --seed 50$s --profile tlb --jit-safe --irix
  T="$T $D/t$s" JT="$JT $D/jt$s" I="$I $D/i$s"
done
wait
B=build/tests
run "-F" $B $S $T $JS $JT $I
run "-F -Q 13" $B $S $T
run "-F -g 2" $S $T
run "-F -J" $B $JS $JT $I
run "-F -J -Q 7" $JS $JT $I
run "-F -R" $B $I
run "-F -J -R" $B $I
run "-F -J -R -Q 9" $I
export O known
tr '\n' '\0' < $list | xargs -0 -n 1 -P 12 sh -c '
  x=${1%%|*}; r=${1#*|}; mode=${r%%|*}; d=${r#*|}
  f=$O/$(echo "$x $mode $d" | tr " /" "__").log
  case $d in build/tests) set -- $(ls "$d"/*.r3kt | grep -v -E "/($known)[.]r3kt");; *) set -- "$d";; esac
  "build/$x.exe" -q $mode "$@" > "$f" 2>&1
  p=$(grep -a "^passed" "$f" | sed "s/passed \([0-9]*\), failed \([0-9]*\).*/\1 \2/")
  echo "$mode|${p:-0 1}"
' sh > $O/runs.txt
for f in build/corpus/r3000/out/*.log; do
  grep -a "^FAIL" "$f" | sed "s|^|$(basename "$f" .log): |" >> $fail
done
awk -F'[| ]*[|]' '{ split($2, n, " "); p[$1] += n[1]; f[$1] += n[2] }
  END { for (m in p) printf "%-18s pass %5d fail %4d\n", m, p[m], f[m] }' $O/runs.txt | sort
awk -F'|' '{ split($2, n, " "); p += n[1]; f += n[2]; k++ }
  END { print "total pass " p " fail " f " in " k " runs"; exit f > 0 }' $O/runs.txt
