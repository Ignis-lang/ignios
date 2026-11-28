#!/usr/bin/env python3
"""Writes the seeded tree of the data disk (storage S4, decision D2).

Usage: mkdiskroot.py DIRECTORY PROGRAM...

DIRECTORY is removed and recreated with exactly:

    hello, fstest       built user programs (storage S6), each a byte for byte
                        copy of the ELF file named on the command line, mode
                        0755: `hello` (3 segments) and `fstest` (26 KB, a
                        bss of 6 pages)
    hello.txt           "Hello from the disk.\\n"
    dir/sub/note.txt    "A note two directories down.\\n"
    big                 61440 bytes (15 blocks: the single indirect block)
    huge                5242880 bytes (1280 blocks: the double indirect block)
    empty               0 bytes
    vast                104857600 bytes (100 MiB), sparse: holes everywhere
                        but 100 bytes at 67108864 and 300 bytes at the end

Byte i of `big` and `huge` is (i * 7 + 3) & 255. The 100 bytes of `vast` at
offset 67108864 (the first byte past the 64 MiB the kernel writes) are
(i * 5 + 1) & 255 for i in 0..100, the last 300 bytes (from offset
104857300) are (i * 7 + 3) & 255 for i in 0..300, and `mke2fs -d` keeps the
holes, so the file takes 5 blocks (the double indirect block, two single
indirect blocks and two data blocks). Every file is mode 0644,
every directory 0755 (the programs 0755 too), and every time stamp is 0, so
`mke2fs -d` copies the same metadata on every run.

Each PROGRAM is a path `.../NAME.elf`; the file in DIRECTORY is `NAME`.
"""

import os
import shutil
import sys

HELLO = b"Hello from the disk.\n"
NOTE = b"A note two directories down.\n"
BIG_SIZE = 61440
HUGE_SIZE = 5242880
VAST_SIZE = 104857600
VAST_MIDDLE = 67108864
VAST_MIDDLE_BYTES = 100
VAST_TAIL_BYTES = 300


def pattern(size):
    """The bytes (i * 7 + 3) & 255 for i in 0..size."""
    period = bytes((i * 7 + 3) & 255 for i in range(256))
    whole, rest = divmod(size, 256)
    return period * whole + period[:rest]


def write_vast(path):
    """A sparse file: `seek` leaves the holes, which `mke2fs -d` keeps."""
    middle = bytes((i * 5 + 1) & 255 for i in range(VAST_MIDDLE_BYTES))
    tail = pattern(VAST_TAIL_BYTES)
    with open(path, "wb") as handle:
        handle.seek(VAST_MIDDLE)
        handle.write(middle)
        handle.seek(VAST_SIZE - VAST_TAIL_BYTES)
        handle.write(tail)
    os.chmod(path, 0o644)


def write(path, data):
    with open(path, "wb") as handle:
        handle.write(data)
    os.chmod(path, 0o644)


def copy_program(path, root):
    """Copies the ELF file `path` to `root/NAME` for `NAME.elf`."""
    name = os.path.basename(path)

    if not name.endswith(".elf"):
        sys.exit("mkdiskroot.py: %s is not NAME.elf" % path)

    target = os.path.join(root, name[: -len(".elf")])
    shutil.copyfile(path, target)
    os.chmod(target, 0o755)


def main():
    if len(sys.argv) < 2:
        sys.exit("usage: mkdiskroot.py DIRECTORY PROGRAM...")

    root = sys.argv[1]
    shutil.rmtree(root, ignore_errors=True)
    os.makedirs(os.path.join(root, "dir", "sub"))

    write(os.path.join(root, "hello.txt"), HELLO)
    write(os.path.join(root, "dir", "sub", "note.txt"), NOTE)
    write(os.path.join(root, "big"), pattern(BIG_SIZE))
    write(os.path.join(root, "huge"), pattern(HUGE_SIZE))
    write(os.path.join(root, "empty"), b"")
    write_vast(os.path.join(root, "vast"))

    for program in sys.argv[2:]:
        copy_program(program, root)

    # Children first, so setting a directory's times is not undone by a
    # later write inside it.
    for directory, subdirectories, files in os.walk(root, topdown=False):
        for name in files:
            os.utime(os.path.join(directory, name), (0, 0))
        for name in subdirectories:
            path = os.path.join(directory, name)
            os.chmod(path, 0o755)
            os.utime(path, (0, 0))
    os.chmod(root, 0o755)
    os.utime(root, (0, 0))


if __name__ == "__main__":
    main()
