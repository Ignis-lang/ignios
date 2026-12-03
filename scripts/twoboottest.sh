#!/usr/bin/env bash
# Boots QEMU twice on the same data disk image (storage S5, decisions D4 and
# D9). The first boot types `disktest persist`, which finds no tree on the
# disk and writes one, then copies a program with the shell (`cat /bin/hello >
# /disk/dir/copied`, storage S6) and types `shutdown`; the second runs the
# copy (`/disk/dir/copied one two`), removes it, types `disktest persist`
# again, which now finds the tree, checks every byte and removes it, and then
# `shutdown`. After each boot the disk gate runs on the host:
#
#     after boot 1   e2fsck -fn returns 0, `debugfs` reads back /dir/persist
#                    and /dir/copied, equal to the built hello ELF (and the
#                    trees every boot leaves), the superblock is clean
#     after boot 2   e2fsck -fn returns 0, /dir/persist and /dir/copied are
#                    gone, the superblock is clean
#
# The first boot also types `mmtest shared persist /disk/dir/mapkept`, which
# stores through a writable shared mapping of a new file and ends without a
# `sync` or an `munmap`; the sync of its `shutdown` must write the stores, so
# the second boot's `mmtest shared persist` (the same line) finds the bytes
# and removes the file, and the gate finds `/dir/mapkept` after the first boot
# and not after the second (storage S6).
#
# The role of each boot comes from the disk, not from the script. The image
# is not rebuilt between the boots: the second boot's self-tests start from
# what the first left, which includes a superblock marked clean by the sync
# of `shutdown` (Tests::Writer refuses an image that is not).
#
# On the extent image of `make extenttwobootest` (the environment variable
# DISK_FORMAT is `extent`, which the disk gate reads too) the same two boots
# run on inodes with extent trees and, after each one, `scripts/extentgate.sh
# check` also requires the features, the trees and the files the image was
# built with and the extents of `/dir/ext` (the files the self-tests leave).
# The second boot of the self-tests starts from what the first left: it reads
# back `/dir/ext` and `/dir/kept` from the disk, panics on a differing byte,
# removes them and writes them again.
#
# On the journaled image of `make journaltwobootest` (the environment variable
# JOURNAL_CHECK is set) the kernel writes transactions, and after each boot
# `scripts/journalgate.sh rwcheck` also requires the journal to be empty, with
# `RECOVER` clear: the shutdown's last commit was checkpointed. The second
# boot starts from an image whose journal is empty and reads back what the first
# boot wrote through it.
#
# Usage: scripts/twoboottest.sh <serial-log> <timeout-seconds> <data-image> -- <qemu command...>
#
# The QEMU command must log COM1 to <serial-log>, must not claim stdio (this
# script attaches the monitor there) and must not pass -no-reboot. The log of
# the first boot is kept as <serial-log>.first. Every wait has
# <timeout-seconds>; each QEMU gets four times that.

# Exit on any error, unset variable or failed pipeline stage.
set -euo pipefail

if [ "$#" -lt 5 ] || [ "$4" != "--" ]; then
  echo "usage: $0 <serial-log> <timeout-seconds> <data-image> -- <qemu command...>" >&2
  exit 2
fi

serial_log=$1
timeout_seconds=$2
image=$3
shift 4

gate=$(dirname "$0")/diskgate.sh
extent_gate=$(dirname "$0")/extentgate.sh
journal_gate=$(dirname "$0")/journalgate.sh
elfs=${ELF_DIR:-$(dirname "$0")/../build/user}

# The checks of the extent image, after a boot, when there is one.
check_extents() {
  if [ "${DISK_FORMAT:-indirect}" = extent ]; then
    "$extent_gate" check "$image" "$elfs"
  fi
}

# The check of the journaled image, after a boot, when there is one.
check_journal() {
  if [ -n "${JOURNAL_CHECK:-}" ]; then
    "$journal_gate" rwcheck "$image"
  fi
}

# Waits until <serial-log> has at least $2 lines that match $1.
wait_for_count() {
  local pattern=$1
  local wanted=$2
  local deadline=$((SECONDS + timeout_seconds))
  local count

  while true; do
    count=$(grep -c -- "$pattern" "$serial_log" 2>/dev/null) || count=0

    if [ "$count" -ge "$wanted" ]; then
      return 0
    fi

    if [ "$SECONDS" -ge "$deadline" ]; then
      echo "twoboottest: fewer than $wanted lines matching '$pattern' after ${timeout_seconds}s" >&2
      return 1
    fi

    sleep 0.2
  done
}

