#!/usr/bin/env bash
# Boots QEMU headless, waits for the console prompt on COM1, types a fixed
# shell session through the QEMU monitor and checks that the serial log shows
# what `cat`, `ls`, `touch`, `mkdir` and the shell's pipes and redirections
# must print, their errors included, and that the ext2 disk mounted at
# `/disk` lists and reads its seeded files and takes a file created with a
# redirection, a directory and a `sync`, and that the programs `/disk/hello`
# and `/disk/fstest` and a copy of `/bin/hello` made with `cat` and a
# redirection run as `/bin/hello` does (arguments, a pipeline, a redirection)
# and fail as a program in `/bin` or `/` does when the file is not a program.
# The copy `/disk/copy` stays on the disk for the gate (`diskgate.sh
# check-copy`).
#
# Usage: scripts/shelltest.sh <serial-log> <timeout-seconds> -- <qemu command...>
#
# The QEMU command must log COM1 to <serial-log> and must not claim stdio:
# this script attaches the monitor there. Each command is typed key by key
# with the monitor `sendkey` command, then the script waits for the next
# prompt before it types the following one, so a command never runs into the
# output of the one before.

# Exit on any error, unset variable or failed pipeline stage.
set -euo pipefail

if [ "$#" -lt 4 ] || [ "$3" != "--" ]; then
  echo "usage: $0 <serial-log> <timeout-seconds> -- <qemu command...>" >&2
  exit 2
fi

serial_log=$1
timeout_seconds=$2
shift 3

# The session runs in /bin/sh, which the kernel starts after the boot: a
# word without a slash is a program in /bin, `cd` and `exit` are built in.
# The last entries end the shell with Ctrl+D, run `pwd`, `lspci` and `disks` in the
# kernel terminal that takes over, start a second shell from it and end that one
# with `exit 3`. An entry with `;` types more lines after the command,
# for a program that reads the keyboard: each part is typed and followed by
# Enter, and `^D` is Ctrl+D (the end of input). `|`, `<` and `>` are typed
# with Shift, as pipes and redirections of the shell.
commands=(
  "cat /etc/motd"
  "ls /"
  "ls /bin"
  "mkdir /tmp"
  "mkdir /tmp"
  "touch /tmp/a /tmp/b"
  "ls /tmp"
  "cat /tmp/a"
  "cat /nope /etc/motd"
  "cat /etc"
  "ls /nope"
  "touch /nope/a"
  "mkdir /etc/motd/x"
  "mkdir"
  "ls /dev"
  "ls /etc/motd"
  "rm /tmp/a"
  "ls /tmp"
  "rm /tmp"
  "rmdir /tmp"
  "rm /tmp/b"
  "rmdir /tmp"
  "ls /"
  "pwd"
  "ls /bin | cat"
  "cat < /etc/motd"
  "cat /etc/motd > /out"
  "cat /out"
  "cat /etc/motd >> /out"
  "cat /out"
  "cat < /etc/motd | cat | cat > /out2"
  "cat /out2"
  "cat < /nope"
  "| cat"
  "cat |"
  "cat >"
  "nope | cat"
  "cd / | cat"
  "rm /out /out2"
  "ls /"
  "ls /disk"
  "cat /disk/hello.txt"
  "cat /disk/dir/sub/note.txt"
  "cat /etc/motd > /disk/note"
  "ls /disk"
  "cat /disk/note"
  "cat /etc/motd >> /disk/note"
  "cat /disk/note"
  "mkdir /disk/made"
  "touch /disk/made/a"
  "ls /disk/made"
  "rmdir /disk/made"
  "rm /disk/made/a"
  "rmdir /disk/made"
  "sync"
  "rm /disk/note"
  "ls /disk"
  "hello one two"
  "/disk/hello one two"
  "/disk/hello one two | cat"
  "/disk/hello one two > /out"
  "cat /out"
  "rm /out"
  "/disk/hello one two > /disk/out"
  "cat /disk/out"
  "rm /disk/out"
  "/disk/fstest selfkill"
  "cat /bin/hello > /disk/copy"
  "/disk/copy one two"
  "ls /disk"
  "sync"
  "/disk/hello.txt"
  "/etc/motd"
  "/disk/dir"
  "/bin"
  "/disk/nope"
  "/nope"
  "threadtest"
  "cat;hello from the keyboard;^D"
  "cat;^D"
  "cd /etc"
  "pwd"
  "cat motd"
  "cd /etc/motd"
  "cd"
  "pwd"
  "nope"
  "/bin/nope"
  "^D"
  "pwd"
  "lspci"
  "disks"
  "sh"
  "mkdir /m"
  "touch /m/x /m/y"
  "rm /m/x /m/nope /m/y"
  "rmdir /m"
  "exit 3"
)

