#!/bin/sh
# The data disk gate (storage S4 decision D3, S5 decisions D4 and D9).
#
# Usage: diskgate.sh check IMAGE
#        diskgate.sh check-persist IMAGE
#        diskgate.sh check-copy IMAGE
#        diskgate.sh clean IMAGE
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
# It then reads the subtrees that the tests leave on purpose with `debugfs
# -R` and compares names, types, sizes, link counts and bytes with what they
# wrote. The writer self-test (Tests::Writer) leaves:
#
#     /dir/kept/hello.txt     "Kept by the ext2 writer self-test.\n"
#     /dir/kept/blocks        53348 bytes, byte i of block b is (b * 131 + i * 7 + 3) & 255
#     /dir/kept/sub/deep.txt  "deep\n"
#     /dir/kept/wide/         the records `n000` and `n049` (200-byte names, `x` padded)
#
# and `disktest`, through the VFS, `/dir/left` (and, in the two-boot checks,
# `/dir/persist`; `check` requires it absent, `check-persist` present):
#
#     small     "Left by disktest.\n"
#     blocks    4505723 bytes (1100 blocks and 123 bytes), byte i is (i * 5 + 9) & 255
#     sparse    2097157 bytes: a hole of 2 MiB, then "tail\n"
#     empty     0 bytes
#     sub/deep  "deep\n"
#
# `Tests::DiskMapping` (storage S6) leaves `/dir/mapped` with four files of
# 4501604 bytes that `mmtest shared store` wrote through a writable shared
# mapping: `ssync`, `sfsync` and `sexit` (two waves of stores around a
# `sync`, an `fsync` or nothing) and `sunmap` (one wave, then `munmap`), each
# compared with the bytes `mapped_expected` computes from the rules in
# `user/mmtest/src/main.ign` (holes in the direct, single and double indirect
# ranges, pages over written ones, a `read` into the mapping, a last page
# that ends after 100 bytes). In the two-boot check the first boot's `mmtest
# shared persist` also leaves `/dir/mapkept`, a file of the same bytes as
# `sexit` that was stored through a mapping and never synced by its process.
#
# The seeded files (`hello.txt`, `dir/sub/note.txt`, `big`, `huge`, `vast`) must be as
# `scripts/mkdiskroot.py` wrote them, and the seeded programs `hello` and
# `fstest` the built ELF files (storage S6). Directory records whose inode
# number is 0 (removed names) are not listed.
#
# On the image of `make extenttest` (the environment variable DISK_FORMAT is
# `extent`) the tree has the directories `/dir/extents` (the image's own) and
# `/dir/ext` (left by `Tests::ExtentWriter`, checked by `extentgate.sh`) and no tree block of the
# files the tests wrote counts in `i_blocks` unless a leaf is needed: the
# Blockcounts of the seeded files and of `/dir/left` are the extent ones (`big`
# 120, `huge` 10240, `vast` 16, `blocks` 8808, `sparse` 8), the same numbers
# `disktest` expects.
#
# The built ELF files are in the directory of the environment variable
# ELF_DIR, `build/user` by default (`NAME.elf` for the program NAME).
# With `DISK_FORMAT=extent` `check-persist` takes the listing of that image
# (`/dir/ext` and `/dir/extents` too, 9 links in `/dir`) and requires the
# inodes the first boot of `scripts/twoboottest.sh` made (`/dir/persist`, its
# `blocks`, `/dir/copied` and `/dir/mapkept`) to have the extents flag 0x80000.
# `check-persist` also requires `/dir/copied`, the copy of `hello.elf` that
# `scripts/twoboottest.sh` has the first boot's shell write, byte for byte.
# `check-copy` is `check` for the boot of `scripts/shelltest.sh`, which leaves
# `/copy`, a copy of `hello.elf` the typed session wrote with a redirection:
# it must be there and equal to the ELF file.
#
# `clean IMAGE` checks the superblock state with `dumpe2fs -h`: "clean", as
# after the sync of `reboot` or `shutdown` (a boot that QEMU's timeout ended
# says "not clean").
#
# For a disk that must stay byte for byte as it was (a read-only mount),
# `record` writes the sha256 of IMAGE to SUMFILE right before QEMU starts and
# `check IMAGE SUMFILE` also requires that sha256 to be unchanged. Each
# failure names its half.

set -u

usage() {
	echo "usage: diskgate.sh check IMAGE | check-persist IMAGE | check-copy IMAGE | clean IMAGE | record IMAGE SUMFILE | check IMAGE SUMFILE" >&2
	exit 2
}

