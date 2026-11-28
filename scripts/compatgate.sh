#!/usr/bin/env bash
# The compatibility gate (storage S5, decisions D14 and D15): the kernel
# changes an ext2 image that has features the writer does not model, and
# `e2fsck -fn` must still return 0 afterwards.
#
# Usage: compatgate.sh build IMAGE UUID
#        compatgate.sh boot SERIAL-LOG TIMEOUT-SECONDS -- QEMU-COMMAND...
#        compatgate.sh check IMAGE
#        compatgate.sh foreign IMAGE UUID
#        compatgate.sh check-foreign IMAGE
#
# `build` makes IMAGE (16 MiB, 4 KiB blocks, 128-byte inodes, features
# `filetype`, `sparse_super`, `dir_index` and `ext_attr`, the UUID UUID) from a
# tree, and IMAGE.state with the block numbers `check` needs. The kernel runs
# `disktest compat` only on a disk with the UUID the Makefile pins
# (`COMPAT_UUID`) and `Tests::Seeded::isCompat` knows:
#
#     /htree/            400 files `entry-NNN-` and 27 x; `e2fsck -fyD` gives the
#                        directory an htree index (the flag 0x1000 is checked)
#     /xattr/            `plain0`-`plain9`, `pair-a`, `pair-b`, `twin-a`, `twin-b`,
#                        `trio-a`, `trio-b`, `trio-c` and `trunc-x` (12288 bytes),
#                        each with the attributes `user.tag` and `user.number`
#     /tail/             `grow-warm`, `grow-cold`, `gap-warm`, `gap-cold`: 22 bytes
#                        of text; `edge-cold`: 21 bytes; their block holds 0xAA
#                        past the text (as the Makefile does for hello.txt of
#                        the seeded image)
#
# `mke2fs -d` copies the attributes of the tree. It gives every file a
# block of its own, even when the attributes are equal (measured here: ten
# files with the same two attributes took ten blocks), so the sharing is made
# by hand with `debugfs`, as a kernel of Linux would have made it: `pair-b`
# and `twin-b` point at the block of `pair-a` and `twin-a`, `trio-b` and
# `trio-c` at the block of `trio-a`, their own blocks are freed and the
# reference count in the block header is set to the number of files (2, 2 and
# 3). The image must pass `e2fsck -fn` before the boot, which proves that.
#
# `disktest compat` also grows the files of `/tail` (D16): `grow-warm` and
# `grow-cold` to 8192 bytes with `ftruncate`, `gap-warm` and `gap-cold` by a
# write of `grown` at 6000, each with the page of its old last block cached
# (read first; "warm") or not (cold). `edge-cold` gets `edge` written at 4096,
# less than a page past its end of 21 bytes. `check` reads them back from the
# image: the text, zeros up to the new end (or to 6000, or to 4096), the bytes
# written. Only the zeros that reached the disk count, not what the page cache
# shows.
#
# `boot` runs QEMU (the command must send COM1 to SERIAL-LOG and must not
# claim stdio), types `shutdown` at the prompt and requires QEMU to power
# itself off. `disktest compat` runs during the boot (see user/disktest): it
# unlinks every 7th file of `/htree` and creates 200 new names there, then
# unlinks ten of the files of `/xattr`: `pair-a` (its block stays for
# `pair-b`), `twin-a` and `twin-b` (their block must be freed), `trio-a` and
# `trio-b` (their block stays for `trio-c`, with a reference count of 1) and
# five plain ones; it cuts `trunc-x` to 0 bytes.
#
# `foreign` makes the same image with another UUID and a file `/compat` (what
# an earlier kernel took as the mark of this image), and keeps a copy of it
# in IMAGE.before. The kernel must not write it (D21): after a boot,
# `check-foreign` requires `e2fsck -fn` to return 0 and the superblock to say
# clean, and the image to differ from IMAGE.before only in bytes 48-53 of
# the superblock (`s_wtime` and `s_mnt_count`, what a plain read-write mount
# and the final sync write: the state goes to not clean at the first write and
# back to clean at the sync).
#
# `check` runs after the boot: `e2fsck -fn` returns 0, the superblock says
# clean, the free counts of the superblock equal the sum of the groups', the
# names of `/htree` and `/xattr` are the ones `disktest compat` leaves, the
# block of `pair-b` and the one of `trio-c` are in use with reference count 1,
# the block the twins shared is free, `trunc-x` has size 0 and 8 sectors (its
# attribute block), and the files of `/tail` hold the zeros and bytes it wrote.

