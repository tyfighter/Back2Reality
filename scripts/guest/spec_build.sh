#!/bin/sh
# spec_build.sh SUITE [BENCH...] - in IRIX: build a SPEC suite's tools (once), then build and
# validate each benchmark (all of them by default) with its vendor makefile M.mips.
#   SUITE         the suite's top directory (has shrc and benchspec/), e.g. /xfer/spec92/CINT92
#   log           benchspec/BENCH/validate.log
#   summary       SUITE/build.summary: "BENCH status=N" per benchmark (0 = built, ran and the
#                 output compared), then /bin/time's real/user/sys for the whole make
S=$1; shift
cd $S || exit 1
# What the suite's shrc sets up (sourcing it kills IRIX 5.3's sh, silently)
SPEC=$S; DISKDEVS=NONE; TESTRESULTS=$S/tests.results; SPECTMP=$S/tmp; RESULTDIR=$TESTRESULTS
PATH=.:$SPEC/bin:$PATH
export SPEC DISKDEVS TESTRESULTS SPECTMP RESULTDIR PATH
for d in bin tests.results tmp; do [ -d $d ] || mkdir $d; done
# The sources are 1989-92 K&R C, which IRIX 5.3's ANSI front end rejects: use K&R mode.  (The
# benchmark makefiles don't set CC, so the environment's wins over make's default.)
CC="cc -cckr"; export CC
# The archive had every file executable (scripts like 085.gcc's move-if-change need it); the
# trip through a Windows host lost the modes.
chmod -R a+rx,u+w benchspec binsrc
if [ ! -f bin/.built ]; then
	make bindir > bindir.log 2>&1 && touch bin/.built
fi
cd benchspec
L="$*"
[ -n "$L" ] || L=`ls`
for b in $L; do
	[ -f $b/M.mips ] || continue
	cd $b
	/bin/time sh -c 'make -f M.mips validate > validate.log 2>&1; echo $? > .status' 2> .time
	echo "$b status=`cat .status`" `tr '\n' ' ' < .time` >> $S/build.summary
	cd ..
done
echo SPECBUILD=done
