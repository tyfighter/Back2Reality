#!/bin/sh
# specrun.sh EXE TAG SIZE "BENCH..." [EMULATOR ARGS...] - one SPEC CPU95 measurement (docs/r4k.md):
# the SPEC system and data disks as they were after the install and build (build/ip17/spec_sys_base.img,
# spec95_base.img: tools/spec95/S99specauto in /etc/rc2.d and the PROM set to boot by itself),
# copy-on-write (below), a transfer disk at SCSI 0,2 carrying "autorun" (SIZE BENCH...), and nothing
# typed: the guest boots, runs tools/spec95/runall.sh and its markers are stamped by
# tools/specwatch.py into build/spec95/TAG.txt.  With no console input and the devices on cycle time
# (no -G), the guest's work is the same from one run and one emulator to the next: the host seconds
# between markers measure the emulator alone.  KEEP=1 runs on copies of the disks and keeps them,
# after the guest's own shutdown has written them back (spec_keep.drive), for tools/xfs.py: the
# guest's /tmp/run_BENCH.log, the benchmarks' outputs.  SPEC_AFFINITY=HEX holds the emulator to those
# logical processors (tools/perf/affinity.ps1): on Ty's Ryzen 9 9950X3D, Windows put the one busy
# thread on either CCD as it saw fit, and 099.go took 36.5 s one run and 42.5 the next on the same
# build (2026-11-15); 5555 is one thread of each core of the 96 MB CCD, 55550000 of the 32 MB one.
# SPEC_SYSTEM: the machine's options, by default --system IP17, or none for an executable named
# insane_ip17*.exe (a build from before 2026-12-14, when each machine had its own and knew no
# --system).
cd "$(dirname "$0")/../.." || exit 2
exe=$1; tag=$2; size=$3; bench=$4; shift 4
case "$(basename "$exe")" in insane_ip17*) defsys= ;; *) defsys="--system IP17" ;; esac
system=${SPEC_SYSTEM-$defsys}
d=build/ip17
# The disks: the base images themselves, copy-on-write (b2r -o, 2026-11-16: the guest's writes
# stay in the emulator's memory and are gone at its exit).  Copying them (14 GB) for every run had
# Windows Defender and the backup service read the copies while the run was being timed: the first
# half of a run went up to 2x slower.  KEEP=1 copies them, to keep what the guest wrote.
# The system disk is spec_sys_base2.img since 2026-11-16: spec_sys_base.img with xdm off (chkconfig).
# Without -G there is no screen, and xdm restarted the X server ("Couldn't find any screens to
# open", 3374 times in its log) the whole run long: a quarter of the guest's cycles during 099.go,
# and as much as the benchmarks' own in some, moving from build to build with the timeline.
sysbase=${SPEC_SYS:-$d/spec_sys_base2.img}
sys=$sysbase
data=$d/spec95_base.img
cow=-o
if [ "$KEEP" = 1 ]; then
  sys=$d/spec_sys_$tag.img
  data=$d/spec95_$tag.img
  cow=
  cp $sysbase $sys || exit 2
  cp $d/spec95_base.img $data || exit 2
fi
cp $d/nvram62_spec_base.bin $d/nvram62_spec_$tag.bin || exit 2
# The guest's clock starts at the same moment every run (b2r -h, 2026-11-16; SPEC_CLOCK=YYYYMMDDhhmm
# UTC, its year taken as 1999 as every start's is: 1999-11-17 10:00 in the disk's PST8PDT by default,
# the moment 202611171800 gave with the old -Y 27 shift, a Wednesday morning
# clear of the root crontab's nightly finds and Sunday fsr).  With the host's clock the guest's
# time-of-day work moved from run to run.
clock=${SPEC_CLOCK:-199911171800}
printf '%s %s\n' "$size" "$bench" > build/spec95/autorun_$tag
python tools/xferdisk.py $d/xfer_auto_$tag.img --free-mb 8 autorun=build/spec95/autorun_$tag > /dev/null || exit 2
con=build/run/drive_console_ip17$tag.txt
rm -f $con build/spec95/$tag.txt
script=tools/spec95/spec_auto.drive
[ "$KEEP" = 1 ] && script=tools/spec95/spec_keep.drive  # (the guest's own shutdown first)
python tools/drive.py $script --exe "$exe" --tag ip17$tag --timeout 72000 -- \
  $system -n $d/nvram62_spec_$tag.bin -h $clock $cow -D 0,1,$sys -D 0,2,$d/xfer_auto_$tag.img \
  -D 0,3,$data -e "$@" > build/spec95/$tag.drive.txt 2>&1 &
drv=$!
[ -n "$SPEC_AFFINITY" ] && powershell -NoProfile -ExecutionPolicy Bypass -File tools/perf/affinity.ps1 -Name "$(basename "$exe" .exe)_ip17$tag" -Mask $SPEC_AFFINITY > build/spec95/$tag.affinity.txt 2>&1 &
while [ ! -f $con ]; do sleep 1; done
python tools/specwatch.py $con build/spec95/$tag.txt --proc "$(basename "$exe" .exe)_ip17$tag" &
watch=$!
wait $drv
sleep 1                                           # (the last marker's stamp; a run that ended
kill $watch 2>/dev/null                           # early never prints SPECALL)
wait $watch 2>/dev/null
[ "$KEEP" = 1 ] || rm -f $d/xfer_auto_$tag.img $d/nvram62_spec_$tag.bin
rm -f build/spec95/autorun_$tag
grep "cpu0 r4k\|tlb misses" build/run/drive_log_ip17$tag.txt | tail -1
