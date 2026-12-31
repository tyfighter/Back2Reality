#!/bin/sh
# tools/perf/run.sh TAG ARGS...: one live run of a fixed load with the emulator arguments ARGS, then
# tools/perf/report.py's account of it.  For example
#
#     sh tools/perf/run.sh hZ1 -O -T 8 -H
#
# runs tools/perf/load3d.txt (ideas, atlantis and SolidView at once, after IRIX's own login) on the
# fast core with its page JIT and the pipe on its own host thread.
#
# This is the harness of docs/perf-ledger.md (2026-11-09), moved here from build/perf_review in
# Phase 0.  What it writes goes to build/perf.  (A build from before 2026-12-23 kept a JIT cache on
# disk, and wants -Z to run without it.)
#
# What a run does:
#   - copies the RealityEngine disks fresh into build/jitdisks/perfab, a folder only this harness
#     uses: -D images are written in place, so without the copy each run would start from the disks
#     the last one left;
#   - starts thr_sample.ps1, which reads each host thread's CPU time (its cycle count since
#     2026-11-26, and Windows' thread times) and the GPU's utilisation every 5 s until the emulator
#     exits (build/perf/thr_TAG.csv);
#   - runs the load through tools/drive.py, which starts the emulator from a copy,
#     build/run/NAME_TAG.exe (NAME the executable's; thr_sample.ps1 looks for it), and writes
#     build/run/drive_log_TAG.txt (the emulator's log), build/run/drive_console_TAG.txt and
#     build/run/drive_stamps_TAG.txt (the script's stamps); drive.py's own output, which carries the
#     guest's console lines, goes to build/perf/out_TAG.txt;
#   - writes build/perf/run_TAG.txt: when, the commit, the build id, the disks, the arguments;
#   - with the timeline on, the emulator writes build/perf/tl_TAG.bin (-L: gfx/pstat.asm), which
#     report.py hands to tools/perf/timeline.py.
#
# Always passed to the emulator: -e (end at the console's EOF, through its exit path), -q (no
# unknown-hardware log), -N (the window never takes the focus: Ty may be typing in another window),
# -P 1000 (rates every host second), the NVRAM, the two disks and the GE PROM.
#
# Environment:
#   PERF_SCRIPT   the drive.py script (default tools/perf/load3d.txt)
#   PERF_DISKS    p0 (the default): build/re/*_full_p0.img, the RealityEngine disks with SGI's files
#                 as inst left them; or a directory holding
#                 root.img and usr.img (scratch copies with a change to measure).  p1, the same
#                 disks with venice.o's DEACT race fixed, was retired on 2026-11-11: the emulator
#                 fixes IRIX's own bugs in memory instead (sys/irixfix.asm, docs/irix-fixes.md)
#   PERF_VVL=1    the Khronos validation layer with BREAK, docs/re-renderer.md's recipe: the first
#                 error ends the emulator before the call reaches the driver; the layer's log is
#                 build/perf/vvl_TAG.log, and an empty log means no errors
#   PERF_TIMEOUT  drive.py's timeout in seconds (default 1200)
#   PERF_EXE      the emulator (default build/b2r.exe); a kept copy of an older build
#                 runs the same way
#   PERF_SYSTEM   the machine's options: by default --system 4D/480 --mem 256 (8 CPUs, 256 MiB), or
#                 none for an executable named insane_ip*.exe (a build from before 2026-12-14, when
#                 each machine had its own: insane_ip15x8_256.exe was this one, and knows no
#                 --system)
#   PERF_TL=0     no timeline (-L): for builds from before it existed (Phase 0, 2026-11-09)
#   PERF_AFFINITY HEX  hold the emulator to these logical processors (tools/perf/affinity.ps1),
#                 for placement experiments without a code change; PERF_AFFINITY_AGAIN S sets it
#                 once more S seconds in (for -M, whose mt_place sets its own when its threads start)
#
# A tag is used once: drive.py appends to its stamps file, so a second run under one tag would mix
# two runs' stamps.  The run refuses to start beside another emulator (veduta, insane: builds from
# before 2026-12-28, the project's earlier names): a measured run has the machine to itself.
TAG=$1; shift
[ -n "$TAG" ] || { echo "usage: sh tools/perf/run.sh TAG ARGS..."; exit 9; }
# Always in the main checkout, wherever this copy of the script is: the disks, NVRAMs and every
# run's records are its build/ (a worktree's emulator is measured by giving its path as PERF_EXE,
# relative to here: .claude/worktrees/NAME/build/...).
MAIN=$(git -C "$(dirname "$0")" rev-parse --path-format=absolute --git-common-dir) && cd "$MAIN/.." || exit 9
if [ -e "build/run/drive_stamps_$TAG.txt" ]; then echo "$TAG: tag used before (build/run/drive_stamps_$TAG.txt); not started"; exit 8; fi
if tasklist | grep -qiE "^(b2r|veduta|insane)"; then echo "$TAG: another emulator is running; not started"; exit 8; fi
EXE=${PERF_EXE:-build/b2r.exe}
NAME=`basename $EXE .exe`
case "$NAME" in insane_ip*) DEFSYS= ;; *) DEFSYS="--system 4D/480 --mem 256" ;; esac
SYSTEM=${PERF_SYSTEM-$DEFSYS}
TL=
[ "${PERF_TL:-1}" = 1 ] && TL="-L build/perf/tl_$TAG.bin"
DISKS=${PERF_DISKS:-p0}
case $DISKS in
  p0) ROOT_IMG=build/re/irix_re_full_p0.img; USR_IMG=build/re/usr_full_p0.img ;;
  *) ROOT_IMG=$DISKS/root.img; USR_IMG=$DISKS/usr.img
     [ -f "$ROOT_IMG" ] && [ -f "$USR_IMG" ] || { echo "PERF_DISKS must be p0 or a directory with root.img and usr.img"; exit 9; } ;;
