#!/bin/sh
# abrun.sh ROUNDS TAG=EXE [TAG=EXE ...] - an interleaved A/B of emulator builds on the SPEC CPU95
# load (docs/r4k.md "SPEC CPU95 as the load").  Each round boots each build twice through
# tools/spec95/specrun.sh: the T list at test size, then the R list at train size (the short integer
# benchmarks' test runs are mostly runspec and the guest's state), into build/spec95/TAG_<round>t.txt
# and TAG_<round>r.txt; the builds take turns, so the host's other work falls on all of them alike.
# Then each build's runs are joined into build/spec95/TAG_.all.txt and compared by specab.py --min:
# each benchmark's fastest run (the host's other work, on a machine in use, only ever
# slows a run).  The guest's work per run (the emulator's "now" and "instret" at its end) is listed
# first: with -o and -h it should agree to about 0.1% from run to run and build to build.
# SPEC_AFFINITY (default 55550000, one thread of each core of the 32 MB CCD) pins every run.  Use
# fresh TAGs: older files with the same TAG would be joined in.
cd "$(dirname "$0")/../.." || exit 2
rounds=$1; shift
T="go vortex applu turb3d apsi fpppp wave5 li compress"
R="m88ksim gcc ijpeg perl tomcatv swim su2cor hydro2d mgrid"
export SPEC_AFFINITY=${SPEC_AFFINITY:-55550000}
r=1
while [ $r -le $rounds ]; do
  for te in "$@"; do
    tag=${te%%=*}; exe=${te#*=}
    sh tools/spec95/specrun.sh "$exe" ${tag}_${r}t test "$T" > build/spec95/${tag}_${r}t.run.txt 2>&1
    sh tools/spec95/specrun.sh "$exe" ${tag}_${r}r train "$R" > build/spec95/${tag}_${r}r.run.txt 2>&1
  done
  r=$((r + 1))
done
files=
for te in "$@"; do
  tag=${te%%=*}
  cat build/spec95/${tag}_*t.txt build/spec95/${tag}_*r.txt > build/spec95/${tag}_.all.txt
  files="$files build/spec95/${tag}_.all.txt"
  for f in build/spec95/${tag}_*t.run.txt build/spec95/${tag}_*r.run.txt; do
    printf '%s: %s\n' "$(basename $f .run.txt)" "$(grep -o 'now [0-9]*  instret [0-9]*' $f)"
  done
done
grep -h -v 'ok=1 bad=0' $files | grep ' END ' | sed 's/^/NOT VALIDATED: /'
python tools/spec95/specab.py --min $files