set -uo pipefail

usage() {
  echo "usage: compatgate.sh build IMAGE UUID | boot SERIAL-LOG TIMEOUT-SECONDS -- QEMU-COMMAND... | check IMAGE | foreign IMAGE UUID | check-foreign IMAGE" >&2
  exit 2
}

# The names of the 400 files of /htree, and of the 200 that replace some.
entry_name() { printf 'entry-%03d-%s' "$1" xxxxxxxxxxxxxxxxxxxxxxxxxxx; }
fresh_name() { printf 'fresh-%03d-%s' "$1" xxxxxxxxxxxxxxxxxxxxxxxxxxx; }

# The hash seed of the image (its UUID is an argument of `build`).
HASH_SEED=6a1f0e2c-5d3b-4e8a-9c7f-1b2d3e4f5a63

# Prints the `File ACL` block of PATH in IMAGE.
acl_of() {
  debugfs -R "stat $2" "$1" 2> /dev/null | sed -n 's/.*File ACL: \([0-9]*\).*/\1/p' | head -1
}

# Prints the number after FIELD (`Size`, `Blockcount`) in `debugfs stat` of
# PATH in IMAGE: stat_of IMAGE PATH FIELD.
stat_of() {
  debugfs -R "stat $2" "$1" 2> /dev/null | sed -n "s/.*$3: \([0-9]*\).*/\1/p" | head -1
}

# Prints the reference count in the header of the attribute block BLOCK.
reference_count() {
  dd if="$1" bs=4096 skip="$2" count=1 status=none | od -An -tu4 -j4 -N4 | tr -d ' '
}

