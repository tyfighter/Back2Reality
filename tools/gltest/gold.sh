#!/bin/sh
# tools/gltest/gold.sh STEP (in IRIX 6.2 as root, from /usr/tmp/gt, the run disk unpacked there by
# tools/gltest/live62g.txt): SGI's RealityEngine screen compares as the RE diagnostics run them
# (/usr/diags/RE/scripts: ccomploop, wm.sub and the *.sub scripts; docs/re-tests.md "SGI's gold
# frames"), a step at a time:
#
#   x      ccomploop's start: gfxinfo, then wm.sub's restart of the window system: stopgfx (the
#          window system off, the textport's getty on, Xsgi killed), gfxinit (the pipe set up
#          again, its microcode loaded), and a bare X server, Xsgi -bs, without a window manager
#   NAME   one test (ccomploop's order: ge ppep ras spin fly shad) under grabfb, which opens a
#          full-screen GL window of its own, runs the test over it and, when the test has exited,
#          reads its window back (what the test left on the screen) into res/fbNAME.img, in the
#          format of SGI's gold frames gold/fbNAME.ven1 (tools/re/venfb.py)
#
# As SGI's scripts but: grabfb's -a 120 (theirs 60: the seconds it lets the test run), each test's
# output in res/NAME.log (theirs to /dev/null), no alarmclock or syncpipes (one pipe), and no
# spansum (it sums the image a second time through fbtool, against gold/NAME.ven1; the images
# themselves are compared here, tools/re/goldcmp.py).  GLRES is theirs to the letter: the scripts'
# csh single quotes, env 'GLRES=*geometry: $GEOM+0-0', hand the programs "$GEOM" unexpanded, a
# geometry X can't parse, so each program's own prefposition places its window (fbspin and fly1
# open borderless full-screen windows; GUESS that IRIS GL ignores the resource and doesn't fail).
# If xdm brings its own X server back after stopgfx (not in SGI's procedure; what IRIX 6.2's xdm
# does then isn't known), xdm and that server are stopped first, and res/gold.txt says so.
# res/gold.txt: "S STEP" at each start, "X STEP rc" at each end.  The run disk's tar carries no
# execute bits from Windows, so the programs get them here.
G=/usr/tmp/gt; B=$G/bin; R=$G/res
cd $G || exit 1
mkdir -p $R
chmod 755 $B/fbspin $B/grabfb $B/shad1 $B/fly/fly1
DISPLAY=:0.0; export DISPLAY
GLRES='*geometry: $GEOM+0-0'; export GLRES
echo "S $1" >> $R/gold.txt
case "$1" in
x)
  /usr/gfx/gfxinfo > $R/gfxinfo.txt 2>&1
  /usr/gfx/stopgfx
  sleep 5
  ps -ef | egrep "[X]sgi|[x]dm|X11/[X] " > $R/ps_stopgfx.txt
  if egrep "Xsgi|X11/X " $R/ps_stopgfx.txt > /dev/null; then
    echo "x: an X server is running after stopgfx; xdm and it stopped" >> $R/gold.txt
    /etc/killall xdm; sleep 2; /etc/killall Xsgi X; sleep 5
  fi
  /usr/gfx/gfxinit > $R/gfxinit.txt 2>&1
  echo "x: gfxinit $?" >> $R/gold.txt
  sleep 5
  /usr/bin/X11/Xsgi -bs > $R/xsgi.txt 2>&1 &
  sleep 12
  n=0
  until ps -e | grep Xsgi > /dev/null || [ $n -ge 3 ]; do sleep 10; n=`expr $n + 1`; done
  ps -ef | egrep "[X]sgi|[x]dm|X11/[X] " > $R/ps_x.txt
  [ $n -lt 3 ]; rc=$?
  ;;
ge|ppep|ras|spin)
  case $1 in ge) c=CGEcmd ;; ppep) c=CPPEPcmd ;; ras) c=CRcmd ;; spin) c=CSpcmd ;; esac
  $B/grabfb -a 120 -w $R/fb$1.img -p $B/fbspin -m $G/models -I < $G/cmd/$c > $R/$1.log 2>&1
  rc=$?
  ;;
fly)
  # fly.sub: "fly is braindead about looking for config files in the current directory"
  (cd $B/fly && $B/grabfb -a 120 -w $R/fbfly.img -p $B/fly/fly1 -f) > $R/fly.log 2>&1
  rc=$?
  ;;
shad)
  # shad.sub: shad1's objects are the demos' own, /usr/demos/data/sgo (IRIX 6.2's demos)
  (cd /usr/demos/data/sgo && $B/grabfb -a 120 -w $R/fbshad.img -p $B/shad1 -c -s knot.sgo base.sgo) \
    > $R/shad.log 2>&1
  rc=$?
  ;;
*)
  echo "usage: gold.sh x|ge|ppep|ras|spin|fly|shad"; rc=9
  ;;
esac
echo "X $1 $rc" >> $R/gold.txt
exit $rc
