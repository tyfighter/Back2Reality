#!/bin/sh
# runall.sh SIZE BENCH... - each benchmark through runspec (validate: run and compare against
# SPEC's outputs), between console markers that tools/specwatch.py stamps with host time.
cd /spec
. ./shrc
size=$1
shift
for b in "$@"
do
  echo "SPECBEG $b"
  runspec -c irix62.cfg -a validate -i $size -n 1 -T base $b > /tmp/run_$b.log 2>&1
  rc=$?
  ok=`grep -c 'Success' /tmp/run_$b.log`
  bad=`egrep -c 'miscompare|Error|error' /tmp/run_$b.log`
  echo "SPECEND $b rc=$rc ok=$ok bad=$bad"
done
echo "SPECALL"
