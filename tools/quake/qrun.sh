#!/bin/sh
# tools/quake/qrun.sh TAG SCRIPT [vvl|-] [EMULATOR ARGS...]: a drive.py run of the Crimson as Ty's
# sessions run it (the HLE, -2, the process on 0x55550000), with -N (no focus taken), IRIX 6.2's
# master disk copy-on-write (-o), the Quake transfer disk build/quake/xfer_q1.img (mkdisk.sh) as
# SCSI ID 2, and a fresh copy of the master's NVRAM.  Output in build/quake/: out_TAG.txt (the
# console), TAG.bmp and TAG_NNN.bmp (the screen, at the end and at each "shot"); drive.py keeps the
# run going after SCRIPT until "stop" (control file TAG.ctl).  vvl: the Khronos validation layer
# with BREAK and sync validation (vvl_TAG.log; empty means no errors).  QEXE: the emulator
# (default build/b2r.exe), QSYSTEM its machine (default --system Crimson, or none for an
# executable named insane_ip17*.exe: a build from before 2026-12-14, which knows no --system).  Git
# Bash, from anywhere; one emulator at a time.
TAG=$1; SCRIPT=$2; VVL=$3
shift 3 2>/dev/null || shift $#
[ -n "$TAG" ] && [ -n "$SCRIPT" ] || { echo "usage: qrun.sh TAG SCRIPT [vvl|-] [EMULATOR ARGS]"; exit 9; }
SCRIPT=$(cd "$(dirname "$SCRIPT")" && pwd -W)/$(basename "$SCRIPT")   # (as Windows' Python opens it)
cd "$(dirname "$0")/../.." || exit 9
if tasklist | grep -qiE "^(b2r|veduta|insane)"; then echo "$TAG: another emulator is running; not started"; exit 8; fi
mkdir -p build/quake
cp build/ip17/nvram62_ip17.bin build/quake/nvram_$TAG.bin || exit 9
if [ "$VVL" = vvl ]; then
  export VK_LOADER_LAYERS_ENABLE='*khronos_validation'
  export VK_KHRONOS_VALIDATION_DEBUG_ACTION=VK_DBG_LAYER_ACTION_LOG_MSG,VK_DBG_LAYER_ACTION_BREAK
  export VK_KHRONOS_VALIDATION_LOG_FILENAME="$(pwd -W)/build/quake/vvl_$TAG.log"
  export VK_KHRONOS_VALIDATION_REPORT_FLAGS=error,warn
  export VK_KHRONOS_VALIDATION_VALIDATE_SYNC=true
  rm -f build/quake/vvl_$TAG.log
fi
: > build/quake/$TAG.ctl
QEXE=${QEXE:-build/b2r.exe}
case "$(basename $QEXE)" in insane_ip17*) DEFSYS= ;; *) DEFSYS="--system Crimson" ;; esac
QSYSTEM=${QSYSTEM-$DEFSYS}
powershell -NoProfile -ExecutionPolicy Bypass -File "$(pwd -W)/tools/perf/affinity.ps1" -Name $(basename $QEXE .exe)_$TAG -Mask 55550000 > build/quake/aff_$TAG.txt 2>&1 &
MSYS_NO_PATHCONV=1 python tools/drive.py "$SCRIPT" --exe $QEXE --timeout 900 --tag $TAG --control build/quake/$TAG.ctl -- $QSYSTEM -e -q -N -n build/quake/nvram_$TAG.bin -o -D 0,1,imgs/irix62_ip17.img -D 0,2,build/quake/xfer_q1.img -G build/re/GE8prom.u -2 -W build/quake/$TAG.bmp "$@" > build/quake/out_$TAG.txt 2>&1
echo "drive.py exit $?" >> build/quake/out_$TAG.txt
