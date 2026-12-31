#!/bin/sh
# spec_rate.sh N SUITE BENCH... - in IRIX: run N copies of each (already built) benchmark at once,
# SPECrate style, as a workload for an N-CPU machine.
#   Copy i of BENCH runs in /xfer/rate/BENCH.i (a copy of SUITE/benchspec/BENCH, made once)
#   with the suite's M.mips "run" target, then "compare" checks its output.
#   summary   /xfer/rate/summary.N: per benchmark, "BENCH copies=N real=... ok=K" (K copies whose
#             output compared), timed by /bin/time around the whole set of copies
N=$1; S=$2; shift; shift
SPEC=$S; DISKDEVS=NONE; TESTRESULTS=$S/tests.results; SPECTMP=$S/tmp; RESULTDIR=$TESTRESULTS
PATH=.:$SPEC/bin:$PATH
CC="cc -cckr"
export SPEC DISKDEVS TESTRESULTS SPECTMP RESULTDIR PATH CC
[ -d /xfer/rate ] || mkdir /xfer/rate
for b in "$@"; do
	i=1
	while [ $i -le $N ]; do
		[ -d /xfer/rate/$b.$i ] || cp -r $S/benchspec/$b /xfer/rate/$b.$i
		i=`expr $i + 1`
	done
	/bin/time sh -c "
		i=1
		while [ \$i -le $N ]; do
			(cd /xfer/rate/$b.\$i; make -f M.mips run > run.log 2>&1; make -f M.mips compare > compare.log 2>&1; echo \$? > .ok) &
			i=\`expr \$i + 1\`
		done
		wait" 2> /xfer/rate/.time
	ok=0; i=1
	while [ $i -le $N ]; do
		[ "`cat /xfer/rate/$b.$i/.ok`" = 0 ] && ok=`expr $ok + 1`
		i=`expr $i + 1`
	done
	echo "$b copies=$N ok=$ok" `tr '\n' ' ' < /xfer/rate/.time` >> /xfer/rate/summary.$N
done
echo SPECRATE=done