build() {
  local image=$1
  local uuid=$2
  local work
  local index

  work=$(mktemp -d) || exit 1
  trap "rm -rf '$work'" EXIT

  mkdir -p "$work/root/htree" "$work/root/xattr" "$work/root/tail"
  for index in $(seq 0 399); do
    : > "$work/root/htree/$(entry_name "$index")"
  done

  for index in 0 1 2 3 4 5 6 7 8 9; do
    printf 'plain %s\n' "$index" > "$work/root/xattr/plain$index"
  done

  for name in grow-warm grow-cold gap-warm gap-cold; do
    printf 'Tail of a short file.\n' > "$work/root/tail/$name"
  done

  printf 'Hello from the disk.\n' > "$work/root/tail/edge-cold"

  for name in pair-a pair-b twin-a twin-b trio-a trio-b trio-c; do
    printf '%s\n' "$name" > "$work/root/xattr/$name"
  done

  head -c 12288 /dev/zero | tr '\000' x > "$work/root/xattr/trunc-x"

  if ! python3 -I - "$work/root/xattr" << 'PY'
import os, sys
directory = sys.argv[1]
for name in sorted(os.listdir(directory)):
    path = os.path.join(directory, name)
    os.setxattr(path, 'user.tag', b'the same value on every file')
    os.setxattr(path, 'user.number', name.encode())
PY
  then
    echo "compat gate: the file system under $work does not keep user.* attributes (setxattr failed); set TMPDIR to one that does" >&2
    exit 1
  fi

  rm -f "$image"
  E2FSPROGS_FAKE_TIME=0 mke2fs -q -t ext2 -b 4096 -I 128 -O none,filetype,sparse_super,dir_index,ext_attr -U "$uuid" \
    -E root_owner=0:0,hash_seed="$HASH_SEED" -d "$work/root" -F "$image" 16M 2> /dev/null || exit 1

  # -D rebuilds every directory of more than one block with an index. It
  # returns 1 when it changed the file system.
  e2fsck -fyD "$image" > /dev/null 2>&1
  case $? in 0 | 1) ;; *) echo "compat gate: e2fsck -fyD $image failed" >&2; exit 1 ;; esac

  if ! debugfs -R 'stat /htree' "$image" 2> /dev/null | grep -q 'Flags: 0x1000'; then
    echo "compat gate: /htree in $image has no htree index (flag 0x1000)" >&2
    exit 1
  fi

  # The last block of each file of /tail holds 0xAA past the text, which
  # mke2fs zeroes: the bytes past the text (22, 21 for edge-cold) are set
  # with dd, outside the file, so e2fsck still passes.
  local block
  local text

  for name in grow-warm grow-cold gap-warm gap-cold edge-cold; do
    block=$(debugfs -R "blocks /tail/$name" "$image" 2> /dev/null | tr -d ' ')
    text=$(stat -c %s "$work/root/tail/$name")

    if [ -z "$block" ]; then
      echo "compat gate: /tail/$name in $image has no block" >&2
      exit 1
    fi

    head -c $((4096 - text)) /dev/zero | tr '\000' '\252' | dd of="$image" bs=1 seek=$((block * 4096 + text)) conv=notrunc status=none

    if [ "$(dd if="$image" bs=1 skip=$((block * 4096 + 4095)) count=1 status=none | od -An -tx1 | tr -d ' ')" != aa ]; then
      echo "compat gate: the last byte of the block of /tail/$name in $image is not 0xAA" >&2
      exit 1
    fi
  done

  local pair_a pair_b twin_a twin_b trio_a trio_b trio_c

  pair_a=$(acl_of "$image" /xattr/pair-a)
  pair_b=$(acl_of "$image" /xattr/pair-b)
  twin_a=$(acl_of "$image" /xattr/twin-a)
  twin_b=$(acl_of "$image" /xattr/twin-b)
  trio_a=$(acl_of "$image" /xattr/trio-a)
  trio_b=$(acl_of "$image" /xattr/trio-b)
  trio_c=$(acl_of "$image" /xattr/trio-c)

  if [ -z "$pair_a" ] || [ -z "$pair_b" ] || [ -z "$twin_a" ] || [ -z "$twin_b" ] || [ "$pair_a" = "$pair_b" ] \
    || [ -z "$trio_a" ] || [ -z "$trio_b" ] || [ -z "$trio_c" ] || [ "$trio_a" = "$trio_b" ] || [ "$trio_b" = "$trio_c" ]; then
    echo "compat gate: the files of /xattr in $image have no attribute block of their own" >&2
    exit 1
  fi

  # `trunc-x` holds three data blocks and its attribute block.
  if [ "$(stat_of "$image" /xattr/trunc-x Size)" != 12288 ] || [ "$(stat_of "$image" /xattr/trunc-x Blockcount)" != 32 ]; then
    echo "compat gate: /xattr/trunc-x in $image is not 12288 bytes in 32 sectors" >&2
    exit 1
  fi

  # Share: the second file of each pair names the first one's block, its own
  # block is freed, and the reference count (byte 4 of the block) is the
  # number of files.
  cat > "$work/share.cmd" << EOF
