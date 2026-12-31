# krun.sh EXT SIZE WORKERS REPS BENCH... - in the guest, from run.sh's transfer disk: makes a file system on the kit
# disk (SCSI 0,5), unpacks the kit there and runs the programs, WORKERS at once.  A line each:
#   BEG name rep              it begins
#   RES name rep real user sys rc=N      guest seconds (and the first lines of its errors, if rc isn't 0)
#   SUM name crc size files   the checksum of all that it wrote (cksum, or sum -r on IRIX 5.3)
e=$1; z=$2; w=$3; r=$4; shift 4
ulimit -s unlimited; ulimit -d unlimited; ulimit -v unlimited; ulimit -m unlimited; ulimit -c 0
echo STAMP boot
mkdir /k 2>/dev/null
if [ -x /sbin/mkfs_xfs ]; then mkfs_xfs /dev/rdsk/dks0d5s7 > /dev/null 2>&1; else mkfs /dev/rdsk/dks0d5s7 > /dev/null 2>&1; fi
mount /dev/dsk/dks0d5s7 /k && cd /k && tar xf /dev/rdsk/dks0d5s6 && chmod 755 exe/*
# (IRIX 5.3 has no lazy swap for what the programs reserve: 171.swim, 173.applu)
m=$SWAP; [ `uname -r` = 5.3 ] && m=${m:-240}
[ -n "$m" ] && mkfile ${m}m /k/swapf && swap -a -v 1600000 /k/swapf
AWK=awk; [ -x /usr/bin/nawk ] && AWK=nawk
CK=cksum; [ -x /usr/bin/cksum ] || [ -x /sbin/cksum ] || CK="sum -r"
D=.; [ `uname -r` = 6.5 ] || D=ksh                # (their ksh can't time a dot script)
export AWK CK D
cat > /k/kone.sh <<'Y'
b=$1; n=$2; cd /k/$z/$b || exit 1; X=/k/exe; E=$e; export X E
ls > /tmp/in.$b; echo BEG $b $n
( time $D /k/cmds/$z/$b ) 2> /tmp/t.$b; rc=$?
t=`$AWK '/^(real|user|sys)/ {if (split($2,a,"m") < 2) {a[2]=a[1]; a[1]=0}; sub("s","",a[2]); printf "%.2f ", a[1]*60+a[2]}' /tmp/t.$b`
echo RES $b $n $t rc=$rc
[ $rc = 0 ] || head -6 /tmp/t.$b
if [ $n = 1 ]; then f=`ls | $AWK 'BEGIN { while ((getline l < "/tmp/in.'$b'") > 0) k[l]=1 } !($0 in k) {printf "%s ", $0}'`; echo "SUM $b `cat $f < /dev/null | $CK` `echo $f | wc -w`"; fi
Y
export z e
l=/tmp/kjobs; rm -f $l; i=1
while [ $i -le $r ]; do for b in "$@"; do echo "$b $i"; done >> $l; i=`expr $i + 1`; done
nl=`wc -l < $l`; q=/tmp/kq; rm -rf $q; mkdir $q
worker() { i=1; while [ $i -le $nl ]; do if mkdir $q/$i 2>/dev/null; then sh /k/kone.sh `sed -n "${i}p" $l`; fi; i=`expr $i + 1`; done; }
sync; echo STAMP go
k=0; while [ $k -lt $w ]; do worker & k=`expr $k + 1`; done; wait
echo STAMP done
cd /; umount /k
