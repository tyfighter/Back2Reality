#!/bin/sh
# tools/gltest/brun.sh [TAG]: build the RealityEngine tests in IRIX 6.2 and bring them out.  The
# Crimson with no graphics (no -G: no window, no Vulkan), its master disk imgs/irix62_ip17.img
# copy-on-write (-o, so IRIX's writes, and the kernel it rebuilds for a machine without graphics,
# are dropped at the end), the transfer disk build/gltest/xfer.img (mkdisk.sh) read-write as SCSI
# ID 2 (before -o), and a copy of the master's NVRAM.  build62.txt builds them; this unpacks
# partition 7 into build/gltest/TAG/ (build.log, out/) and checks the programs against IRIX 5.3's
# libraries (libcheck.py).  The console goes to build/gltest/out_TAG.txt.  Git Bash, from anywhere;
# one emulator at a time.
TAG=${1:-b1}
cd "$(dirname "$0")/../.." || exit 9
if tasklist | grep -qiE "^(b2r|veduta|insane)"; then echo "$TAG: another emulator is running; not started"; exit 8; fi
mkdir -p build/gltest
sh tools/gltest/mkdisk.sh || exit 9
cp build/ip17/nvram62_ip17.bin build/gltest/nvram_$TAG.bin || exit 9
MSYS_NO_PATHCONV=1 python tools/drive.py tools/gltest/build62.txt --exe build/b2r.exe \
  --timeout 900 --tag gt_$TAG -- --system Crimson -e -q -n build/gltest/nvram_$TAG.bin \
  -D 0,2,build/gltest/xfer.img -o -D 0,1,imgs/irix62_ip17.img > build/gltest/out_$TAG.txt 2>&1
echo "drive.py exit $?" >> build/gltest/out_$TAG.txt
rm -rf build/gltest/$TAG
MSYS_NO_PATHCONV=1 python tools/xferdisk.py --extract build/gltest/xfer.img build/gltest/$TAG || exit 7
tail -3 build/gltest/$TAG/build.log
ls build/gltest/$TAG/out/* > /dev/null 2>&1 && python tools/gltest/libcheck.py build/gltest/$TAG/out/*