sif /xattr/pair-b file_acl $pair_a
sif /xattr/twin-b file_acl $twin_a
sif /xattr/trio-b file_acl $trio_a
sif /xattr/trio-c file_acl $trio_a
freeb $pair_b
freeb $twin_b
freeb $trio_b
freeb $trio_c
zap_block -o 4 -l 1 -p 2 $pair_a
zap_block -o 4 -l 1 -p 2 $twin_a
zap_block -o 4 -l 1 -p 3 $trio_a
EOF
  debugfs -w -f "$work/share.cmd" "$image" > /dev/null 2>&1

  # debugfs frees the two blocks in the bitmap but not in the counts.
  e2fsck -fy "$image" > "$work/counts.log" 2>&1
  case $? in 0 | 1) ;; *) echo "compat gate: e2fsck -fy $image failed" >&2; cat "$work/counts.log" >&2; exit 1 ;; esac

  if [ "$(grep -c 'Fix' "$work/counts.log")" -ne "$(grep -c 'count wrong' "$work/counts.log")" ]; then
    echo "compat gate: e2fsck -fy fixed more than free counts in $image" >&2
    cat "$work/counts.log" >&2
    exit 1
  fi

  if ! e2fsck -fn "$image" > "$work/before.log" 2>&1; then
    echo "compat gate: $image does not pass e2fsck -fn before the boot" >&2
    cat "$work/before.log" >&2
    exit 1
  fi

  if [ "$(acl_of "$image" /xattr/pair-b)" != "$pair_a" ] || [ "$(acl_of "$image" /xattr/twin-b)" != "$twin_a" ] \
    || [ "$(acl_of "$image" /xattr/trio-b)" != "$trio_a" ] || [ "$(acl_of "$image" /xattr/trio-c)" != "$trio_a" ] \
    || [ "$(reference_count "$image" "$pair_a")" != 2 ] || [ "$(reference_count "$image" "$twin_a")" != 2 ] \
    || [ "$(reference_count "$image" "$trio_a")" != 3 ]; then
    echo "compat gate: the attribute blocks of $image are not shared" >&2
    exit 1
  fi

  printf 'pair %s\ntwin %s\ntrio %s\n' "$pair_a" "$twin_a" "$trio_a" > "$image.state"
  echo "compat gate: $image built, /htree indexed, pair-a and pair-b share block $pair_a, twin-a and twin-b share block $twin_a, trio-a, trio-b and trio-c share block $trio_a"
}

# Waits until SERIAL has at least $2 lines that match $1.
wait_for_count() {
  local pattern=$1
  local wanted=$2
  local deadline=$((SECONDS + timeout_seconds))
  local count

  while true; do
    count=$(grep -c -- "$pattern" "$serial_log" 2> /dev/null) || count=0

    if [ "$count" -ge "$wanted" ]; then
      return 0
    fi

    if [ "$SECONDS" -ge "$deadline" ]; then
      echo "compat gate: fewer than $wanted lines matching '$pattern' in $serial_log after ${timeout_seconds}s" >&2
      return 1
    fi

    sleep 0.2
  done
}