esac
mkdir -p build/perf build/jitdisks/perfab
cp $ROOT_IMG build/jitdisks/perfab/irix_re_full.img &&
cp $USR_IMG build/jitdisks/perfab/usr_full.img &&
cp build/re/nvram_td.bin build/jitdisks/perfab/nvram_td.bin || exit 9
if [ "$PERF_VVL" = 1 ]; then
  export VK_LOADER_LAYERS_ENABLE='*khronos_validation'
  export VK_KHRONOS_VALIDATION_DEBUG_ACTION=VK_DBG_LAYER_ACTION_LOG_MSG,VK_DBG_LAYER_ACTION_BREAK
  export VK_KHRONOS_VALIDATION_LOG_FILENAME="$(pwd -W)/build/perf/vvl_$TAG.log"
  export VK_KHRONOS_VALIDATION_REPORT_FLAGS=error,warn
  export VK_KHRONOS_VALIDATION_VALIDATE_SYNC=true
fi
{
  echo "tag $TAG"
  echo "started `date '+%Y-%m-%d %H:%M:%S %z'`"
  echo "commit `git rev-parse --short HEAD`, `git status --short --untracked-files=no | wc -l` tracked files changed"
  echo "build `python tools/perf/build_id.py $EXE`"
  echo "disks $DISKS, validation ${PERF_VVL:-0}, script ${PERF_SCRIPT:-tools/perf/load3d.txt}, affinity ${PERF_AFFINITY:-none}"
  echo "args $SYSTEM $* $TL"
} > build/perf/run_$TAG.txt
[ -n "$PERF_AFFINITY" ] && powershell -NoProfile -ExecutionPolicy Bypass -File "$(pwd -W)/tools/perf/affinity.ps1" -Name ${NAME}_$TAG -Mask $PERF_AFFINITY -Again ${PERF_AFFINITY_AGAIN:-0} >> build/perf/run_$TAG.txt 2>&1 &
powershell -NoProfile -ExecutionPolicy Bypass -File "$(pwd -W)/tools/perf/thr_sample.ps1" -Name ${NAME}_$TAG -Out "$(pwd -W)/build/perf/thr_$TAG.csv" &
python tools/drive.py ${PERF_SCRIPT:-tools/perf/load3d.txt} --exe $EXE --timeout ${PERF_TIMEOUT:-1200} --tag $TAG -- $SYSTEM -e -q -N -P 1000 "$@" $TL -n build/jitdisks/perfab/nvram_td.bin -D 0,1,build/jitdisks/perfab/irix_re_full.img -D 0,3,build/jitdisks/perfab/usr_full.img -G build/re918/GE8prom.u > build/perf/out_$TAG.txt 2>&1
RC=$?
echo "ended `date '+%Y-%m-%d %H:%M:%S %z'`, drive.py exit $RC" >> build/perf/run_$TAG.txt
wait
python tools/perf/report.py $TAG
