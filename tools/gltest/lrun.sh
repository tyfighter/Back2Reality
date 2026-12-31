#!/bin/sh
# tools/gltest/lrun.sh 480|crimson TAG jit|hle: a live run of the RealityEngine tests
# (docs/re-tests.md), under the Khronos validation layer with BREAK and sync validation
# (build/gltest/live/TAG/vvl.log: empty means no errors), with -N (no focus taken).
#
#   480      the 4D/480 (build/b2r.exe --system 4D/480 --mem 256: 8 CPUs, one RM4), IRIX 5.3:
#            build/re/irix_re_full_p0.img and usr_full_p0.img copy-on-write (-o), 0918's GE
#            microcode (build/re918/GE8prom.u), build/re/nvram_re.bin copied; live53.txt
#   crimson  the Crimson (--system Crimson), IRIX 6.2: imgs/irix62_ip17.img copy-on-write,
#            build/re/GE8prom.u, build/ip17/nvram62_ip17.bin copied, the process on 0x55550000
#            (tools/perf/affinity.ps1); live62.txt
#   gold     the Crimson as above, but SGI's screen compares (live62g.txt) from the run disk
#            build/gltest/gold.img (mkgold.sh, made if missing) instead of the tests
#   jit|hle  venice JIT (--jit: SGI's microcode, the reference to record) or venice HLE (--hle)
#
# Both with -2 (the Vulkan thread), -W (the screen at the end and at each "shot") and -g (the trace,
# TAG.mpgtrace, for tools/gltest/check.py).  The run disk is a copy of build/gltest/run.img
# (mkrun.sh, made if missing) as SCSI ID 2, read-write (before -o): the script writes res/ onto
# its partition 7, unpacked here into build/gltest/live/TAG/res/.  The console goes to
# build/gltest/live/TAG/out.txt.  Git Bash, from anywhere; one emulator at a time; a TAG once.
M=$1; TAG=$2; MODE=$3
case "$M:$MODE" in 480:jit|480:hle|crimson:jit|crimson:hle|gold:jit|gold:hle) ;;
  *) echo "usage: lrun.sh 480|crimson|gold TAG jit|hle"; exit 9 ;; esac
cd "$(dirname "$0")/../.." || exit 9
if tasklist | grep -qiE "^(b2r|veduta|insane)"; then echo "$TAG: another emulator is running; not started"; exit 8; fi
L=build/gltest/live/$TAG
[ -e $L ] && { echo "$TAG: $L exists; not started"; exit 8; }
mkdir -p $L
RUN=build/gltest/run.img; MKRUN=tools/gltest/mkrun.sh
[ $M = gold ] && { RUN=build/gltest/gold.img; MKRUN=tools/gltest/mkgold.sh; }
[ -f $RUN ] || sh $MKRUN || exit 9
cp $RUN $L/run.img || exit 9
export VK_LOADER_LAYERS_ENABLE='*khronos_validation'
export VK_KHRONOS_VALIDATION_DEBUG_ACTION=VK_DBG_LAYER_ACTION_LOG_MSG,VK_DBG_LAYER_ACTION_BREAK
export VK_KHRONOS_VALIDATION_LOG_FILENAME="$(pwd -W)/$L/vvl.log"
export VK_KHRONOS_VALIDATION_REPORT_FLAGS=error,warn
export VK_KHRONOS_VALIDATION_VALIDATE_SYNC=true
if [ $M = crimson ] || [ $M = gold ]; then
  cp build/ip17/nvram62_ip17.bin $L/nvram.bin || exit 9
  SCRIPT=tools/gltest/live62.txt
  [ $M = gold ] && SCRIPT=tools/gltest/live62g.txt
  set -- --system Crimson -e -q -N -n $L/nvram.bin -D 0,2,$L/run.img -o -D 0,1,imgs/irix62_ip17.img -G build/re/GE8prom.u -2
  WHAT="the Crimson (IP17), IRIX 6.2 master copy-on-write"
  powershell -NoProfile -ExecutionPolicy Bypass -File "$(pwd -W)/tools/perf/affinity.ps1" \
    -Name b2r_gl_$TAG -Mask 55550000 > $L/affinity.txt 2>&1 &
else
  cp build/re/nvram_re.bin $L/nvram.bin || exit 9
  SCRIPT=tools/gltest/live53.txt
  set -- --system 4D/480 --mem 256 -e -q -N -p roms/ip15prom.070-040x-008.bin -i roms/io3bprom.070-035x-010.bin \
    -n $L/nvram.bin -D 0,2,$L/run.img -o -D 0,1,build/re/irix_re_full_p0.img -D 0,3,build/re/usr_full_p0.img \
    -G build/re918/GE8prom.u -2
  WHAT="the 4D/480 (8 CPUs, 256 MiB, one RM4), IRIX 5.3 disks copy-on-write"
fi
echo "$TAG: $WHAT; venice $MODE (--$MODE), -2, -N, the validation layer (BREAK, sync); trace $L/$TAG.mpgtrace"
MSYS_NO_PATHCONV=1 python tools/drive.py $SCRIPT --exe build/b2r.exe --timeout 600 --tag gl_$TAG -- "$@" --$MODE \
  -W $L/$TAG.bmp -g $L/$TAG.mpgtrace > $L/out.txt 2>&1
echo "drive.py exit $?" | tee -a $L/out.txt
MSYS_NO_PATHCONV=1 python tools/xferdisk.py --extract $L/run.img $L || exit 7
ls -l $L/res
[ -s $L/vvl.log ] && echo "$TAG: VALIDATION LOG `wc -c < $L/vvl.log` BYTES: $L/vvl.log"
grep -h "^X \|^S \|^E " $L/res/*.txt 2>/dev/null