# Prints the monitor commands that type `shutdown` and Enter.
type_shutdown() {
  local word=shutdown
  local index

  for ((index = 0; index < ${#word}; index++)); do
    echo "sendkey ${word:index:1}"
    sleep 0.05
  done

  echo "sendkey ret"
}

# Feeds the monitor: `shutdown` once the prompt is up. It never sends `quit`:
# QEMU has to end on its own.
send_monitor_commands() {
  wait_for_count '^> ' 1 || return 0
  type_shutdown
  wait_for_count 'power: shutting down' 1 || return 0
  sleep 5
}

boot() {
  serial_log=$1
  timeout_seconds=$2
  shift 2
  [ "${1:-}" = "--" ] || usage
  shift

  local codes

  rm -f "$serial_log"

  send_monitor_commands | timeout $((timeout_seconds * 4)) "$@" -monitor stdio > /dev/null
  codes=("${PIPESTATUS[@]}")

  if ! grep -q 'power: shutting down' "$serial_log"; then
    echo "compat gate: no 'power: shutting down' in $serial_log" >&2
    exit 1
  fi

  if [ "${codes[1]}" -ne 0 ]; then
    echo "compat gate: QEMU did not power off by itself (exit status ${codes[1]}, 124 is the timeout)" >&2
    exit 1
  fi
}

# Prints the names of the records of DIRECTORY in IMAGE, sorted, without `.`,
# `..` and the records of removed names.
names() {
  debugfs -R "ls -p $2" "$1" 2> /dev/null \
    | awk -F/ '$2 ~ /^[0-9]+$/ && $2 != 0 && $6 != "." && $6 != ".." { print $6 }' | LC_ALL=C sort
}

# expect WHAT ACTUAL WANTED: exits 1 unless the two strings are equal.
expect() {
  if [ "$2" != "$3" ]; then
    echo "compat gate: $1 in $image differs from what disktest compat leaves" >&2
    diff <(printf '%s\n' "$2") <(printf '%s\n' "$3") | head -20 >&2
    exit 1
  fi
}

check() {
  image=$1

  local work
  local line
  local state
  local pair
  local twin
  local trio

  if ! e2fsck -fn "$image" > /dev/null 2>&1; then
    echo "compat gate: e2fsck -fn $image failed" >&2
    e2fsck -fn "$image" >&2
    exit 1
  fi

  state=$(dumpe2fs -h "$image" 2> /dev/null | sed -n 's/^Filesystem state: *//p')

  if [ "$state" != clean ]; then
    echo "compat gate: the superblock of $image says '$state', not 'clean', after shutdown" >&2
    exit 1
  fi

  # The superblock's counts, which e2fsck does not check, equal the groups'.
  if ! dumpe2fs "$image" 2> /dev/null | python3 -I -c '
import re, sys
text = sys.stdin.read()
blocks = int(re.search(r"^Free blocks:\s+(\d+)", text, re.M).group(1))
inodes = int(re.search(r"^Free inodes:\s+(\d+)", text, re.M).group(1))
groups = re.findall(r"(\d+) free blocks, (\d+) free inodes", text)
sys.exit(0 if (blocks, inodes) == (sum(int(g[0]) for g in groups), sum(int(g[1]) for g in groups)) else 1)'; then
    echo "compat gate: the free counts of the superblock of $image differ from the sum of its groups" >&2
    exit 1
  fi

  work=$(mktemp -d) || exit 1
  trap "rm -rf '$work'" EXIT

  for index in $(seq 0 399); do
    [ $((index % 7)) -ne 0 ] && entry_name "$index" && echo
  done > "$work/htree.wanted"

  for index in $(seq 0 199); do
    fresh_name "$index"
    echo
  done >> "$work/htree.wanted"

  LC_ALL=C sort -o "$work/htree.wanted" "$work/htree.wanted"
  expect "the names of /htree" "$(names "$image" /htree)" "$(cat "$work/htree.wanted")"
  expect "the names of /xattr" "$(names "$image" /xattr)" "$(printf 'pair-b\nplain1\nplain3\nplain5\nplain7\nplain9\ntrio-c\ntrunc-x')"

  # The files of /tail: the text, then zeros where the last block held 0xAA,
  # and the bytes the program wrote.
  for name in grow-warm grow-cold gap-warm gap-cold edge-cold; do
    debugfs -R "cat /tail/$name" "$image" > "$work/tail.$name" 2> /dev/null

    case $name in
    grow-*) python3 -I -c 'import sys; sys.stdout.buffer.write(b"Tail of a short file.\n" + bytes(8192 - 22))' > "$work/tail.$name.wanted" ;;
    gap-*) python3 -I -c 'import sys; sys.stdout.buffer.write(b"Tail of a short file.\n" + bytes(6000 - 22) + b"grown")' > "$work/tail.$name.wanted" ;;
    edge-*) python3 -I -c 'import sys; sys.stdout.buffer.write(b"Hello from the disk.\n" + bytes(4096 - 21) + b"edge")' > "$work/tail.$name.wanted" ;;
    esac

    if ! cmp -s "$work/tail.$name" "$work/tail.$name.wanted"; then
      echo "compat gate: /tail/$name in $image differs from the text, zeros and bytes disktest compat left (stale bytes past the old end?)" >&2
      cmp "$work/tail.$name" "$work/tail.$name.wanted" >&2
      exit 1
    fi
  done

  read -r line pair < <(grep '^pair ' "$image.state")
  read -r line twin < <(grep '^twin ' "$image.state")
  read -r line trio < <(grep '^trio ' "$image.state")

  if [ "$(acl_of "$image" /xattr/pair-b)" != "$pair" ]; then
    echo "compat gate: pair-b in $image lost its attribute block $pair" >&2
    exit 1
  fi

  if [ "$(reference_count "$image" "$pair")" != 1 ]; then
    echo "compat gate: the attribute block $pair of $image has not a reference count of 1 after one of its two files was unlinked" >&2
    exit 1
  fi

  if ! debugfs -R "testb $pair" "$image" 2> /dev/null | grep -q 'marked in use'; then
    echo "compat gate: the attribute block $pair of $image is free, pair-b still names it" >&2
    exit 1
  fi

  if [ "$(acl_of "$image" /xattr/trio-c)" != "$trio" ]; then
    echo "compat gate: trio-c in $image lost its attribute block $trio" >&2
    exit 1
  fi

  if [ "$(reference_count "$image" "$trio")" != 1 ]; then
    echo "compat gate: the attribute block $trio of $image has not a reference count of 1 after two of its three files were unlinked" >&2
    exit 1
  fi

  if ! debugfs -R "testb $trio" "$image" 2> /dev/null | grep -q 'marked in use'; then
    echo "compat gate: the attribute block $trio of $image is free, trio-c still names it" >&2
    exit 1
  fi

  if [ "$(stat_of "$image" /xattr/trunc-x Size)" != 0 ] || [ "$(stat_of "$image" /xattr/trunc-x Blockcount)" != 8 ]; then
    echo "compat gate: /xattr/trunc-x in $image is not 0 bytes in 8 sectors (its attribute block) after it was cut to 0" >&2
    exit 1
  fi

  if ! debugfs -R "testb $twin" "$image" 2> /dev/null | grep -q 'not in use'; then
    echo "compat gate: the attribute block $twin of $image is still in use after both files that shared it were unlinked" >&2
    exit 1
  fi

  echo "compat gate: $image passed e2fsck -fn, the superblock is clean, the free counts agree, /htree and /xattr hold what disktest compat left"
}

