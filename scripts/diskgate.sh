#!/bin/sh
# The data disk gate (storage S4, decision D3).
#
# Usage: diskgate.sh record IMAGE SUMFILE
#        diskgate.sh check IMAGE SUMFILE
#
# `record` writes the sha256 of IMAGE to SUMFILE right before QEMU starts.
# `check` runs after the boot: `e2fsck -fn IMAGE` must return 0 and the
# sha256 of IMAGE must still equal SUMFILE. The kernel mounts the disk
# read-only, so not one byte may change. Each failure names its half.

set -u

if [ $# -ne 3 ]; then
	echo "usage: diskgate.sh record|check IMAGE SUMFILE" >&2
	exit 2
fi

action=$1
image=$2
sums=$3

case $action in
record)
	sha256sum "$image" > "$sums"
	;;
check)
	if ! e2fsck -fn "$image" > /dev/null 2>&1; then
		echo "disk gate: e2fsck -fn $image failed, the file system is not clean" >&2
		e2fsck -fn "$image" >&2
		exit 1
	fi
	if ! sha256sum -c --quiet "$sums" > /dev/null 2>&1; then
		echo "disk gate: the sha256 of $image changed during the boot, the data disk was written" >&2
		exit 1
	fi
	echo "disk gate: $image passed e2fsck -fn and its sha256 is unchanged"
	;;
*)
	echo "usage: diskgate.sh record|check IMAGE SUMFILE" >&2
	exit 2
	;;
esac