[ $# -ge 2 ] || usage


action=$1
image=$2
format=${DISK_FORMAT:-indirect}
elfs=${ELF_DIR:-$(dirname "$0")/../build/user}

# Exits 1 unless the file PATH of the image is the file LOCAL byte for byte.
same_bytes() {
	debugfs -R "cat $1" "$image" > "$work/same.bytes" 2> /dev/null
	if ! cmp -s "$work/same.bytes" "$2"; then
		echo "disk gate: $1 in $image is not $2 byte for byte" >&2
		exit 1
	fi
}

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

# Prints `Blockcount` (`i_blocks`, 512-byte units) of PATH in the image.
sectors() {
	debugfs -R "stat $1" "$image" 2> /dev/null | sed -n 's/.*Blockcount: \([0-9]*\).*/\1/p' | head -1
}

# Prints `Flags` (`i_flags`) of PATH in the image, `0x80000` for an inode
# with an extent tree.
flags() {
	debugfs -R "stat $1" "$image" 2> /dev/null | sed -n 's/.*Flags: \(0x[0-9a-f]*\).*/\1/p' | head -1
}

# expect WHAT ACTUAL WANTED: exits 1 unless the two strings are equal.
expect() {
	if [ "$2" != "$3" ]; then
		echo "disk gate: $1 in $image differs from what the writer self-test left" >&2
		printf 'got:\n%s\nwanted:\n%s\n' "$2" "$3" >&2
		exit 1
	fi
}

# Compares a tree `disktest` made at DIR with what it wrote (see above).
tree() {
	dir=$1
	expect "the listing of $dir" "$(listing "$dir")" \
		"$(printf '040755 sub\n100644 blocks 4505723\n100644 empty 0\n100644 small 18\n100644 sparse 2097157')"
	expect "the listing of $dir/sub" "$(listing "$dir/sub")" "100644 deep 5"
	expect "the links of $dir" "$(links "$dir")" 3
	expect "the links of $dir/sub" "$(links "$dir/sub")" 2

	debugfs -R "cat $dir/small" "$image" > "$work/small" 2> /dev/null
	printf 'Left by disktest.\n' > "$work/small.wanted"
	cmp -s "$work/small" "$work/small.wanted" || expect "the bytes of $dir/small" "$(cat "$work/small")" "$(cat "$work/small.wanted")"

	debugfs -R "cat $dir/sub/deep" "$image" > "$work/deep" 2> /dev/null
	printf 'deep\n' > "$work/deep.wanted"
	cmp -s "$work/deep" "$work/deep.wanted" || expect "the bytes of $dir/sub/deep" "$(cat "$work/deep")" "$(cat "$work/deep.wanted")"

	debugfs -R "cat $dir/blocks" "$image" > "$work/tree.blocks" 2> /dev/null
	python3 -I -c 'import sys; p = bytes(((i * 5 + 9) & 255) for i in range(256)); sys.stdout.buffer.write((p * 17601)[:4505723])' \
		> "$work/tree.blocks.wanted"
	if ! cmp -s "$work/tree.blocks" "$work/tree.blocks.wanted"; then
		echo "disk gate: the bytes of $dir/blocks in $image differ from what disktest wrote" >&2
		exit 1
	fi

	debugfs -R "cat $dir/sparse" "$image" > "$work/sparse" 2> /dev/null
	python3 -I -c 'import sys; sys.stdout.buffer.write(bytes(2097152) + b"tail\n")' > "$work/sparse.wanted"
	if ! cmp -s "$work/sparse" "$work/sparse.wanted"; then
		echo "disk gate: the bytes of $dir/sparse in $image differ from what disktest wrote" >&2
		exit 1
	fi

	# The numbers `disktest` expects of `fstat` (D22): 1104 blocks for the
	# file of 1101 data blocks and its three indirect ones, 2 for the sparse one.
	# On an extent image there are no indirect blocks: 1101 and 1.
	if [ "$format" = extent ]; then
		expect "the Blockcount of $dir/blocks" "$(sectors "$dir/blocks")" 8808
		expect "the Blockcount of $dir/sparse" "$(sectors "$dir/sparse")" 8
	else
		expect "the Blockcount of $dir/blocks" "$(sectors "$dir/blocks")" 8832
		expect "the Blockcount of $dir/sparse" "$(sectors "$dir/sparse")" 16
	fi

	expect "the size of $dir/empty" "$(debugfs -R "stat $dir/empty" "$image" 2> /dev/null | sed -n 's/.*Size: \([0-9]*\).*/\1/p' | head -1)" 0
}

# The seeded files are as scripts/mkdiskroot.py wrote them.
seeded() {
	debugfs -R "cat /hello.txt" "$image" > "$work/hello.seed" 2> /dev/null
	printf 'Hello from the disk.\n' > "$work/hello.seed.wanted"
	cmp -s "$work/hello.seed" "$work/hello.seed.wanted" || expect "the bytes of /hello.txt" "$(cat "$work/hello.seed")" "$(cat "$work/hello.seed.wanted")"

	debugfs -R "cat /dir/sub/note.txt" "$image" > "$work/note.seed" 2> /dev/null
	printf 'A note two directories down.\n' > "$work/note.seed.wanted"
	cmp -s "$work/note.seed" "$work/note.seed.wanted" || expect "the bytes of /dir/sub/note.txt" "$(cat "$work/note.seed")" "$(cat "$work/note.seed.wanted")"

	for file in big:61440 huge:5242880; do
		name=${file%%:*}
		size=${file##*:}
		debugfs -R "cat /$name" "$image" > "$work/$name.seed" 2> /dev/null
		python3 -I -c "import sys; p = bytes(((i * 7 + 3) & 255) for i in range(256)); sys.stdout.buffer.write((p * ($size // 256 + 1))[:$size])" \
			> "$work/$name.seed.wanted"
		if ! cmp -s "$work/$name.seed" "$work/$name.seed.wanted"; then
			echo "disk gate: the seeded file /$name in $image changed" >&2
			exit 1
		fi
	done

	same_bytes /hello "$elfs/hello.elf"
	same_bytes /fstest "$elfs/fstest.elf"

	# The `i_blocks` that `disktest` expects of `fstat` (D22).
	wanted="hello.txt:8 empty:0 big:128 huge:10264 vast:40"
	[ "$format" = extent ] && wanted="hello.txt:8 empty:0 big:120 huge:10240 vast:16"
	for file in $wanted; do
		expect "the Blockcount of /${file%%:*}" "$(sectors "/${file%%:*}")" "${file##*:}"
	done

	# The sparse file: 100 bytes at 64 MiB and the last 300 bytes, holes
	# elsewhere, compared a chunk at a time.
	if ! debugfs -R "cat /vast" "$image" 2> /dev/null | python3 -I -c '
import sys
size, middle = 104857600, 67108864
runs = ((middle, bytes((i * 5 + 1) & 255 for i in range(100))), (size - 300, bytes((i * 7 + 3) & 255 for i in range(300))))
position, chunk = 0, 1 << 20
while True:
    data = sys.stdin.buffer.read(chunk)
    if not data:
        break
    wanted = bytearray(len(data))
    for start, run in runs:
        low, high = max(start, position), min(start + len(run), position + len(data))
        if low < high:
            wanted[low - position:high - position] = run[low - start:high - start]
    if data != bytes(wanted):
        sys.exit(1)
    position += len(data)
sys.exit(0 if position == size else 1)'; then
		echo "disk gate: the seeded file /vast in $image changed" >&2
		exit 1
	fi
}

# Writes to the file $2 the bytes `mmtest shared store` leaves in a file: $1
# is 1 when the second wave of stores ran, 0 for the variant that unmapped
# first.
mapped_expected() {
	python3 -I -c '
import sys
PAGE, PAGES, TAIL = 4096, 1099, 100
second = sys.argv[1] == "1"
motd = b"Welcome to IgniOS.\n"
data = bytearray(PAGES * PAGE + TAIL)
data.extend(bytes(PAGE))
def written(p):
    return bytes((p * 13 + i + 5) & 255 for i in range(PAGE))
def pattern(p):
    return bytes((p * 31 + i * 7 + 1) & 255 for i in range(PAGE))
for p in (2, 700, 5, 1034):
    data[p * PAGE:(p + 1) * PAGE] = written(p)
for p in (0, 11, 1035, 1036, PAGES):
    data[p * PAGE:(p + 1) * PAGE] = pattern(p)
data[12 * PAGE:(12 + 1) * PAGE] = pattern(12)
data[12 * PAGE:12 * PAGE + len(motd)] = motd
for p in (2, 700):
    data[p * PAGE + 100:p * PAGE + 108] = bytes([0xE0 + (p & 15)]) * 8
data[5 * PAGE + 200:5 * PAGE + 208] = bytes([0xAB]) * 8
if second:
    for p in (0, 11, 12, 1035, 1036, PAGES, 2, 700):
        data[p * PAGE + 17] = (0x5A ^ p) & 255
sys.stdout.buffer.write(bytes(data[:PAGES * PAGE + TAIL]))
' "$1" > "$2"
}

# Exits 1 unless the file $1 of the image is the bytes `mapped_expected $2`
# computes.
same_mapped() {
	mapped_expected "$2" "$work/mapped.wanted"
	same_bytes "$1" "$work/mapped.wanted"
}

# Compares the subtrees the tests leave with what they wrote. `persist` is
# `present` or `absent`: whether `/dir/persist` must be there.
content() {
	persist=$1
	work=$(mktemp -d) || exit 1
	trap 'rm -rf "$work"' EXIT
	filler=$(printf '%196s' '' | tr ' ' x)

	if [ "$persist" = present ]; then
		if [ "$format" = extent ]; then
			expect "the listing of /dir" "$(listing /dir)" \
				"$(printf '040755 ext\n040755 extents\n040755 kept\n040755 left\n040755 mapped\n040755 persist\n040755 sub\n100644 copied %s\n100644 mapkept 4501604' "$(wc -c < "$elfs/hello.elf")")"
			expect "the links of /dir" "$(links /dir)" 9

			for path in /dir/persist /dir/persist/blocks /dir/copied /dir/mapkept; do
				expect "the flags of $path" "$(flags "$path")" 0x80000
			done
		else
			expect "the listing of /dir" "$(listing /dir)" \
				"$(printf '040755 kept\n040755 left\n040755 mapped\n040755 persist\n040755 sub\n100644 copied %s\n100644 mapkept 4501604' "$(wc -c < "$elfs/hello.elf")")"
			expect "the links of /dir" "$(links /dir)" 7
		fi

		same_bytes /dir/copied "$elfs/hello.elf"
		same_mapped /dir/mapkept 1
	else
		if [ "$format" = extent ]; then
			expect "the listing of /dir" "$(listing /dir)" "$(printf '040755 ext\n040755 extents\n040755 kept\n040755 left\n040755 mapped\n040755 sub')"
			expect "the links of /dir" "$(links /dir)" 8
		else
			expect "the listing of /dir" "$(listing /dir)" "$(printf '040755 kept\n040755 left\n040755 mapped\n040755 sub')"
			expect "the links of /dir" "$(links /dir)" 6
		fi
	fi

	expect "the listing of /dir/mapped" "$(listing /dir/mapped)" \
		"$(printf '100644 sexit 4501604\n100644 sfsync 4501604\n100644 ssync 4501604\n100644 sunmap 4501604')"
	expect "the links of /dir/mapped" "$(links /dir/mapped)" 2
	same_mapped /dir/mapped/ssync 1
	same_mapped /dir/mapped/sfsync 1
	same_mapped /dir/mapped/sexit 1
	same_mapped /dir/mapped/sunmap 0

	expect "the listing of /dir/kept" "$(listing /dir/kept)" \
		"$(printf '040755 sub\n040755 wide\n100644 blocks 53348\n100644 hello.txt 35')"
	expect "the listing of /dir/kept/sub" "$(listing /dir/kept/sub)" "100644 deep.txt 5"
	expect "the listing of /dir/kept/wide" "$(listing /dir/kept/wide)" \
		"$(printf '100644 n000%s 0\n100644 n049%s 0' "$filler" "$filler")"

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

	tree /dir/left
	[ "$persist" = present ] && tree /dir/persist
	seeded
}

case $action in
record)
	[ $# -eq 3 ] || usage
	sha256sum "$image" > "$3"
	;;
clean)
	[ $# -eq 2 ] || usage
	state=$(dumpe2fs -h "$image" 2> /dev/null | sed -n 's/^Filesystem state: *//p')
	if [ "$state" != clean ]; then
		echo "disk gate: the superblock of $image says '$state', not 'clean', after a sync of reboot or shutdown" >&2
		exit 1
	fi
	echo "disk gate: $image is marked clean"
	;;
check-persist)
	[ $# -eq 2 ] || usage
	if ! e2fsck -fn "$image" > /dev/null 2>&1; then
		echo "disk gate: e2fsck -fn $image failed, the file system is not clean" >&2
		e2fsck -fn "$image" >&2
		exit 1
	fi
	content present
	echo "disk gate: $image passed e2fsck -fn and holds the trees the tests left, /dir/persist too"
	;;
check-copy)
	[ $# -eq 2 ] || usage
	if ! e2fsck -fn "$image" > /dev/null 2>&1; then
		echo "disk gate: e2fsck -fn $image failed, the file system is not clean" >&2
		e2fsck -fn "$image" >&2
		exit 1
	fi
	content absent
	same_bytes /copy "$elfs/hello.elf"
	echo "disk gate: $image passed e2fsck -fn and /copy is hello.elf byte for byte"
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
		content absent
		echo "disk gate: $image passed e2fsck -fn and holds /dir/kept and /dir/left as the tests left them"
	fi
	;;
*)
	usage
	;;
esac
