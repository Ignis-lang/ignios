#!/usr/bin/env bash
# The extent image and its host gate (storage S7, decisions D8, D9 and D10).
#
# Usage: extentgate.sh build IMAGE UUID HASH-SEED DISKROOT
#        extentgate.sh check IMAGE ELF-DIR
#        extentgate.sh mixed-build IMAGE UUID HASH-SEED DISKROOT
#        extentgate.sh mixed-check IMAGE ELF-DIR
#
# `build` makes IMAGE (64 MiB, 4 KiB blocks, 128-byte inodes, `mke2fs -t ext2
# -O none,filetype,sparse_super,extent`, the UUID UUID) from DISKROOT, the
# seeded tree of `scripts/mkdiskroot.py`, so the files and inode numbers are
# those of the seeded image (`/hello.txt`, `/dir/sub/note.txt`, `big`, `huge`,
# `vast`, `empty`, `hello`, `fstest`) with their blocks in extents, and then
# adds with `debugfs -w`, after `mke2fs` so that no seeded inode number moves:
#
#     /dir/extents/frag     47 blocks less 100 bytes with 12 islands of data,
#                           island i of 1 + i % 3 blocks from file block 4 * i:
#                           more than 4 extents, so the root points at a leaf
#                           block (depth 1)
#     /dir/extents/deep     3999 blocks, data in every even file block: 2000
#                           extents of one block, which do not fit in 4 leaf
#                           blocks of 340, so the tree has depth 2
#     /dir/extents/unwritten
#                           18 blocks: data in 2-5 and 10, unwritten extents
#                           (`debugfs fallocate`, the extents `Uninit` of
#                           `debugfs ex`) in 6-9 and 14-15, holes in 0-1, 11-13
#                           and 16-17; the disk blocks under the unwritten
#                           extents hold 0xEE, which must never be read
#
# With the environment variable JOURNAL set (storage S8: `make
# journalextenttest`) `build` adds `has_journal` to the features, so the image
# has a 1024-block journal in an inode with extents, and `check` expects it in
# the feature list; nothing else changes (the journal is `journalgate.sh`'s).
#
# A data block of those files holds its file block number, 4 bytes little
# endian, then bytes (block * 131 + i * 7 + 3) & 255 at byte i of the block;
# a hole and an unwritten extent read as zeros. `Tests::Extents`
# (kernel/src/tests/extents.ign) and `disktest` (user/disktest) hold the same
# layout. As for the seeded image, bytes 21-4095 of the block of `hello.txt`
# are 0xAA.
#
# Everything is made without root and without a loop device: the files with
# holes are host files with holes, copied by `debugfs write`, which keeps them;
# depth 2 comes from 2000 extents; unwritten extents from `debugfs fallocate`.
# A tree of depth 3 or more needs more than 460000 extents and is covered by
# `Tests::Extents` on trees it builds on the scratch disk.
#
# `check` runs after the boot and requires what the kernel must not have
# changed: the features `dumpe2fs -h` shows, the shape of every tree as
# `debugfs ex` sees it (depth, extent counts, unwritten extents), the blocks
# `debugfs stat` counts (`Blockcount`, the numbers `disktest` expects as
# `st_blocks`), and every file byte for byte (`debugfs cat`). The caller runs
# `DISK_FORMAT=extent diskgate.sh check IMAGE` for `e2fsck -fn` and the files
# the self-tests and `disktest` left.

# `mixed-build` makes the image of `make mixedtest` (D2, D9): the seeded tree
# on an image made without the `extent` feature, then converted with `tune2fs
# -O extent`, so every file it holds is indirect and the feature is on. The
# kernel (`Tests::ExtentWriter::checkMixed`) grows and cuts the indirect
# `/big`, and makes `/dir/mixed` and `/dir/mixed/new`, which must have extents.
# `mixed-check` runs after the boot: `e2fsck -fn` returns 0, the flags
# `debugfs stat` shows are 0 for every file that was there (`/big`, `/hello.txt`,
# `/huge`, `/dir`) and 0x80000 for the two the kernel made, `big` is as it was
# (128 sectors, its bytes) and `new` is one extent with the pattern.

set -uo pipefail

usage() {
  echo "usage: extentgate.sh build IMAGE UUID HASH-SEED DISKROOT | check IMAGE ELF-DIR | mixed-build IMAGE UUID HASH-SEED DISKROOT | mixed-check IMAGE ELF-DIR" >&2
  exit 2
}

