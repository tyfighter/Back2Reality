#!/bin/bash
# all.sh PREFIX [emulator options...] - every program once with its test input on every machine, one CPU each, five runs
# at a time on cores of their own: some 60 s.  Start it through build/coord/runlock.py.  EXE as in run.sh.
#   --regions check   has the interpreter check each region of the JIT's second tier: some 3 min a machine then
#   --host-cpu v3     tests the code for a CPU without AVX-512
# For each machine: the steps' times, the programs that failed, how many ran, and the emulator's count of regions.
cd "$(dirname "$0")/../.." || exit 2
p=$1; shift; export NOLOCK=1 TIMEOUT=${TIMEOUT:-600}; core=(10000 40000 100000 400000); i=0
for m in 25 19 17 15; do AFFINITY=${core[$i]} bash tools/spec2000/run.sh ${p}_$m $m 1 1 test 1 all "$@" > build/spec2k/runs/${p}_$m.log 2>&1 & i=$((i + 1)); done; wait
for m in 25 19 17 15; do
  cat build/spec2k/runs/${p}_$m.log; grep -a -o "regions [0-9]*, too large.*" build/run/drive_log_${p}_$m.txt | tail -1; grep -a "^  wrong: " build/run/drive_log_${p}_$m.txt
done