# What the serial log must show after the keyboard line. A line that starts
# with `> ` is the echo of a command and opens its block; the lines after it,
# up to the next prompt, are what the command printed. Each block must match
# exactly, line for line, as regular expressions, after the ELF loader's
# report (`elf: ...`) is dropped. `S` stands for the line the kernel prints
# when a program ends. `PCI` stands for the PCI lines of the boot log
# (`lspci` prints the same ones). `DISKS` stands for the virtio-blk lines of
# the boot log, each followed by `, interrupts N` (`disks` prints them with the
# interrupt count, which varies). Directories list in creation order: `/dev`
# comes after the initramfs, whose members tar wrote sorted by name, and
# `/disk` after `/dev`; `/disk` lists its records in the image's order.
expected='> cat /etc/motd
Welcome to IgniOS\.
S0
> ls /
bin
etc
dev
disk
S0
> ls /bin
cat
disktest
fstest
hello
ls
mkdir
mmtest
nativetest
pwd
reboot
rm
rmdir
sh
shutdown
stress
sync
threadtest
touch
S0
> mkdir /tmp
S0
> mkdir /tmp
mkdir: cannot create directory '"'"'/tmp'"'"': File exists
S1
> touch /tmp/a /tmp/b
S0
> ls /tmp
a
b
S0
> cat /tmp/a
S0
> cat /nope /etc/motd
cat: /nope: No such file or directory
Welcome to IgniOS\.
S1
> cat /etc
cat: /etc: Is a directory
S1
> ls /nope
ls: cannot access '"'"'/nope'"'"': No such file or directory
S2
> touch /nope/a
touch: cannot touch '"'"'/nope/a'"'"': No such file or directory
S1
> mkdir /etc/motd/x
mkdir: cannot create directory '"'"'/etc/motd/x'"'"': Not a directory
S1
> mkdir
mkdir: missing operand
S1
> ls /dev
console
S0
> ls /etc/motd
/etc/motd
S0
> rm /tmp/a
S0
> ls /tmp
b
S0
> rm /tmp
rm: cannot remove '"'"'/tmp'"'"': Is a directory
S1
> rmdir /tmp
rmdir: failed to remove '"'"'/tmp'"'"': Directory not empty
S1
> rm /tmp/b
S0
> rmdir /tmp
S0
> ls /
bin
etc
dev
disk
S0
> pwd
/
S0
> ls /bin | cat
cat
disktest
fstest
hello
ls
mkdir
mmtest
nativetest
pwd
reboot
rm
rmdir
sh
shutdown
stress
sync
threadtest
touch
S0
S0
> cat < /etc/motd
Welcome to IgniOS\.
S0
> cat /etc/motd > /out
S0
> cat /out
Welcome to IgniOS\.
S0
> cat /etc/motd >> /out
S0
> cat /out
Welcome to IgniOS\.
Welcome to IgniOS\.
S0
> cat < /etc/motd | cat | cat > /out2
S0
S0
S0
> cat /out2
Welcome to IgniOS\.
S0
> cat < /nope
sh: /nope: No such file or directory
> | cat
sh: syntax error near unexpected token '"'"'\|'"'"'
> cat |
sh: syntax error near unexpected token '"'"'newline'"'"'
> cat >
sh: syntax error near unexpected token '"'"'newline'"'"'
> nope | cat
sh: nope: command not found
> cd / | cat
sh: cd: only allowed as a whole line
> rm /out /out2
S0
> ls /
bin
etc
dev
disk
S0
> ls /disk
lost\+found
big
dir
empty
fstest
hello
hello\.txt
huge
vast
S0
> cat /disk/hello.txt
Hello from the disk\.
S0
> cat /disk/dir/sub/note.txt
A note two directories down\.
S0
> cat /etc/motd > /disk/note
S0
> ls /disk
lost\+found
big
dir
empty
fstest
hello
hello\.txt
huge
vast
note
S0
> cat /disk/note
Welcome to IgniOS\.
S0
> cat /etc/motd >> /disk/note
S0
> cat /disk/note
Welcome to IgniOS\.
Welcome to IgniOS\.
S0
> mkdir /disk/made
S0
> touch /disk/made/a
S0
> ls /disk/made
a
S0
> rmdir /disk/made
rmdir: failed to remove '"'"'/disk/made'"'"': Directory not empty
S1
> rm /disk/made/a
S0
> rmdir /disk/made
S0
> sync
S0
> rm /disk/note
S0
> ls /disk
lost\+found
big
dir
empty
fstest
hello
hello\.txt
huge
vast
S0
> hello one two
argv: hello one two
hello from user mode, pid [0-9]+
data 42, bss 0 then 1
i64 minimum = -9223372036854775808
write\(1, 0x1, 5\) = -13
write\(7, \.\.\.\) = -10
syscall 9999 = -14
sleep\(0\.05 s\) = 0
yield\(\) = 0
goodbye from user mode
S0
> /disk/hello one two
argv: /disk/hello one two
hello from user mode, pid [0-9]+
data 42, bss 0 then 1
i64 minimum = -9223372036854775808
write\(1, 0x1, 5\) = -13
write\(7, \.\.\.\) = -10
syscall 9999 = -14
sleep\(0\.05 s\) = 0
yield\(\) = 0
goodbye from user mode
S0
> /disk/hello one two | cat
argv: /disk/hello one two
hello from user mode, pid [0-9]+
data 42, bss 0 then 1
i64 minimum = -9223372036854775808
write\(1, 0x1, 5\) = -13
write\(7, \.\.\.\) = -10
syscall 9999 = -14
sleep\(0\.05 s\) = 0
yield\(\) = 0
goodbye from user mode
S0
S0
> /disk/hello one two > /out
S0
> cat /out
argv: /disk/hello one two
hello from user mode, pid [0-9]+
data 42, bss 0 then 1
i64 minimum = -9223372036854775808
write\(1, 0x1, 5\) = -13
write\(7, \.\.\.\) = -10
syscall 9999 = -14
sleep\(0\.05 s\) = 0
yield\(\) = 0
goodbye from user mode
S0
> rm /out
S0
> /disk/hello one two > /disk/out
S0
> cat /disk/out
argv: /disk/hello one two
hello from user mode, pid [0-9]+
data 42, bss 0 then 1
i64 minimum = -9223372036854775808
write\(1, 0x1, 5\) = -13
write\(7, \.\.\.\) = -10
syscall 9999 = -14
sleep\(0\.05 s\) = 0
yield\(\) = 0
goodbye from user mode
S0
> rm /disk/out
S0
> /disk/fstest selfkill
process [0-9]+ killed, status 137
> cat /bin/hello > /disk/copy
S0
> /disk/copy one two
argv: /disk/copy one two
hello from user mode, pid [0-9]+
data 42, bss 0 then 1
i64 minimum = -9223372036854775808
write\(1, 0x1, 5\) = -13
write\(7, \.\.\.\) = -10
syscall 9999 = -14
sleep\(0\.05 s\) = 0
yield\(\) = 0
goodbye from user mode
S0
> ls /disk
lost\+found
big
dir
empty
fstest
hello
hello\.txt
huge
vast
copy
S0
> sync
S0
> /disk/hello.txt
sh: /disk/hello\.txt: Invalid argument
> /etc/motd
sh: /etc/motd: Invalid argument
> /disk/dir
sh: /disk/dir: Is a directory
> /bin
sh: /bin: Is a directory
> /disk/nope
sh: /disk/nope: No such file or directory
> /nope
sh: /nope: No such file or directory
> threadtest
threadtest: futex mutex, join, TLS, processors at once and munmap between threads behave as expected
S0
> cat
hello from the keyboard
hello from the keyboard
S0
> cat
S0
> cd /etc
> pwd
/etc
S0
> cat motd
Welcome to IgniOS\.
S0
> cd /etc/motd
sh: cd: /etc/motd: Not a directory
> cd
> pwd
/
S0
> nope
sh: nope: command not found
> /bin/nope
sh: /bin/nope: No such file or directory
> 
S0
shell: /bin/sh ended, the kernel terminal takes over
> pwd
/
S0
> lspci
PCI
> disks
DISKS
> sh
> mkdir /m
S0
> touch /m/x /m/y
S0
> rm /m/x /m/nope /m/y
rm: cannot remove '"'"'/m/nope'"'"': No such file or directory
S1
> rmdir /m
S0
> exit 3
S3'

