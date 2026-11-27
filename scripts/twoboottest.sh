#!/usr/bin/env bash
# Boots QEMU twice on the same data disk image (storage S5, decisions D4 and
# D9). The first boot types `disktest persist`, which finds no tree on the
# disk and writes one, and then `shutdown`; the second types `disktest
# persist` again, which now finds the tree, checks every byte and removes it,
# and then `shutdown`. After each boot the disk gate runs on the host:
#
#     after boot 1   e2fsck -fn returns 0, `debugfs` reads back /dir/persist
#                    (and the trees every boot leaves), the superblock is clean
#     after boot 2   e2fsck -fn returns 0, /dir/persist is gone, the
#                    superblock is clean
#
# The role of each boot comes from the disk, not from the script. The image
# is not rebuilt between the boots: the second boot's self-tests start from
# what the first left, which includes a superblock marked clean by the sync
# of `shutdown` (Tests::Writer refuses an image that is not).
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
# key `spc`.
type_word() {
  local word=$1
  local index
  local key

  for ((index = 0; index < ${#word}; index++)); do
    key=${word:index:1}

    if [ "$key" = " " ]; then
      key=spc
    fi

    echo "sendkey $key"
    sleep 0.05
  done

  echo "sendkey ret"
}

# Feeds the monitor of one boot: `disktest persist` once the prompt is up,
# then `shutdown` once the program has printed its line (and the next prompt
# is up). $1 is the line the program must print. It never sends `quit`: QEMU
# has to end on its own.
send_monitor_commands() {
  wait_for_count '^> ' 1 || return 0
  type_word "disktest persist"
  wait_for_count "$1" 1 || return 0
  wait_for_count '^> ' 2 || return 0
  type_word shutdown
  wait_for_count 'power: shutting down' 1 || return 0
  sleep 5
}

# Boots once and checks that the machine powered itself off. $1 is the line
# `disktest persist` must print in this boot.
boot_once() {
  local codes
  local qemu_status

  rm -f "$serial_log"

  set +e
  send_monitor_commands "$1" | timeout $((timeout_seconds * 4)) "${qemu_command[@]}" -monitor stdio >/dev/null
  codes=("${PIPESTATUS[@]}")
  set -e

  qemu_status=${codes[1]}

  if ! grep -q -- "$1" "$serial_log"; then
    echo "twoboottest: no '$1' in $serial_log" >&2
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

boot_once '^disktest: the tree for the next boot is written and synced'
"$gate" check-persist "$image"
"$gate" clean "$image"
mv "$serial_log" "$serial_log.first"

boot_once '^disktest: the tree of the previous boot was on the disk, every byte matched'
"$gate" check "$image"
"$gate" clean "$image"

echo "twoboottest: ok, the second boot found the tree the first wrote, byte for byte, and removed it; e2fsck -fn returned 0 and the superblock was clean after each"
