#!/bin/sh
# tools/perf/run62.sh TAG EXE [ARGS...]: one live run of a fixed load on the IRIS Crimson (IP17,
# IRIX 6.2) with the emulator EXE and the extra arguments ARGS, then tools/perf/report62.py's
# account of it.  For example
#
#     sh tools/perf/run62.sh c1 build/b2r.exe
#
# The Crimson's counterpart of tools/perf/run.sh (2026-11-25).  What a run does:
#   - the master disk, imgs/irix62_ip17.img, copy-on-write (-o): the guest's writes stay in the
#     process, so every run starts from the same disk and nothing is copied (a fresh 10 GB copy per
#     run has the backup service and Defender reading it while the run is timed); its NVRAM is a
#     fresh copy of build/ip17/nvram62_ip17.bin (build/perf/nvram62_TAG.bin);
#   - the configuration of Ty's Crimson sessions: -G build/re/GE8prom.u, -2 (Vulkan on its own
#     thread: the default since 2026-11-29, passed anyway), the defaults (the pipe and each GE on threads of their own), the process held to
#     the logical processors 0x55550000 (tools/perf/affinity.ps1: an IP17 run places nothing);
#   - -N (the window never takes the focus: Ty may be typing elsewhere), -P 150 (a report every
#     150 M cycles, about 2 s: the core counts 75 MHz), -W build/perf/TAG.bmp (the script's shots);
#   - thr_sample.ps1 reads each host thread's CPU time (its cycle count, and Windows' thread times)
#     and the GPU's use every 5 s (build/perf/thr_TAG.csv); drive.py runs the emulator from build/run/NAME_TAG.exe and writes
#     build/run/drive_log_TAG.txt, build/run/drive_console_TAG.txt and build/run/drive_stamps_TAG.txt; its own
#     output goes to build/perf/out_TAG.txt; build/perf/run_TAG.txt records the run.
#
# Environment:
#   PERF_SCRIPT   the drive.py script (default tools/perf/load62.txt)
#   PERF_VVL=1    the Khronos validation layer with BREAK and sync validation (build/perf/vvl_TAG.log:
#                 empty means no errors), as run.sh
#   PERF_TIMEOUT  drive.py's timeout in seconds (default 1500)
#   PERF_AFFINITY the mask (default 55550000; "none" leaves the process unplaced)
#   PERF_SYSTEM   the machine's options: by default --system IP17, or none for an executable named
#                 insane_ip17*.exe (a build from before 2026-12-14, which knows no --system)
#
# A tag is used once, and a run refuses to start beside another emulator.
TAG=$1; EXE=$2
[ -n "$TAG" ] && [ -n "$EXE" ] || { echo "usage: sh tools/perf/run62.sh TAG EXE [ARGS...]"; exit 9; }
shift 2
# Always in the main checkout, wherever this copy of the script is: the master disk, its NVRAM and
# every run's records are there (a worktree's emulator is measured by giving its path as EXE,
# relative to here: .claude/worktrees/NAME/build/b2r.exe).
MAIN=$(git -C "$(dirname "$0")" rev-parse --path-format=absolute --git-common-dir) && cd "$MAIN/.." || exit 9
if [ -e "build/run/drive_stamps_$TAG.txt" ]; then echo "$TAG: tag used before (build/run/drive_stamps_$TAG.txt); not started"; exit 8; fi
if tasklist | grep -qiE "^(b2r|veduta|insane)"; then echo "$TAG: another emulator is running; not started"; exit 8; fi
[ -f "$EXE" ] || { echo "$TAG: no $EXE"; exit 9; }
NAME=`basename $EXE .exe`
AFF=${PERF_AFFINITY:-55550000}
case "$NAME" in insane_ip17*) DEFSYS= ;; *) DEFSYS="--system IP17" ;; esac
SYSTEM=${PERF_SYSTEM-$DEFSYS}
mkdir -p build/perf
cp build/ip17/nvram62_ip17.bin build/perf/nvram62_$TAG.bin || exit 9
if [ "$PERF_VVL" = 1 ]; then
  export VK_LOADER_LAYERS_ENABLE='*khronos_validation'
  export VK_KHRONOS_VALIDATION_DEBUG_ACTION=VK_DBG_LAYER_ACTION_LOG_MSG,VK_DBG_LAYER_ACTION_BREAK
  export VK_KHRONOS_VALIDATION_LOG_FILENAME="$(pwd -W)/build/perf/vvl_$TAG.log"
  export VK_KHRONOS_VALIDATION_REPORT_FLAGS=error,warn
  export VK_KHRONOS_VALIDATION_VALIDATE_SYNC=true
  rm -f build/perf/vvl_$TAG.log
fi
{
  echo "tag $TAG"
  echo "started `date '+%Y-%m-%d %H:%M:%S %z'`"
  echo "commit `git rev-parse --short HEAD`, `git status --short --untracked-files=no | wc -l` tracked files changed"
  echo "exe $EXE, build `python tools/perf/build_id.py $EXE`"
  echo "disk imgs/irix62_ip17.img copy-on-write, validation ${PERF_VVL:-0}, script ${PERF_SCRIPT:-tools/perf/load62.txt}, affinity $AFF"
  echo "args $SYSTEM $*"
} > build/perf/run_$TAG.txt
[ "$AFF" != none ] && powershell -NoProfile -ExecutionPolicy Bypass -File "$(pwd -W)/tools/perf/affinity.ps1" -Name ${NAME}_$TAG -Mask $AFF >> build/perf/run_$TAG.txt 2>&1 &
powershell -NoProfile -ExecutionPolicy Bypass -File "$(pwd -W)/tools/perf/thr_sample.ps1" -Name ${NAME}_$TAG -Out "$(pwd -W)/build/perf/thr_$TAG.csv" &
python tools/drive.py ${PERF_SCRIPT:-tools/perf/load62.txt} --exe $EXE --timeout ${PERF_TIMEOUT:-1500} --tag $TAG -- $SYSTEM -e -q -N -P 150 -n build/perf/nvram62_$TAG.bin -o -D 0,1,imgs/irix62_ip17.img -G build/re/GE8prom.u -2 -W build/perf/$TAG.bmp "$@" > build/perf/out_$TAG.txt 2>&1
RC=$?
echo "ended `date '+%Y-%m-%d %H:%M:%S %z'`, drive.py exit $RC" >> build/perf/run_$TAG.txt
wait
python tools/perf/report62.py $TAG