# Waits until <serial-log> has at least $1 lines that start with the prompt.
wait_for_prompts() {
  local wanted=$1
  local deadline=$((SECONDS + timeout_seconds))
  local count

  while true; do
    count=$(grep -c '^> ' "$serial_log" 2>/dev/null) || count=0

    if [ "$count" -ge "$wanted" ]; then
      return 0
    fi

    if [ "$SECONDS" -ge "$deadline" ]; then
      echo "shelltest: fewer than $wanted prompts in $serial_log after ${timeout_seconds}s" >&2
      return 1
    fi

    sleep 0.2
  done
}

# Prints the monitor `sendkey` names that type one line, then Enter.
keys_for() {
  local line=$1
  local index character

  for ((index = 0; index < ${#line}; index++)); do
    character=${line:index:1}

    case "$character" in
      [a-z0-9]) echo "$character" ;;
      " ") echo spc ;;
      "/") echo slash ;;
      ".") echo dot ;;
      "-") echo minus ;;
      "|") echo shift-backslash ;;
      "<") echo shift-comma ;;
      ">") echo shift-dot ;;
      *) echo "shelltest: no key for '$character'" >&2; exit 2 ;;
    esac
  done

  echo ret
}

# Feeds the monitor: waits for each prompt, types the next command.
send_monitor_commands() {
  local prompts=1
  local command key

  for command in "${commands[@]}"; do
    if ! wait_for_prompts "$prompts"; then
      echo quit
      return 1
    fi

    local first=1
    local part

    IFS=";" read -r -a parts <<< "$command"

    for part in "${parts[@]}"; do
      if [ "$first" -eq 0 ]; then
        sleep 0.5
      fi

      first=0

      if [ "$part" = "^D" ]; then
        echo "sendkey ctrl-d"
        sleep 0.05
        continue
      fi

      for key in $(keys_for "$part"); do
        echo "sendkey $key"
        sleep 0.05
      done
    done

    prompts=$((prompts + 1))
  done

  wait_for_prompts "$prompts" || true
  echo quit
}

