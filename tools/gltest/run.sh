#!/bin/sh
# tools/gltest/run.sh [WHAT...]: run inside IRIX (5.3 on the 4D/480, 6.2 on the Crimson), from the
# directory the run disk was unpacked in (tools/gltest/live53.txt, live62.txt), as root on the
# serial console once the desktop is up (DISPLAY=:0).  Runs ogl, igl and GLperf's scripts
# (glperf/*.gp) one after another, each one's output (stdout and stderr) to res/NAME.txt and its
# exit status at its end.  WHAT: ogl, igl, or a script's name (prim, light, frag, tex, pix, misc);
# default all of them.  GLperf runs with -d (each test's properties that differ from GLperf's
# defaults, so its lines say what the test was).  docs/re-tests.md.
cd `dirname $0`
chmod +x GLperf ogl igl      # (tools/xferdisk.py keeps only scripts' execute bits)
mkdir -p res
DISPLAY=:0; export DISPLAY
uname -a > res/uname.txt
/usr/gfx/gfxinfo > res/gfxinfo.txt 2>&1
WHAT="$*"                    # (IRIX's /bin/sh is a Bourne shell: ${*:-...} is "Bad substitution")
[ -n "$WHAT" ] || WHAT="ogl igl prim light frag tex pix misc"
for w in $WHAT; do
  echo "== $w `date`"
  case $w in
    ogl|igl) ./$w > res/$w.txt 2>&1; echo "X $w exit $?" >> res/$w.txt ;;
    *)       ./GLperf -d glperf/$w.gp > res/gp_$w.txt 2>&1; echo "X GLperf $w exit $?" >> res/gp_$w.txt ;;
  esac
  tail -1 res/*$w.txt
done
echo "== run.sh done `date`"
