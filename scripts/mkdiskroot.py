#!/usr/bin/env python3
"""Writes the seeded tree of the data disk (storage S4, decision D2).

Usage: mkdiskroot.py DIRECTORY

DIRECTORY is removed and recreated with exactly:

    hello.txt           "Hello from the disk.\\n"
    dir/sub/note.txt    "A note two directories down.\\n"
    big                 61440 bytes (15 blocks: the single indirect block)
    huge                5242880 bytes (1280 blocks: the double indirect block)
    empty               0 bytes

Byte i of `big` and `huge` is (i * 7 + 3) & 255. Every file is mode 0644,
every directory 0755, and every time stamp is 0, so `mke2fs -d` copies the
same metadata on every run.
"""

import os
import shutil
import sys

HELLO = b"Hello from the disk.\n"
NOTE = b"A note two directories down.\n"
BIG_SIZE = 61440
HUGE_SIZE = 5242880


def pattern(size):
    """The bytes (i * 7 + 3) & 255 for i in 0..size."""
    period = bytes((i * 7 + 3) & 255 for i in range(256))
    whole, rest = divmod(size, 256)
    return period * whole + period[:rest]


def write(path, data):
    with open(path, "wb") as handle:
        handle.write(data)
    os.chmod(path, 0o644)


def main():
    if len(sys.argv) != 2:
        sys.exit("usage: mkdiskroot.py DIRECTORY")

    root = sys.argv[1]
    shutil.rmtree(root, ignore_errors=True)
    os.makedirs(os.path.join(root, "dir", "sub"))

    write(os.path.join(root, "hello.txt"), HELLO)
    write(os.path.join(root, "dir", "sub", "note.txt"), NOTE)
    write(os.path.join(root, "big"), pattern(BIG_SIZE))
    write(os.path.join(root, "huge"), pattern(HUGE_SIZE))
    write(os.path.join(root, "empty"), b"")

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