[ $# -ge 2 ] || usage

action=$1
image=$2

# Writes the files of /dir/extents for the host into $1.
make_files() {
  python3 -I - "$1" <<'EOF'
import os
import sys

BLOCK = 4096


def tagged(block):
    return bytes((block & 0xFFFFFFFF).to_bytes(4, "little")) + bytes(
        (block * 131 + i * 7 + 3) & 255 for i in range(4, BLOCK))


def make(path, blocks, size):
    with open(path, "wb") as handle:
        handle.truncate(size)
        for block in blocks:
            handle.seek(block * BLOCK)
            handle.write(tagged(block))
        handle.truncate(size)


root = sys.argv[1]
frag = [4 * i + j for i in range(12) for j in range(1 + i % 3)]
make(os.path.join(root, "frag.host"), frag, 47 * BLOCK - 100)
make(os.path.join(root, "deep.host"), range(0, 3999, 2), 3999 * BLOCK)
make(os.path.join(root, "unwritten.host"), [2, 3, 4, 5, 10], 18 * BLOCK)
EOF
}

# Prints the expected bytes of file $1 (frag, deep or unwritten).
expected() {
  python3 -I - "$1" <<'EOF'
import sys

BLOCK = 4096


def tagged(block):
    return bytes((block & 0xFFFFFFFF).to_bytes(4, "little")) + bytes(
        (block * 131 + i * 7 + 3) & 255 for i in range(4, BLOCK))


name = sys.argv[1]
if name == "frag":
    data, size = {4 * i + j for i in range(12) for j in range(1 + i % 3)}, 47 * BLOCK - 100
elif name == "deep":
    data, size = set(range(0, 3999, 2)), 3999 * BLOCK
else:
    data, size = {2, 3, 4, 5, 10}, 18 * BLOCK
out = bytearray(size)
for block in data:
    start = block * BLOCK
    chunk = tagged(block)[: max(0, min(BLOCK, size - start))]
    out[start:start + len(chunk)] = chunk
sys.stdout.buffer.write(bytes(out))
EOF
}

# Prints the bytes of /dir/ext/$1 that `Tests::ExtentWriter` wrote: file
# blocks `(block * 131 + i * 7 + 3 + $2) & 255` at byte i, 819100 bytes for
# seq and 1000 blocks for twoa and twob.
expected_ext() {
  python3 -I - "$1" "$2" <<'EOF'
import sys

BLOCK = 4096
name, salt = sys.argv[1], int(sys.argv[2])
blocks, size = (200, 200 * BLOCK - 100) if name == "seq" else (1000, 1000 * BLOCK)
data = bytearray()
for block in range(blocks):
    data.extend(bytes((block * 131 + i * 7 + 3 + salt) & 255 for i in range(BLOCK)))
sys.stdout.buffer.write(bytes(data[:size]))
EOF
}

# The `Blockcount` of PATH in the image.
sectors() {
  debugfs -R "stat $1" "$image" 2> /dev/null | sed -n 's/.*Blockcount: \([0-9]*\).*/\1/p' | head -1
}

# The `debugfs ex` lines of PATH that describe extents (not the heading).
extent_lines() {
  debugfs -R "ex $1" "$image" 2> /dev/null | grep -E '^ *[0-9]+/ *[0-9]+ '
}

fail() {
  echo "extent gate: $*" >&2
  exit 1
}

case $action in
build)
  [ $# -eq 5 ] || usage
  uuid=$3
  seed=$4
  root=$5
  work=$(mktemp -d) || exit 1
  trap 'rm -rf "$work"' EXIT

  make_files "$work" || exit 1
  rm -f "$image"
  E2FSPROGS_FAKE_TIME=0 mke2fs -q -t ext2 -b 4096 -I 128 -O "none,${JOURNAL:+has_journal,}filetype,sparse_super,extent" -U "$uuid" \
    -E root_owner=0:0,hash_seed="$seed" -d "$root" -F "$image" 64M || exit 1

  # `debugfs -f` takes the host files by path, so run it from $work.
  cat > "$work/debugfs.cmd" <<EOF
cd /dir
mkdir extents
cd /dir/extents
write $work/frag.host frag
write $work/deep.host deep
write $work/unwritten.host unwritten
fallocate /dir/extents/unwritten 6 9
fallocate /dir/extents/unwritten 14 15
EOF
  E2FSPROGS_FAKE_TIME=0 debugfs -w -f "$work/debugfs.cmd" "$image" > "$work/debugfs.log" 2>&1 || {
    cat "$work/debugfs.log" >&2
    exit 1
  }

  # 0xEE under the unwritten extents.
  extent_lines /dir/extents/unwritten | awk '$NF == "Uninit" { print $(NF - 4), $(NF - 1) }' > "$work/uninit.txt"
  [ "$(wc -l < "$work/uninit.txt")" -eq 2 ] || fail "/dir/extents/unwritten does not have two unwritten extents"
  while read -r start length; do
    head -c $((length * 4096)) /dev/zero | tr '\000' '\356' \
      | dd of="$image" bs=4096 seek="$start" conv=notrunc status=none || exit 1
  done < "$work/uninit.txt"

  # 0xAA after the 21 bytes of hello.txt, as in the seeded image.
  block=$(debugfs -R 'blocks /hello.txt' "$image" 2> /dev/null | tr -d ' ')
  [ -n "$block" ] || fail "hello.txt has no block"
  head -c 4075 /dev/zero | tr '\000' '\252' \
    | dd of="$image" bs=1 seek=$((block * 4096 + 21)) conv=notrunc status=none || exit 1

  e2fsck -fn "$image" > /dev/null 2>&1 || fail "e2fsck -fn $image failed after the build"
  echo "extent gate: built $image"
  ;;
check)
  [ $# -eq 3 ] || usage
  elfs=$3
  work=$(mktemp -d) || exit 1
  trap 'rm -rf "$work"' EXIT

  features=$(dumpe2fs -h "$image" 2> /dev/null | sed -n 's/^Filesystem features: *//p')
  [ "$features" = "${JOURNAL:+has_journal }filetype extent sparse_super" ] || fail "the features of $image are '$features'"
  echo "extent gate: features: $features"

  # The seeded files have their extents in the root: one extent each (two for
  # the sparse `vast`), none for `empty`.
  for file in hello.txt:1 big:1 huge:1 vast:2 empty:0 dir/sub/note.txt:1; do
    path=/${file%%:*}
    lines=$(extent_lines "$path")
    count=0
    [ -n "$lines" ] && count=$(printf '%s\n' "$lines" | wc -l)
    [ "$count" = "${file##*:}" ] || fail "$path has $count extents, wanted ${file##*:}"
    if [ "$count" -gt 0 ] && [ "$(printf '%s\n' "$lines" | grep -vc '^ *0/ 0 ')" != 0 ]; then
      fail "$path does not keep its extents in the root"
    fi
  done

  # The shape of the trees of /dir/extents: the depth, the extents of the
  # leaves, the unwritten ones.
  shape() {
    lines=$(extent_lines "/dir/extents/$1")
    depth=$(printf '%s\n' "$lines" | awk '{ level = $1; sub("/", "", level); if (level + 0 > max) max = level + 0 } END { print max + 0 }')
    leaves=$(printf '%s\n' "$lines" | awk '{ level = $1; sub("/", "", level); if (level + 0 == $2 + 0) count++ } END { print count + 0 }')
    unwritten=$(printf '%s\n' "$lines" | grep -c 'Uninit')
    echo "extent gate: $1: depth $depth, $leaves extents, $unwritten unwritten"
  }

  shape frag
  [ "$depth" = 1 ] && [ "$leaves" -gt 4 ] && [ "$unwritten" = 0 ] || fail "frag is not a tree of depth 1 with more than 4 extents"
  shape deep
  [ "$depth" = 2 ] && [ "$leaves" = 2000 ] && [ "$unwritten" = 0 ] || fail "deep is not a tree of depth 2 with 2000 extents"
  shape unwritten
  [ "$depth" = 0 ] && [ "$leaves" = 4 ] && [ "$unwritten" = 2 ] || fail "unwritten is not a root of 4 extents, 2 of them unwritten"

  # What `st_blocks` is on this image (`disktest` expects the same): 512-byte
  # sectors of data and tree blocks, 8 per 4 KiB block; an extent tree block
  # counts like an indirect one and the root in the inode counts nothing, so
  # `big` is 15 blocks (the indirect image: 16), `huge` 1280 (1283), `vast` 2
  # (5), `frag` 24 data blocks and a leaf, `deep` 2000 and 7 tree blocks (the
  # index node and 6 leaves), `unwritten` 4 + 1 written and 6 unwritten.
  for file in hello.txt:8 empty:0 big:120 huge:10240 vast:16 dir:8 dir/extents/frag:200 dir/extents/deep:16056 dir/extents/unwritten:88; do
    path=/${file%%:*}
    got=$(sectors "$path")
    echo "extent gate: Blockcount of $path is $got"
    [ "$got" = "${file##*:}" ] || fail "the Blockcount of $path is $got, wanted ${file##*:}"
  done

  # Every file byte for byte.
  for name in frag deep unwritten; do
    expected "$name" > "$work/$name.wanted"
    debugfs -R "cat /dir/extents/$name" "$image" > "$work/$name" 2> /dev/null
    cmp -s "$work/$name" "$work/$name.wanted" || fail "/dir/extents/$name differs from the layout it was built with"
  done

  debugfs -R "cat /hello.txt" "$image" 2> /dev/null | cmp -s - <(printf 'Hello from the disk.\n') || fail "/hello.txt changed"
  debugfs -R "cat /dir/sub/note.txt" "$image" 2> /dev/null | cmp -s - <(printf 'A note two directories down.\n') || fail "/dir/sub/note.txt changed"

  for file in big:61440 huge:5242880; do
    name=${file%%:*}
    size=${file##*:}
    python3 -I -c "import sys; p = bytes(((i * 7 + 3) & 255) for i in range(256)); sys.stdout.buffer.write((p * ($size // 256 + 1))[:$size])" \
      > "$work/$name.wanted"
    debugfs -R "cat /$name" "$image" 2> /dev/null | cmp -s - "$work/$name.wanted" || fail "/$name changed"
  done

  for program in hello fstest; do
    debugfs -R "cat /$program" "$image" 2> /dev/null | cmp -s - "$elfs/$program.elf" || fail "/$program is not $elfs/$program.elf"
  done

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
    fail "/vast changed"
  fi

  # What the kernel wrote: every inode it made has the extents flag, and the
  # extents the host sees for the files the tests grew are the ones the
  # writer promises: files written in order are one long extent in the root,
  # `Tests::ExtentWriter`'s `twoa` and `twob` (an extent a block) a tree of
  # depth 2 with 851 extents or more, whose bytes are the pattern of their
  # file block (`twob`'s shifted by one).
  for path in /dir/ext /dir/ext/seq /dir/ext/twoa /dir/ext/twob /dir/left /dir/left/blocks /dir/left/sparse \
    /dir/left/small /dir/kept /dir/kept/blocks /dir/mapped /dir/mapped/ssync; do
    flags=$(debugfs -R "stat $path" "$image" 2> /dev/null | sed -n 's/.*Flags: \(0x[0-9a-f]*\).*/\1/p' | head -1)
    [ "$flags" = 0x80000 ] || fail "$path has flags '$flags', not the extents flag alone"
  done

  written() {
    lines=$(extent_lines "$1")
    depth=$(printf '%s\n' "$lines" | awk '{ level = $1; sub("/", "", level); if (level + 0 > max) max = level + 0 } END { print max + 0 }')
    leaves=$(printf '%s\n' "$lines" | awk '{ level = $1; sub("/", "", level); if (level + 0 == $2 + 0) count++ } END { print count + 0 }')
    echo "extent gate: $1: depth $depth, $leaves extents"
  }

  for path in /dir/ext/seq /dir/left/blocks /dir/kept/blocks; do
    written "$path"
    [ "$depth" = 0 ] && [ "$leaves" -le 4 ] || fail "$path, written in order, is not at most 4 extents in the root"
  done
  written /dir/kept/blocks
  [ "$leaves" = 1 ] || fail "/dir/kept/blocks (14 blocks written in order) is not one extent"
  written /dir/left/blocks
  [ "$leaves" = 1 ] || fail "/dir/left/blocks (1101 blocks written in order) is not one extent"

  for path in /dir/ext/twoa /dir/ext/twob; do
    written "$path"
    [ "$depth" = 2 ] && [ "$leaves" -ge 851 ] || fail "$path is not a tree of depth 2 with 851 extents or more"
    blocks=$(sectors "$path")
    # 1000 data blocks, an index node and the leaves of at most 340 extents.
    [ "$blocks" -gt 8008 ] && [ "$blocks" -le 8128 ] || fail "the Blockcount of $path is $blocks"
  done
  expected_ext twoa 0 > "$work/twoa.wanted"
  expected_ext twob 1 > "$work/twob.wanted"
  expected_ext seq 0 > "$work/seq.wanted"
  for name in seq twoa twob; do
    debugfs -R "cat /dir/ext/$name" "$image" > "$work/ext.$name" 2> /dev/null
    cmp -s "$work/ext.$name" "$work/$name.wanted" || fail "/dir/ext/$name differs from the pattern the kernel wrote"
  done
  [ "$(sectors /dir/ext/seq)" = 1600 ] || fail "the Blockcount of /dir/ext/seq is not 1600"

  echo "extent gate: $image holds the tree it was built with"
  ;;
mixed-build)
  [ $# -eq 5 ] || usage
  rm -f "$image"
  E2FSPROGS_FAKE_TIME=0 mke2fs -q -t ext2 -b 4096 -I 128 -O none,filetype,sparse_super -U "$3" \
    -E root_owner=0:0,hash_seed="$4" -d "$5" -F "$image" 64M || exit 1
  E2FSPROGS_FAKE_TIME=0 tune2fs -O extent "$image" > /dev/null || exit 1
  features=$(dumpe2fs -h "$image" 2> /dev/null | sed -n 's/^Filesystem features: *//p')
  [ "$features" = "filetype extent sparse_super" ] || fail "the features of $image are '$features'"
  e2fsck -fn "$image" > /dev/null 2>&1 || fail "e2fsck -fn $image failed after the conversion"
  for path in /big /hello.txt /huge /dir /dir/sub/note.txt; do
    flags=$(debugfs -R "stat $path" "$image" 2> /dev/null | sed -n 's/.*Flags: \(0x[0-9a-f]*\).*/\1/p' | head -1)
    [ "$flags" = 0x0 ] || fail "$path has flags '$flags' after the conversion, it must stay indirect"
  done
  echo "extent gate: built $image, indirect files with the extent feature"
  ;;
mixed-check)
  [ $# -eq 3 ] || usage
  elfs=$3
  work=$(mktemp -d) || exit 1
  trap 'rm -rf "$work"' EXIT

  e2fsck -fn "$image" > /dev/null 2>&1 || { e2fsck -fn "$image" >&2; fail "e2fsck -fn $image failed"; }
  echo "extent gate: e2fsck -fn returns 0"
  for path in /big /hello.txt /huge /vast /dir /dir/sub/note.txt; do
    flags=$(debugfs -R "stat $path" "$image" 2> /dev/null | sed -n 's/.*Flags: \(0x[0-9a-f]*\).*/\1/p' | head -1)
    echo "extent gate: flags of $path: $flags"
    [ "$flags" = 0x0 ] || fail "$path was indirect and has flags '$flags'"
  done
  for path in /dir/mixed /dir/mixed/new; do
    flags=$(debugfs -R "stat $path" "$image" 2> /dev/null | sed -n 's/.*Flags: \(0x[0-9a-f]*\).*/\1/p' | head -1)
    echo "extent gate: flags of $path: $flags"
    [ "$flags" = 0x80000 ] || fail "$path was made by the kernel and has flags '$flags', not the extents flag"
  done

  [ "$(sectors /big)" = 128 ] || fail "the Blockcount of /big is not 128 after the kernel grew and cut it"
  [ "$(sectors /huge)" = 10264 ] || fail "the Blockcount of /huge changed"
  for file in big:61440 huge:5242880; do
    name=${file%%:*}
    size=${file##*:}
    python3 -I -c "import sys; p = bytes(((i * 7 + 3) & 255) for i in range(256)); sys.stdout.buffer.write((p * ($size // 256 + 1))[:$size])" \
      > "$work/$name.wanted"
    debugfs -R "cat /$name" "$image" 2> /dev/null | cmp -s - "$work/$name.wanted" || fail "/$name changed"
  done
  debugfs -R "cat /hello.txt" "$image" 2> /dev/null | cmp -s - <(printf 'Hello from the disk.\n') || fail "/hello.txt changed"

  lines=$(extent_lines /dir/mixed/new)
  [ "$(printf '%s\n' "$lines" | wc -l)" = 1 ] && [ "$(printf '%s\n' "$lines" | grep -c '^ *0/ 0 ')" = 1 ] || fail "/dir/mixed/new is not one extent in the root"
  [ "$(sectors /dir/mixed/new)" = 160 ] || fail "the Blockcount of /dir/mixed/new is not 160"
  expected_ext seq 0 > "$work/seq.wanted"
  head -c $((20 * 4096 - 7)) "$work/seq.wanted" > "$work/new.wanted"
  debugfs -R "cat /dir/mixed/new" "$image" 2> /dev/null | cmp -s - "$work/new.wanted" || fail "/dir/mixed/new differs from the pattern"
  echo "extent gate: $image holds indirect files and extent files side by side"
  ;;
*)
  usage
  ;;
esac
