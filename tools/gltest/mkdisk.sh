#!/bin/sh
# tools/gltest/mkdisk.sh [GLPERF] [OUT]: the transfer disk that takes the RealityEngine tests'
# sources into IRIX 6.2 to be built (tools/gltest/brun.sh).  Partition 6 is a tar
# (tools/xferdisk.py): GLperf's source under glperf/ (GLPERF, default C:/src/glperf), this
# directory's build.sh, ogl.c, igl.c and texmem.c, and IRIX 5.3's crt1.o and crtn.o under crt53/
# (build.sh links with them: IRIX 6.2's are MIPS II, which the 4D/480's R3000 can't run).  Those
# come from IRIX 5.3's Development System (dev 1021572036, dev.sw.lib) in the collection, through
# tools/irixsw (its catalogue, build/irixsw.db) and tools/re/idbx.py, into build/gltest/dev53/ once.
# Partition 7 is 64 MB left empty, where build62.txt writes build.log and out/ (the programs) as a
# tar for xferdisk.py --extract.  OUT defaults to build/gltest/xfer.img.  Run from the repository's
# root.
GLPERF=${1:-C:/src/glperf}
OUT=${2:-build/gltest/xfer.img}
CRT=build/gltest/dev53/x/usr/lib
mkdir -p "$(dirname "$OUT")"
if [ ! -f $CRT/crt1.o ] || [ ! -f $CRT/crtn.o ]; then
  python tools/irixsw/irixsw.py fetch --out build/gltest/dev53 dev@1021572036 || exit 1
  python tools/re/idbx.py build/gltest/dev53 dev build/gltest/dev53/x 'usr/lib/crt[1n]\.o ' || exit 1
fi
MSYS_NO_PATHCONV=1 python tools/xferdisk.py "$OUT" --free-mb 64 \
  glperf="$GLPERF" build.sh=tools/gltest/build.sh ogl.c=tools/gltest/ogl.c igl.c=tools/gltest/igl.c \
  texmem.c=tools/gltest/texmem.c \
  crt53/crt1.o=$CRT/crt1.o crt53/crtn.o=$CRT/crtn.o
