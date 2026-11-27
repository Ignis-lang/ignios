#!/bin/sh
# The data disk gate (storage S4 decision D3, S5 decision D9).
#
# Usage: diskgate.sh check IMAGE
#        diskgate.sh record IMAGE SUMFILE
#        diskgate.sh check IMAGE SUMFILE
#
# `check IMAGE` runs after a boot with a read-write data disk: `e2fsck -fn
# IMAGE` must return 0. The kernel writes that disk (its self-tests, and
# from S5 the VFS), so its bytes change and only the file system's
# consistency is checked. e2fsck returns 0 for a consistent image whether or
# not its superblock says it was unmounted cleanly, so a boot that QEMU's
# timeout ended without the last sync still passes.
#
# For a disk that must stay byte for byte as it was (a read-only mount),
# `record` writes the sha256 of IMAGE to SUMFILE right before QEMU starts and
# `check IMAGE SUMFILE` also requires that sha256 to be unchanged. Each
# failure names its half.

set -u

usage() {
	echo "usage: diskgate.sh check IMAGE | record IMAGE SUMFILE | check IMAGE SUMFILE" >&2
	exit 2
}

[ $# -ge 2 ] || usage

action=$1
image=$2

case $action in
record)
	[ $# -eq 3 ] || usage
	sha256sum "$image" > "$3"
	;;
check)
	[ $# -le 3 ] || usage
	if ! e2fsck -fn "$image" > /dev/null 2>&1; then
		echo "disk gate: e2fsck -fn $image failed, the file system is not clean" >&2
		e2fsck -fn "$image" >&2
		exit 1
	fi
	if [ $# -eq 3 ]; then
		if ! sha256sum -c --quiet "$3" > /dev/null 2>&1; then
			echo "disk gate: the sha256 of $image changed during the boot, the data disk was written" >&2
			exit 1
		fi
		echo "disk gate: $image passed e2fsck -fn and its sha256 is unchanged"
	else
		echo "disk gate: $image passed e2fsck -fn"
	fi
	;;
*)
	usage
	;;
esac