# Prints the monitor commands that type `word` and Enter. A space is the
# key `spc`, `/` is `slash` and `>` is shift and `.`.
type_word() {
  local word=$1
  local index
  local key

  for ((index = 0; index < ${#word}; index++)); do
    key=${word:index:1}

    case "$key" in
      " ") key=spc ;;
      "/") key=slash ;;
      ">") key=shift-dot ;;
    esac

    echo "sendkey $key"
    sleep 0.05
  done

  echo "sendkey ret"
}

# Types $2 once the shell has printed its $1th prompt (the prompt of the
# line before it is the one to wait for).
type_after() {
  wait_for_count '^> ' "$1" || return 1
  type_word "$2"
}

# Feeds the monitor of one boot, $1 being `first` or `second`. The first types
# `disktest persist` once the prompt is up, copies the program, and the second
# runs the copy, removes it and types `disktest persist`; both then type
# `shutdown`. $2 is the line `disktest persist` must print. It never sends
# `quit`: QEMU has to end on its own.
send_monitor_commands() {
  if [ "$1" = first ]; then
    type_after 1 "disktest persist" || return 0
    wait_for_count "$2" 1 || return 0
    type_after 2 "mmtest shared persist /disk/dir/mapkept" || return 0
    wait_for_count '^mmtest: the stores through the mapping are made, not synced' 1 || return 0
    type_after 3 "cat /bin/hello > /disk/dir/copied" || return 0
    type_after 4 shutdown || return 0
  else
    type_after 1 "/disk/dir/copied one two" || return 0
    type_after 2 "rm /disk/dir/copied" || return 0
    type_after 3 "disktest persist" || return 0
    wait_for_count "$2" 1 || return 0
    type_after 4 "mmtest shared persist /disk/dir/mapkept" || return 0
    wait_for_count '^mmtest: the stores through the mapping of the previous boot were on the disk' 1 || return 0
    type_after 5 shutdown || return 0
  fi

  wait_for_count 'power: shutting down' 1 || return 0
  sleep 5
}

# Boots once and checks that the machine powered itself off. $1 is `first` or
# `second`, $2 the line `disktest persist` must print in this boot.
boot_once() {
  local codes
  local qemu_status

  rm -f "$serial_log"

  set +e
  send_monitor_commands "$1" "$2" | timeout $((timeout_seconds * 4)) "${qemu_command[@]}" -monitor stdio >/dev/null
  codes=("${PIPESTATUS[@]}")
  set -e

  qemu_status=${codes[1]}

  if ! grep -q -- "$2" "$serial_log"; then
    echo "twoboottest: no '$2' in $serial_log" >&2
    exit 1
  fi

  if ! grep -q 'power: shutting down' "$serial_log"; then
    echo "twoboottest: no 'power: shutting down' in $serial_log" >&2
    exit 1
  fi

  if [ "$(grep -c 'IgniOS booting' "$serial_log")" -ne 1 ]; then
    echo "twoboottest: the machine booted more than once in this run" >&2
    exit 1
  fi

  if [ "$qemu_status" -ne 0 ]; then
    echo "twoboottest: QEMU did not power off by itself (exit status $qemu_status, 124 is the timeout)" >&2
    exit 1
  fi
}

qemu_command=("$@")

boot_once first '^disktest: the tree for the next boot is written and synced'
"$gate" check-persist "$image"
"$gate" clean "$image"
check_extents
check_journal
mv "$serial_log" "$serial_log.first"

boot_once second '^disktest: the tree of the previous boot was on the disk, every byte matched'

# The shell of the second boot ran the program the first boot copied: its
# lines and an exit status 0 come after its argv line.
after_run=$(tr -d '\r' < "$serial_log" | sed -n '/^argv: \/disk\/dir\/copied one two$/,$p')

if ! printf '%s\n' "$after_run" | grep -q '^goodbye from user mode$' \
  || ! printf '%s\n' "$after_run" | grep -q '^process [0-9]* exited with status 0$'; then
  echo "twoboottest: the copy of hello did not run to its end with status 0 in the second boot" >&2
  exit 1
fi

"$gate" check "$image"
"$gate" clean "$image"
check_extents
check_journal

echo "twoboottest: ok, the second boot found the tree the first wrote, byte for byte, and removed it, and ran the program the first boot copied with the shell; e2fsck -fn returned 0 and the superblock was clean after each"
