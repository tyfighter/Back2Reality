#!/bin/sh
# onyx-mnt.sh - mounts IRIX 6.5.22's CDs read-only under the names onyx-irix6522.inst uses (/d/22o1 ...),
# whichever SCSI controllers and IDs they have, and links the unpacked patches there (/d/stage2-patches ...).
# An IRIX shell script (docs/ip19.md "IRIX 6.5.22"), with the plans in a folder `plan`:
#   in the miniroot:    sh /root/plan/onyx-mnt.sh   on the installed system (as root):  sh /plan/onyx-mnt.sh
# SGI's CDs are EFS in partition 7, the same in a CD-ROM drive and attached as a disk.  A CD made of a Windows folder (MIPSpro)
# is ISO 9660: the installed system's mediad mounts it, as /CDROM, /CDROM2 ...; the miniroot can't read it.
PATH=/sbin:/usr/sbin:/usr/bin:/etc:/usr/etc:$PATH; export PATH
idof()
{
	test -f $1/dist/eoe_6522m           && echo 22o1
	test -f $1/dist/motif_eoe_6522m     && echo 22o2
	test -f $1/dist/motif21_dev         && echo 22o3
	test -f $1/dist/java2_plugin        && echo 22apps
	test -f $1/dist/eoe                 && echo 65f1
	test -f $1/dist/isdn_eoe            && echo 65f2
	test -f $1/dist/dist6.5/nfs         && echo 65nfs
	test -f $1/dist/langtools           && test ! -f $1/dist/WorkShop && test ! -f $1/dist/c_dev_744m && echo 65df13
	test -f $1/dist/c_dev_744m          && echo cc744
	test -f $1/dist/irix_dev            && echo 65dl
	test -f $1/install/demos            && echo demos
	test -f $1/dist/WorkShop            && echo ws294
}
D=/d
test -d $D   || mkdir $D
test -d $D/t || mkdir $D/t
for p in /root/plan /plan
do
	for q in stage2-patches stage3-patches stage4-patches
	do
		test -d $p/$q && test ! -d $D/$q && ln -s $p/$q $D/$q && echo "$p/$q is $D/$q"
	done
done
for m in /CDROM /CDROM[0-9]			# what inst or mediad has mounted already
do
	test -d $m || continue
	id=`idof $m`
	test "$id" && test ! -d $D/$id && ln -s $m $D/$id && echo "$m is $D/$id"
done
for s in /dev/dsk/dks*s7
do
	test -b $s || continue
	mount -r -t efs $s $D/t >/dev/null 2>&1 || continue
	id=`idof $D/t`
	umount $D/t
	test "$id" || continue
	test -d $D/$id && continue
	mkdir $D/$id
	mount -r -t efs $s $D/$id && echo "$s is $D/$id"
done
