#!/bin/sh
# rate_run.sh TAG EXE N [EMU-ARGS...] - boot the SPEC disks on build/EXE.exe, run the SPEC rate
# workload with N copies (scripts/guest/spec_rate.sh), shut down cleanly.  EXE is B2R, with the
# machine in EMU-ARGS (--system IP15 --num-cpus N; an older build's name, insane_ip15xN, without).
# Host timing in build/run/drive_stamps_TAG.txt, guest summaries in /xfer/rate/summary.N, -P samples in
# the log.
# RATE_IMGS=DIR boots from DIR's copies of the disks instead of imgs/ (the guest writes them in
# place: an experimental core can wreck a filesystem - a broken translator build did, 2026-11-07).
TAG=$1; EXE=$2; N=$3; shift 3
IMGS=${RATE_IMGS:-imgs}
INT="008.espresso 022.li 023.eqntott 026.compress"
FP="047.tomcatv 052.alvinn 015.doduc"
mkdir -p build/run
cat > build/run/rate_$TAG.txt <<EOS
expect login:
sleep 20
sendline root
expect TERM
sendline 
expect #
sendline sh
expect #
sendline mount /dev/dsk/dks0d2s7 /xfer; cd /xfer; rm -rf scripts rate; tar xf /dev/rdsk/dks1d1s6; cd /
expect #
stamp rate-start
sendline sh /xfer/scripts/spec_rate.sh $N /xfer/spec92/CINT92 $INT > /xfer/rate.out 2>&1; echo RI=d""one
expect RI=done
stamp int-end
sendline sh /xfer/scripts/spec_rate.sh $N /xfer/spec92/CFP92 $FP >> /xfer/rate.out 2>&1; cat /xfer/rate/summary.$N; echo RF=d""one
expect RF=done
stamp rate-end
expect #
sendline /etc/shutdown -y -g0 -i0
expect Option?
EOS
rm -f build/run/drive_stamps_$TAG.txt
python tools/drive.py build/run/rate_$TAG.txt --exe build/$EXE.exe --timeout 20000 --tag $TAG -- -q -P 20000 \
	-n build/re/nvram_x.bin -D 0,1,$IMGS/irix53_disk0.img -D 0,2,$IMGS/xfer.img -D 0,3,$IMGS/usr2.img \
	-D 1,1,imgs/scripts.img -R 0,4,imgs/812-0119-006_IRIX_5.3_Nov1994.img "$@" > build/run/$TAG.out 2>&1
cat build/run/drive_stamps_$TAG.txt
