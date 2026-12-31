#!/bin/bash
# run.sh TAG MACHINE CPUS WORKERS SIZE REPS "BENCH..."|all [emulator options...] - one run of the SPEC CPU2000 kit
# without a window, WORKERS programs at once
#   MACHINE  25 the Onyx with R10000s, 19 the Onyx with R4400s (IRIX 6.5.22), 17 the Crimson (6.2), 15 the 4D/480 (5.3)
#   SIZE     test or train;  REPS: how often each program runs
#   env: EXE (default build/b2r.exe), EXT (the programs' build: ip25, ip19, mips1; each machine has its own),
#        MEM (MiB), AFFINITY=HEX (the host's logical processors), TIMEOUT (s a step), NOLOCK=1 (the caller has
#        build/coord/runlock.py's lock), MARKS=1 (the host's time at each program's start, for res.py),
#        SWAP (MB of swap space more on the kit's disk: with little MEM and several WORKERS the programs' pages
#        come and go, which is a test of the translated code)
# Everything is in build/spec2k: runs/TAG.out the console, runs/TAG.res its RES and SUM lines (krun.sh).  The disks are
# copy-on-write (-o).  The last lines printed: the host's seconds from step to step, and how many programs ran.
cd "$(dirname "$0")/../.." || exit 2
root=$(cygpath -m "$PWD"); P=build/spec2k; tag=$1; m=$2; n=$3; w=$4; z=$5; r=$6; list=$7; shift 7
[ "$list" = all ] && list="sixtrack perlbmk gzip mesa bzip2 vpr crafty mcf wupwise equake mgrid ammp eon applu swim facerec art lucas twolf vortex gap parser galgel apsi gcc fma3d"
mem=1024
case $m in
25) sys=IP25; disk=build/ip25/disk/onyx25_spec.img; nv=build/ip25/disk/nvram25s.bin; e=${EXT:-ip25};;
19) sys=Onyx; disk=build/ip19/disk/onyx_spec.img; nv=build/ip19/disk/nvram_spec.bin; e=${EXT:-ip19};;
17) sys=IP17; disk=build/ip17/spec_sys_base2.img; nv=build/ip17/nvram62_spec_base.bin; e=${EXT:-ip19}; mem=256;;
15) sys=IP15; disk=build/re/irix_re_full_p0.img; nv=build/re/nvram_td.bin; e=${EXT:-mips1}; mem=256;;
*) echo "machine $m?"; exit 2;;
esac
mem=${MEM:-$mem}; K=sh; [ $m -lt 19 ] && K=ksh; ncpu="--num-cpus $n"; [ $m = 17 ] && ncpu=
# (no Fortran 90 for MIPS I, and eon's C++ needs more than the o32 compiler has)
[ "$e" = mips1 ] && list=$(echo " $list " | sed 's/ eon / /; s/ galgel / /; s/ facerec / /; s/ lucas / /; s/ fma3d / /')
# (IRIX 6.2's libraries lack a symbol that these programs want when they are built on 6.5: "Making the programs")
[ $m$e = 17ip19 ] && list=$(echo " $list " | sed 's/ perlbmk / /; s/ ammp / /; s/ gap / /; s/ parser / /; s/ gcc / /')
d=$P/runs/$tag; rm -rf "${d:?}"; mkdir -p $d
{ echo "SWAP=$SWAP; export SWAP"; echo "$K /tmp/auto/krun.sh $e $z $w $r $list"; echo 'echo SPECALL'; } > $d/autorun.sh
python -I -X utf8 tools/xferdisk.py $d/xfer.img --free-mb 4 autorun.sh=$d/autorun.sh krun.sh=tools/spec2000/krun.sh > /dev/null || exit 1
{
  echo 'fail PANIC'
  # (xdm: without a display it starts X again and again, for 20 s or so, in some runs and not in others)
  if [ $m -lt 19 ]; then printf 'expect login:\nsleep 1\nsendline root\nexpect TERM\nsendline\nexpect #\nsendline killall xdm; mkdir /tmp/auto; cd /tmp/auto; tar xf /dev/rdsk/dks0d2s6; ksh autorun.sh\n'
  elif [ "$n" -gt 4 ] || [ "$mem" != 256 ]; then echo 'expect Press <Enter> to continue'; echo 'sendline'; fi
  for b in boot go; do echo "expect STAMP $b"; echo "stamp $b"; done
  if [ -n "$MARKS" ]; then for b in $list; do echo "expect BEG $b "; echo "stamp $b"; done; fi
  echo 'expect STAMP done'; echo 'stamp done'; echo 'expect SPECALL'; echo 'stop 1'
} > $d/drive.txt
cp $nv $d/nvram.bin; rm -f build/run/drive_stamps_$tag.txt
[ -n "$AFFINITY" ] && powershell -NoProfile -ExecutionPolicy Bypass -File tools/perf/affinity.ps1 -Name "$(basename "${EXE:-build/b2r.exe}" .exe)_$tag" -Mask $AFFINITY > $d/affinity.txt 2>&1 &
X=; [ $m = 15 ] && X="-D 0,3,build/re/usr_full_p0.img"
C="python -I -X utf8 tools/drive.py $d/drive.txt --exe ${EXE:-$root/build/b2r.exe} --tag $tag --timeout ${TIMEOUT:-900} -- --system $sys $ncpu --mem $mem -n $d/nvram.bin -e -r --no-display -h 199911171800"
D="-o -D 0,1,$disk -D 0,2,$d/xfer.img $X -D 0,5,$P/kit_$e.img"
if [ -z "$NOLOCK" ]; then python -I -X utf8 build/coord/runlock.py run $tag "$sys: SPEC CPU2000 $tag (headless)" -- $C "$@" $D > $P/runs/$tag.out 2>&1
else $C "$@" $D > $P/runs/$tag.out 2>&1; fi
echo "$tag: exit $?"; awk '{ if (p) printf "%s %.1f s  ", $2, $1-p; p=$1 } END {print ""}' build/run/drive_stamps_$tag.txt
tr -d '\r' < $P/runs/$tag.out | grep -a -E "^(RES|SUM) " > $P/runs/$tag.res; grep -a RES $P/runs/$tag.res | grep -v "rc=0"; grep -c RES $P/runs/$tag.res