rm -f "$serial_log"

send_monitor_commands | "$@" -monitor stdio >/dev/null

EXPECTED="$expected" python3 -I - "$serial_log" <<'PYTHON'
import os
import re
import sys

raw = open(sys.argv[1], "rb").read().decode("utf-8", "replace")
# The last boot line before the terminal starts (the keyboard itself is set
# up earlier, before the other processors join).
marker = "cpu local: self-test ok"
start = raw.find(marker)

if start < 0:
    sys.exit("shelltest: no cpu local line in the serial log")

lines = [line.rstrip("\r") for line in raw[start:].split("\n")[1:]]
boot_pci = [line.rstrip("\r") for line in raw[:start].split("\n")]
boot_disks = [line for line in boot_pci if line.startswith("virtio: blk ") or line == "virtio: no virtio-blk device found"]
boot_pci = [line for line in boot_pci if line.startswith("pci: ") and not line.startswith("pci: self-test")]
lines = [line for line in lines if not line.startswith("elf: ")]


def blocks(source):
    """Splits lines into blocks that each start with a `> ` command line."""
    result = []

    for line in source:
        if line.startswith("> "):
            result.append([line])
        elif result:
            result[-1].append(line)

    return result


def pattern(entry):
    if entry.startswith("> "):
        return re.escape(entry)

    if entry.startswith("S") and entry[1:].isdigit():
        return r"process \d+ exited with status " + entry[1:]

    return entry


expected_lines = []

for entry in os.environ["EXPECTED"].split("\n"):
    if entry == "PCI":
        expected_lines.extend(re.escape(line) for line in boot_pci)
    elif entry == "DISKS":
        expected_lines.extend(re.escape(line) + (r", interrupts \d+" if line.startswith("virtio: blk ") else "") for line in boot_disks)
    else:
        expected_lines.append(entry)

wanted = blocks(expected_lines)
actual = [block for block in blocks(lines) if block != ["> "]]
checked = 0

for index, block in enumerate(wanted):
    if index >= len(actual):
        sys.exit(f"shelltest: no output for {block[0]!r}")

    got = actual[index]

    if got[0] != block[0]:
        sys.exit(f"shelltest: expected the command {block[0]!r}, got {got[0]!r}")

    # The stages of a pipeline end in any order, and the kernel's exit
    # lines may come before or after what the last stage printed, or in the
    # middle of one of its lines (a producer writes a line in pieces, and
    # `cat` copies the pieces): those lines are taken out, with their
    # newline, and compared apart from the rest, which keeps its order.
    if "|" in block[0][2:]:
        end = r"process \d+ exited with status (\d+)\n?"
        want_ends = sorted(entry[1:] for entry in block if entry.startswith("S") and entry[1:].isdigit())
        want_rest = [entry for entry in block if not (entry.startswith("S") and entry[1:].isdigit())]
        body = "\n".join(got[1:])
        got_ends = sorted(re.findall(end, body))
        body = re.sub(end, "", body).rstrip("\n")
        got_rest = [got[0]] + (body.split("\n") if body != "" else [])
        same = got_ends == want_ends
        same = same and len(got_rest) == len(want_rest) and all(re.fullmatch(pattern(want), line) for want, line in zip(want_rest, got_rest))
    else:
        same = len(got) == len(block) and all(re.fullmatch(pattern(want), line) for want, line in zip(block, got))

    if not same:
        print("\n".join(got))
        sys.exit(f"shelltest: {block[0]!r} printed {got[1:]!r}, expected {block[1:]!r}")

    checked += len(block)

print(f"shelltest: ok, {len(wanted)} commands, {checked} lines matched exactly")
PYTHON
