#!/bin/sh
# spec_all.sh TAG EXE [EMU-ARGS...] - boot the SPEC disks on build/EXE.exe (B2R, with the
# machine in EMU-ARGS: --system IP15 --num-cpus 1, say) and run every SPEC benchmark once, one
# copy each: CINT92 (6), CFP92 (14), CPU89 (10).  scripts/rate_run.sh runs the 7-benchmark rate
# set; this runs the whole of all three suites, single copies, and times each benchmark on the
# host.
#
#   Boots from fresh copies of imgs/'s SPEC disks in build/jitdisks/specall (the guest writes
#   -D images in place).  Each benchmark is its own scripts/guest/spec_rate.sh call, followed by
#   a drive.py stamp (build/run/drive_stamps_TAG.txt: "SUITE_BENCH", after "spec-start"): the host
#   seconds between stamps are the benchmark's, including its copy into /xfer/rate and its
#   compare.  The guest's /bin/time numbers (the summaries at the end of the console log) are
#   guest seconds: this machine has no window, so its devices run on cycle time.  They say how
#   much work ran, which is the same on every build.
#   CPU89 shares 6 benchmark names with SPEC92 and spec_rate.sh keeps its copies in /xfer/rate,
#   so SPEC92's copies move to /xfer/rate92 before CPU89 runs.
#   Always passed: -q -N (the window never takes the focus) -P 20000.
#   Report: python scripts/spec_all_report.py TAG [BASE_TAG].
TAG=$1; EXE=$2; shift 2
[ -n "$EXE" ] || { echo "usage: sh scripts/spec_all.sh TAG EXE [EMU-ARGS...]"; exit 9; }
# In the main checkout, wherever this copy of the script is: the disks and the runs' records are there
MAIN=$(git -C "$(dirname "$0")" rev-parse --path-format=absolute --git-common-dir) && cd "$MAIN/.." || exit 9
if tasklist | grep -qiE "^(b2r|veduta|insane)"; then echo "$TAG: another emulator is running; not started"; exit 8; fi
D=build/jitdisks/specall
mkdir -p $D
cp imgs/irix53_disk0.img $D/irix53_disk0.img && cp imgs/xfer.img $D/xfer.img && cp imgs/usr2.img $D/usr2.img || exit 9
INT="008.espresso 022.li 023.eqntott 026.compress 072.sc 085.gcc"
FP="013.spice2g6 015.doduc 034.mdljdp2 039.wave5 047.tomcatv 048.ora 052.alvinn 056.ear 077.mdljsp2 078.swm256 089.su2cor 090.hydro2d 093.nasa7 094.fpppp"
C89="001.gcc1.35 008.espresso 013.spice2g6 015.doduc 020.nasa7 022.li 023.eqntott 030.matrix300 042.fpppp 047.tomcatv"
mkdir -p build/run
S=build/run/specall_$TAG.txt
cat > $S <<EOS
expect login:
sleep 20
sendline root
expect TERM
sendline
expect #
sendline sh
expect #
sendline mount /dev/dsk/dks0d2s7 /xfer; cd /xfer; rm -rf scripts rate rate92; tar xf /dev/rdsk/dks1d1s6; cd /
expect #
stamp spec-start
EOS
n=0
bench() {                                          # bench SUITE_NAME SUITE_DIR BENCH
	n=$((n + 1))
	cat >> $S <<EOS
sendline sh /xfer/scripts/spec_rate.sh 1 $2 $3 >> /xfer/specall.out 2>&1; echo B$n=d""one
expect B$n=done
stamp $1_$3
EOS
}
for b in $INT; do bench CINT92 /xfer/spec92/CINT92 $b; done
for b in $FP; do bench CFP92 /xfer/spec92/CFP92 $b; done
cat >> $S <<EOS
sendline mv /xfer/rate /xfer/rate92; echo MV=d""one
expect MV=done
EOS
for b in $C89; do bench CPU89 /xfer/spec89 $b; done
cat >> $S <<EOS
sendline echo ==SPEC92; cat /xfer/rate92/summary.1; echo ==CPU89; cat /xfer/rate/summary.1; echo SS=d""one
expect SS=done
stamp spec-end
expect #
sendline /etc/shutdown -y -g0 -i0
expect Option?
EOS
rm -f build/run/drive_stamps_$TAG.txt
python tools/drive.py $S --exe build/$EXE.exe --timeout 20000 --tag $TAG -- -q -N -P 20000 \
	-n build/re/nvram_x.bin -D 0,1,$D/irix53_disk0.img -D 0,2,$D/xfer.img -D 0,3,$D/usr2.img \
	-D 1,1,imgs/scripts.img -R 0,4,imgs/812-0119-006_IRIX_5.3_Nov1994.img "$@" > build/run/specall_$TAG.out 2>&1
cat build/run/drive_stamps_$TAG.txt
