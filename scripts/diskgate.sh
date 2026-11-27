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
# It then reads the subtree that the writer self-test (Tests::Writer) leaves
# on purpose, `/dir/kept`, with `debugfs -R` and compares names, types, sizes,
# link counts and bytes with what the test wrote:
#
#     /dir/kept/hello.txt     "Kept by the ext2 writer self-test.\n"
#     /dir/kept/blocks        53348 bytes, byte i of block b is (b * 131 + i * 7 + 3) & 255
#     /dir/kept/sub/deep.txt  "deep\n"
#     /dir/kept/wide/         the records `n000` and `n049` (200-byte names, `x` padded)
#
# Directory records whose inode number is 0 (removed names) are not listed.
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

# Prints the directory records of PATH in the image as "MODE NAME SIZE",
# sorted, without `.`, `..` and records of removed names.
listing() {
	debugfs -R "ls -p $1" "$image" 2> /dev/null \
		| awk -F/ '$2 ~ /^[0-9]+$/ && $2 != 0 && $6 != "." && $6 != ".." { printf "%s %s %s\n", $3, $6, $7 }' \
		| sed 's/ *$//' | LC_ALL=C sort
}

# Prints the link count of PATH in the image.
links() {
	debugfs -R "stat $1" "$image" 2> /dev/null | sed -n 's/.*Links: \([0-9]*\).*/\1/p'
}

# expect WHAT ACTUAL WANTED: exits 1 unless the two strings are equal.
expect() {
	if [ "$2" != "$3" ]; then
		echo "disk gate: $1 in $image differs from what the writer self-test left" >&2
		printf 'got:\n%s\nwanted:\n%s\n' "$2" "$3" >&2
		exit 1
	fi
}

# Compares the subtree `/dir/kept` with what Tests::Writer wrote.
content() {
	work=$(mktemp -d) || exit 1
	trap 'rm -rf "$work"' EXIT
	filler=$(printf '%196s' '' | tr ' ' x)

	expect "the listing of /dir" "$(listing /dir)" "$(printf '040755 kept\n040755 sub')"
	expect "the listing of /dir/kept" "$(listing /dir/kept)" \
		"$(printf '040755 sub\n040755 wide\n100644 blocks 53348\n100644 hello.txt 35')"
	expect "the listing of /dir/kept/sub" "$(listing /dir/kept/sub)" "100644 deep.txt 5"
	expect "the listing of /dir/kept/wide" "$(listing /dir/kept/wide)" \
		"$(printf '100644 n000%s 0\n100644 n049%s 0' "$filler" "$filler")"

	expect "the links of /dir" "$(links /dir)" 4
	expect "the links of /dir/kept" "$(links /dir/kept)" 4
	expect "the links of /dir/kept/sub" "$(links /dir/kept/sub)" 2
	expect "the links of /dir/kept/wide" "$(links /dir/kept/wide)" 2
	expect "the links of /dir/kept/hello.txt" "$(links /dir/kept/hello.txt)" 1

	debugfs -R "cat /dir/kept/hello.txt" "$image" > "$work/hello" 2> /dev/null
	printf 'Kept by the ext2 writer self-test.\n' > "$work/hello.wanted"
	cmp -s "$work/hello" "$work/hello.wanted" || expect "the bytes of /dir/kept/hello.txt" "$(cat "$work/hello")" "$(cat "$work/hello.wanted")"

	debugfs -R "cat /dir/kept/sub/deep.txt" "$image" > "$work/deep" 2> /dev/null
	printf 'deep\n' > "$work/deep.wanted"
	cmp -s "$work/deep" "$work/deep.wanted" || expect "the bytes of /dir/kept/sub/deep.txt" "$(cat "$work/deep")" "$(cat "$work/deep.wanted")"

	debugfs -R "cat /dir/kept/blocks" "$image" > "$work/blocks" 2> /dev/null
	python3 -I -c 'import sys; sys.stdout.buffer.write(bytes(((b * 131 + i * 7 + 3) & 255) for b in range(14) for i in range(4096))[:53348])' \
		> "$work/blocks.wanted"
	if ! cmp -s "$work/blocks" "$work/blocks.wanted"; then
		echo "disk gate: the bytes of /dir/kept/blocks in $image differ from what the writer self-test wrote" >&2
		exit 1
	fi
}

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
		content
		echo "disk gate: $image passed e2fsck -fn and holds /dir/kept as the writer self-test left it"
	fi
	;;
*)
	usage
	;;
esac
