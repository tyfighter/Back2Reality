#!/bin/sh
# r4kcorpus.sh [EXE] - the test images of the R4000 (build/r4ktest.exe, the default) or of the R10000
# (build/r10ktest.exe), docs/r4k.md "Tests": the directed tests, assembled anew, and random programs
# (test/r4k/fuzz4.py), on the interpreter and with the page JIT, whose blocks are made at a pc's first
# fetch (-J) or at its third (-J3: after the interpreter has noted what the blocks' forms go by).
#   j_*      --jit-safe: no FCR31 read by CFC1, which the JIT's lazy FP flags would change
#   chain_*  --chain: FPU operations on the last result
#   ieee_*   --ieee-safe, with -F: the FPU as under IRIX (r4k_t.fp_ieee)
#   mt_*     --pairs, with -M: the context as under threads, with one CPU
#   noarr_*  --no-arrays: the R10000 without its caches' arrays
# A set that isn't there is made first.  Every (mode, set) is a run of its own, a dozen at a time; a line
# each, the totals (the exit code: 1 with a failure), and the failing images' lines go to
# build/corpus/r4kcorpus_fail.txt.  (2026-12-22: both CPUs, in parallel; until then the R4000's first two kinds.)
cd "$(dirname "$0")/.." || exit 2
exe=${1:-build/r4ktest.exe}
C=build/corpus
O=$C/out
mkdir -p $O
rm -f build/corpus/out/*.log
fail=$C/r4kcorpus_fail.txt
: > $fail
list=$O/list.txt
: > $list
fuzz() {                                          # DIR ARGS: a set, unless it is there
  d=$1; shift
  if [ ! -d "$d" ]; then
    mkdir -p "$d"
    python -X utf8 test/r4k/fuzz4.py "$d" "$@" > "$d.log" 2>&1 || echo "$d: $(tail -1 "$d.log")" &
  fi
}
run() {                                           # MODE SET...: to the list
  mode=$1; shift
  for d in "$@"; do echo "$mode|$d" >> $list; done
}
case $exe in
*r10k*)
  D=$C/r10000
  mkdir -p $D
  for s in 1 2 3 4 5 6; do
    fuzz $D/s$s --count 300 --seed $s --cpu r10000
    fuzz $D/j_s$s --count 300 --seed $s --cpu r10000 --jit-safe
  done
  fuzz $D/noarr_cp0 --count 200 --seed 1 --cpu r10000 --jit-safe --no-arrays --profile cp0
  python -X utf8 test/r4k/asm4.py --all test/r10k/cases build/corpus/tests10 | grep -v "^assembled"
  # the R4000's tests, but those of what the R10000 has otherwise (the kernel's addresses, BC0, LLAddr,
  # the caches, FCR31, single registers, 64 TLB entries, IP19's refills)
  python -X utf8 test/r4k/asm4.py --all test/r4k/cases build/corpus/tests10r4 r10000 | grep -v "^assembled"
  for n in addr64 badva32 bev branch_likely cache_nosc cache_tags fpu_ctc1 fpu_e fpu_fr irix65_250mhz \
    irix65_patched irix65_refill llsc unmapped width_switch wired_random xtlb; do
    rm -f "build/corpus/tests10r4/$n.r4kt"
  done
  T="build/corpus/tests10 build/corpus/tests10r4"
  I="$D/s1 $D/s2 $D/s3 $D/s4 $D/s5 $D/s6"
  J="$D/j_s1 $D/j_s2 $D/j_s3 $D/j_s4 $D/j_s5 $D/j_s6 $D/noarr_cp0"
  J3="$D/j_s1 $D/j_s2 $D/noarr_cp0"
  cpu=r10000
  ;;
*)
  D=$C/r4000
  mkdir -p $D
  fuzz $D/s1 --count 300 --seed 1
  fuzz $D/s2 --count 300 --seed 2 --len 400
  for s in 3 4 5 6; do fuzz $D/s$s --count 300 --seed $s --len 400; done
  fuzz $D/j_s1 --count 300 --seed 1 --jit-safe
  for s in 2 3 4 5 6; do fuzz $D/j_s$s --count 300 --seed $s --len 400 --jit-safe; done
  python -X utf8 test/r4k/asm4.py --all test/r4k/cases build/corpus/tests4 | grep -v "^assembled"
  T=build/corpus/tests4
  I="$D/s1 $D/s2 $D/s3 $D/s4 $D/s5 $D/s6"
  J="$D/j_s1 $D/j_s2 $D/j_s3 $D/j_s4 $D/j_s5 $D/j_s6"
  J3=$D/j_s1
  cpu=r4000
  ;;
esac
for p in fpu mix; do
  fuzz $D/chain_$p --count 200 --seed 1 --cpu $cpu --jit-safe --chain --profile $p
  fuzz $D/ieee_$p --count 300 --seed 1 --cpu $cpu --ieee-safe --profile $p
done
for p in mem mix tlb; do fuzz $D/mt_$p --count 120 --seed 1 --cpu $cpu --jit-safe --pairs --profile $p; done
wait
chain="$D/chain_fpu $D/chain_mix"
ieee="$D/ieee_fpu $D/ieee_mix"
mt="$D/mt_mem $D/mt_mix $D/mt_tlb"
run "" $T $I
run "-J" $T $J $chain
run "-J3" $T $J3 $chain
run "-I -J" $T
run "-I -J3" $T
for m in "-F" "-F -J" "-F -J3"; do run "$m" $ieee; done
for m in "-M" "-M -J" "-M -J3"; do run "$m" $T $mt; done
export exe O
# (llsc.s4 has an SC without its LL: what threads do otherwise, r4k.inc 15)
tr '\n' '\0' < $list | xargs -0 -n 1 -P 12 sh -c '
  mode=${1%%|*}; d=${1#*|}
  f=$O/$(echo "$mode $d" | tr " /" "__").log
  case $mode$d in -M*tests4) set -- $(ls "$d"/*.r4kt | grep -v "/llsc.r4kt");; *) set -- "$d";; esac
  "$exe" -q $mode "$@" > "$f" 2>&1
  p=$(grep -a "passed" "$f" | sed "s/.*: \([0-9]*\) passed, \([0-9]*\) failed.*/\1 \2/")
  printf "%-7s %-28s pass %4d fail %4d\n" "$mode" "$d" ${p:-0 1}
' sh | sort > $O/table.txt
cat $O/table.txt
for f in build/corpus/out/*.log; do
  grep -a "^FAIL" "$f" | sed "s|^|$(basename "$f" .log): |" >> $fail
done
awk '{ p += $(NF - 2); f += $NF } END { print "total pass " p " fail " f; exit f > 0 }' $O/table.txt
