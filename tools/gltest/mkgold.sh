#!/bin/sh
# tools/gltest/mkgold.sh [OUT]: the run disk for SGI's RealityEngine screen compares
# (tools/gltest/live62g.txt, gold.sh; docs/re-tests.md "SGI's gold frames").  Partition 6 is a tar
# (tools/xferdisk.py) of what the compares run, unpacked in IRIX into /usr/tmp/gt: bin/ (fbspin,
# grabfb, shad1 and fly/ with fly1's terrain, texture and flight path), models/ (fbspin's
# martini, sgilogo and x29), cmd/ (the RE scripts' fbspin command files CGEcmd, CPPEPcmd, CRcmd
# and CSpcmd) and gold.sh.  They are SGI's own files, unmodified, taken from the IRIX 6.2
# Diagnostics CD's inst image (812-0303-004: its dist/diag.idb and diag.sw, in build/diag62/dist)
# into build/gltest/gold/x by tools/re/idbx.py.  shad1's objects aren't on the CD: gold.sh uses
# IRIX 6.2's own /usr/demos/data/sgo.  Partition 7 is 64 MB left empty, where live62g.txt writes
# res/ as a tar for xferdisk.py --extract.  OUT defaults to build/gltest/gold.img.  Run from the
# repository's root.
OUT=${1:-build/gltest/gold.img}
DIST=build/diag62/dist
X=build/gltest/gold/x
D=$X/usr/diags
[ -f $DIST/diag.idb ] && [ -f $DIST/diag.sw ] || {
  echo "mkgold: no $DIST/diag.idb and diag.sw (the IRIX 6.2 Diagnostics CD's /dist)"; exit 9; }
if [ ! -f $D/bin/fbspin ] || [ ! -f $D/RE/scripts/CRcmd ]; then
  python tools/re/idbx.py $DIST diag $X \
    'usr/diags/bin/(fbspin|grabfb|shad1|fly/[a-z_.0-9]+) |usr/diags/models/(martini|sgilogo|x29)\.bin |usr/diags/RE/scripts/C(GE|PPEP|R|Sp)cmd ' \
    || exit 1
fi
for f in bin/fbspin bin/grabfb bin/shad1 bin/fly/fly1 bin/fly/fly.db bin/fly/fly.rgb bin/fly/flight_path \
         models/martini.bin models/sgilogo.bin models/x29.bin \
         RE/scripts/CGEcmd RE/scripts/CPPEPcmd RE/scripts/CRcmd RE/scripts/CSpcmd; do
  [ -f $D/$f ] || { echo "mkgold: $D/$f wasn't extracted"; exit 9; }
done
mkdir -p "$(dirname "$OUT")"
MSYS_NO_PATHCONV=1 python tools/xferdisk.py "$OUT" --free-mb 64 \
  bin=$D/bin models=$D/models cmd=$D/RE/scripts gold.sh=tools/gltest/gold.sh