# Makes IMAGE, a compat image with the UUID `uuid` and a file `/compat`, and
# IMAGE.before, a copy of it.
foreign() {
  local image=$1
  local work

  build "$image" "$2" > /dev/null || exit 1
  work=$(mktemp -d) || exit 1
  printf 'The mark an earlier kernel looked for.\n' > "$work/compat"
  debugfs -w -R "write $work/compat compat" "$image" > /dev/null 2>&1
  rm -rf "$work"

  if ! debugfs -R 'stat /compat' "$image" 2> /dev/null | grep -q 'Type: regular' || ! e2fsck -fn "$image" > /dev/null 2>&1; then
    echo "compat gate: $image has no /compat or does not pass e2fsck -fn before the boot" >&2
    exit 1
  fi

  cp "$image" "$image.before"
  echo "compat gate: $image built with the UUID $2 and a file /compat"
}

# After a boot that must not have written IMAGE (made by `foreign`).
check_foreign() {
  local image=$1
  local state
  local position

  if ! e2fsck -fn "$image" > /dev/null 2>&1; then
    echo "compat gate: e2fsck -fn $image failed" >&2
    exit 1
  fi

  state=$(dumpe2fs -h "$image" 2> /dev/null | sed -n 's/^Filesystem state: *//p')

  if [ "$state" != clean ]; then
    echo "compat gate: the superblock of $image says '$state', not 'clean', after shutdown" >&2
    exit 1
  fi

  # cmp -l counts bytes from 1: superblock byte 48 is byte 1073.
  for position in $(cmp -l "$image.before" "$image" | awk '{ print $1 }'); do
    if [ "$position" -lt 1073 ] || [ "$position" -gt 1078 ]; then
      echo "compat gate: byte $((position - 1)) of $image changed, and it is not one of bytes 48-53 of the superblock: a test wrote a disk that is not the compat image" >&2
      exit 1
    fi
  done

  echo "compat gate: $image, a foreign disk with a file /compat, was mounted and left as it was but for the write time and mount count of its superblock"
}

[ $# -ge 2 ] || usage

case $1 in
build)
  [ $# -eq 3 ] || usage
  build "$2" "$3"
  ;;
boot)
  shift
  boot "$@"
  ;;
check)
  [ $# -eq 2 ] || usage
  check "$2"
  ;;
foreign)
  [ $# -eq 3 ] || usage
  foreign "$2" "$3"
  ;;
check-foreign)
  [ $# -eq 2 ] || usage
  check_foreign "$2"
  ;;
*)
  usage
  ;;
esac
