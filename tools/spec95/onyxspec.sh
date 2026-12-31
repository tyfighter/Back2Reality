#!/bin/bash
# onyxspec.sh TAG CPUS "BENCH..." [COPIES] -- one SPEC CPU95 run on the Onyx's SPEC disks, headless
# (docs/ip19.md "SPEC CPU95"; the disks are not in the repository).
#   COPIES: 0 or none = one copy (runspec's speed run); N = SPECrate with N copies (runspec -r -u N).
#   env: EXE (build/b2r.exe), MEM (MiB, 256), XARGS (more emulator options), SIZE (test or train
#   for every benchmark; else train, and test for the slow ones, as on the Crimson's load),
#   TIMEOUT (s, 3600), AFFINITY (below)
# Each benchmark's host time: build/run/drive_stamps_TAG.txt (beg/end NAME); the console:
# build/ip19/spec/runs/TAG.out.  Takes build/coord/runlock.py's lock where there is one.
cd "$(dirname "$0")/../.." || exit 2
tag=$1; n=$2; list=$3; copies=${4:-0}
d=build/ip19/spec/runs/$tag; rm -rf $d; mkdir -p $d
T=" go vortex applu turb3d apsi fpppp wave5 li compress "
{
  echo 'cd /spec; . ./shrc'
  echo 'hinv | head -3; hinv | grep -i "memory size"'
  for b in $list; do
    sz=${SIZE:-train}; case "$T" in *" $b "*) sz=${SIZE:-test};; esac
    if [ "$copies" -gt 0 ]; then r="-r -u $copies"; else r=""; fi
    echo "echo SPECBEG $b"
    echo "runspec -c onyx65.cfg -a validate -i $sz -n 1 -T base $r $b > /tmp/run_$b.log 2>&1"
    echo "echo SPECEND $b rc=\$?; grep -i 'error\|miscompare\|incorrect\|failed' /tmp/run_$b.log | head -5; tail -12 /tmp/run_$b.log"
  done
  echo 'echo SPECALL'
} > $d/autorun.sh
python -I -X utf8 tools/xferdisk.py $d/xfer.img --free-mb 4 autorun.sh=$d/autorun.sh > /dev/null || exit 1
{
  echo 'fail PANIC'
  # the disk's NVRAM knows one CPU board and 256 MiB: with more boards or other memory, the PROM asks
  if [ "$n" -gt 4 ] || [ "${MEM:-256}" != 256 ]; then echo 'expect Press <Enter> to continue'; echo 'sendline'; fi
  for b in $list; do echo "expect SPECBEG $b"; echo "stamp beg $b"; echo "expect SPECEND $b"; echo "stamp end $b"; done
  echo 'expect SPECALL'; echo 'stamp all'
  if [ "$n" -gt 4 ] || [ "${MEM:-256}" != 256 ]; then echo 'expect Press <Enter> to continue'; echo 'sendline'; fi
  echo 'expect Option?'; echo 'stop 120'
} > $d/drive.txt
cp build/ip19/disk/nvram_spec.bin $d/nvram.bin
rm -f build/run/drive_stamps_$tag.txt
# AFFINITY=HEX: the emulator held to those logical processors once it runs (tools/perf/affinity.ps1;
# a single CPU's thread otherwise goes to either of the host's L3s, docs/r4k.md)
[ -n "$AFFINITY" ] && powershell -NoProfile -ExecutionPolicy Bypass -File tools/perf/affinity.ps1 -Name "$(basename "${EXE:-build/b2r.exe}" .exe)_$tag" -Mask $AFFINITY > $d/affinity.txt 2>&1 &
lock=()
[ -f build/coord/runlock.py ] && lock=(python -I -X utf8 build/coord/runlock.py run "spec-$tag" "Onyx SPEC CPU95 $tag: $n CPUs, copies $copies (headless)" --)
"${lock[@]}" python -I -X utf8 tools/drive.py $d/drive.txt --exe ${EXE:-build/b2r.exe} --tag $tag --timeout ${TIMEOUT:-3600} -- --system Onyx --num-cpus $n --mem ${MEM:-256} -n $d/nvram.bin -e -r --no-display -h 199911171800 $XARGS -o -D 0,1,build/ip19/disk/onyx_spec.img -D 0,2,$d/xfer.img -D 0,3,build/ip19/spec/spec95_onyx.img > build/ip19/spec/runs/$tag.out 2>&1
echo "$tag: exit $?"
python -I -X utf8 - $tag <<'PY'
import sys
t = sys.argv[1]; beg = {}; tot = 0
for line in open("build/run/drive_stamps_%s.txt" % t):
    f = line.split()
    if len(f) == 3 and f[1] == "beg": beg[f[2]] = float(f[0])
    if len(f) == 3 and f[1] == "end": tot += float(f[0]) - beg[f[2]]; print("%-10s %7.2f s" % (f[2], float(f[0]) - beg[f[2]]))
print("%-10s %7.2f s" % ("total", tot))
PY
grep -a "SPECEND\|rror\|iscompare" build/ip19/spec/runs/$tag.out | grep -v "rc=0$" | head
