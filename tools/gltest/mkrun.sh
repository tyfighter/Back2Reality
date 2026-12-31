#!/bin/sh
# tools/gltest/mkrun.sh [BUILD] [OUT]: the run disk that takes the built tests into IRIX for a live
# run (tools/gltest/lrun.sh).  Partition 6 is a tar (tools/xferdisk.py): GLperf, ogl and igl from
# build/gltest/BUILD/out/ (tools/gltest/brun.sh BUILD: built in IRIX 6.2 as MIPS I, for both
# machines), glperf/ (this directory's GLperf scripts) and run.sh, which runs them.  Partition 7 is
# 64 MB left empty, where live53.txt and live62.txt write res/ (each program's output) as a tar for
# xferdisk.py --extract.  BUILD defaults to the newest build/gltest/b*/ with all three programs;
# OUT to build/gltest/run.img.  Run from the repository's root.  The scripts are checked first
# against GLperf 3.1.2's property tables (tools/gltest/gpcheck.py: gt4's prim stopped at a property
# its test hasn't), and a script with a problem makes no disk.
BUILD=$1; OUT=${2:-build/gltest/run.img}
python tools/gltest/gpcheck.py || { echo "mkrun: tools/gltest/gpcheck.py found problems in the GLperf scripts"; exit 8; }
if [ -z "$BUILD" ]; then
  for d in `ls -dt build/gltest/b*/ 2>/dev/null`; do
    [ -f $d/out/GLperf ] && [ -f $d/out/ogl ] && [ -f $d/out/igl ] && { BUILD=`basename $d`; break; }
  done
fi
D=build/gltest/$BUILD/out
for p in GLperf ogl igl; do
  [ -f $D/$p ] || { echo "mkrun: no $D/$p (tools/gltest/brun.sh makes them)"; exit 9; }
done
echo "mkrun: $D"
MSYS_NO_PATHCONV=1 python tools/xferdisk.py "$OUT" --free-mb 64 GLperf=$D/GLperf ogl=$D/ogl igl=$D/igl \
  glperf=tools/gltest/glperf run.sh=tools/gltest/run.sh
