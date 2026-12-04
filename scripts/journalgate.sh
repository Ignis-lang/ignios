#!/usr/bin/env bash
# The journal gate (storage S8: T1 decisions D1, D2, D3 and D10, T2 the images
# and checks of the kernel's own transactions).
#
# Usage: journalgate.sh cases
#        journalgate.sh rwbuild IMAGE UUID HASH-SEED DISKROOT
#        journalgate.sh rwcheck IMAGE
#        journalgate.sh crashstate IMAGE SERIAL-LOG
#        journalgate.sh crashcheck IMAGE CRASHED-IMAGE BEFORE-IMAGE SERIAL-LOG
#        journalgate.sh build CASE IMAGE UUID HASH-SEED DISKROOT
#        journalgate.sh boot SERIAL-LOG TIMEOUT-SECONDS -- QEMU-COMMAND...
#        journalgate.sh check CASE IMAGE SERIAL-LOG
#
# Usage of the crash actions (storage S8, T4):
#        journalgate.sh commitcrashbuild IMAGE UUID HASH-SEED DISKROOT STEP:TAGS:WORKLOAD
#        journalgate.sh commitcrashstate IMAGE SERIAL-LOG STEP:TAGS:WORKLOAD
#        journalgate.sh commitcrashcheck IMAGE CRASHED BEFORE SERIAL-LOG STEP:TAGS:WORKLOAD
#        journalgate.sh killboot SERIAL-LOG SECONDS DELAY -- QEMU-COMMAND...
#        journalgate.sh killoracle IMAGE ORACLE
#        journalgate.sh killcheck IMAGE ORACLE SERIAL-LOG
#
# `commitcrash*` serve `make commitcrashtest` (the commit stopped after STEP,
# 1 to 4 as `Ext2::Journal::armStop` or 5 for the middle of the in-place writes,
# with TAGS tags to a descriptor block and a WORKLOAD of `plain` or `escape`, a
# block that starts with the jbd2 magic) and `kill*` serve `make commitkilltest`
# (QEMU killed DELAY seconds after the workload starts).
#
# `rwbuild` and `rwcheck` serve `make journaltest`, `journaltwobootest` and
# `journalextenttest`; `crashstate` and `crashcheck` serve `make
# commitreplaytest` (see the comments of those functions); `orphancases`, and
# `build` and `check` with one of its cases, serve `make orphantest`, and
# `orphancrashbuild`, `orphancrashstate` and `orphancrashcheck` serve `make
# orphancrashtest`; the rest serves `make replaytest`.
#
# Usage of the orphan actions:
#        journalgate.sh orphancases
#        journalgate.sh orphancrashbuild IMAGE UUID HASH-SEED DISKROOT CASE
#        journalgate.sh orphancrashstate IMAGE SERIAL-LOG CASE
#        journalgate.sh orphancrashcheck IMAGE CRASHED-IMAGE SERIAL-LOG CASE
#
# The orphan cases (storage S8, T3) are images of the same shape whose orphan
# list `debugfs` made, the later orphan first: /huge cut to 8192 bytes with its
# blocks still mapped (links 1) and /big with its name gone, no links and its
# blocks still allocated, as a crash in the middle of a truncation and of an
# unlink leaves them (`e2fsck -fy` finishes them, which is the oracle):
#
#   orphan, orphanext   the list the mount finishes, indirect and with extents:
#                 `e2fsck -fn` 0, an empty journal, /huge its first 8192 bytes,
#                 /big gone, and the free counts, bitmaps and files of what
#                 `e2fsck -fy` makes of a copy of the image before the boot
#   orphanrange, orphanlow, orphanloop, orphanself, orphannext
#                 `s_last_orphan` past the inodes, below the first inode; a loop
#                 of two inodes; an inode that links to itself; a link past the
#                 inodes: the image byte for byte unchanged, a read-only mount
#                 and the reason in the boot log
#   orphanro      a good list on a mount that is read-only anyway (an unknown
#                 read-only-compatible feature): the image unchanged, the list
#                 left alone
#
# `orphancrashbuild` makes the image of a case of `make orphancrashtest`
# (OPERATION:STEP:SKIP, with the prefix `extent:` for the image with extents); the
# kernel stops the commit it names, and the two checks read what the stop leaves
# and what the next mount makes of it.
#
# The kernel replays the jbd2 journal of an image at mount (`Ext2::Journal`,
# kernel/src/ext2/journal.ign). Every case is an image of 64 MiB (4 KiB
# blocks, 128-byte inodes, `has_journal`, the seeded tree of DISKROOT, the file
# /dir/jfile of one block added after `mke2fs` as `make journaltest` adds
# /dir/read-only) made without root and without a loop device, in a state the
# kernel meets after a crash. `build` also keeps IMAGE.before, the image as it
# was before the boot. The payload blocks are 16000 to 16009, which no file
# uses (`build` checks), and the block of /dir/jfile. A block's content is
# `pat(n)`: bytes (n * 37 + i * 7 + 3) & 255.
#
# Built by `debugfs -w` (`journal_open`, `journal_write`, `journal_close`,
# which leave transactions in the journal without replaying them), so the
# format is the one of the host's own tools:
#
#   replay        five committed transactions and an uncommitted one. 1: jfile,
#                 16000, 16001, 16002, 16003. 2: 16000 again (the later copy
#                 wins) and 16004. 3: 16005, whose content starts with the jbd2
#                 magic (the escape flag), and 16006. 4: a revoke of 16002 and
#                 16003 (not written, not even in transaction 1). 5: 16007 and
#                 16002 again (a block written after its revoke is written). 6,
#                 without its commit block: 16008 (not applied). 5 transactions
#                 replayed, 9 blocks written, 2 skipped by the revoke
#   noflag        the first transaction of `replay` with RECOVER cleared in the
#                 ext superblock: the journal superblock's start decides
#   extent        the first transaction of `replay` in an image with the extent
#                 feature, so the journal inode maps its blocks with an extent tree
#   emptyrecover  no transaction, RECOVER set: only the flag is cleared
#
# Built by a script that writes the journal blocks (`debugfs` writes a log from
# the start of the journal only, and its commit block of a transaction that
# has both blocks and a revoke carries the wrong sequence number; the host
# `e2fsck` replays these journals too, which the gate uses as its oracle):
#
#   wrapdesc      the log starts at the last block of the journal: the descriptor
#                 there, its blocks after the wrap to block 1. Four transactions
#                 (sequence 100 to 103), the second a revoke of 16001, the
#                 fourth with a revoke of 16004 and a block 16004 in the same
#                 transaction (revoked: the record covers its own sequence),
#                 and a stale commit block of sequence 99 after them. 4
#                 transactions, 4 blocks written, 2 skipped
#   wrapdata      the log starts three blocks before the end: descriptor, two
#                 blocks, then the third block (with the escape flag) and the
#                 commit block after the wrap; the sequence numbers wrap past
#                 2^32 (FFFFFFFF, 0). 2 transactions, 4 blocks, 0 skipped
#   twodesc, uuidmid, manyrevoke
#                 a transaction with two descriptor blocks; tags without SAME_UUID
#                 after the first one; 40 revoke records, so the table is larger
#                 than its minimum of 16 slots
#   f1desc, f1revoke, f1range
#                 a committed transaction, then a torn one without its commit
#                 block whose descriptor has a UUID past its block, whose revoke
#                 count runs past its block, or whose tag names block 20000: the
#                 log ends there and the first transaction is replayed
#   f2cache       a committed transaction that logs the inode table block the mount
#                 has cached by reading inode 8, with the root inode turned into a
#                 regular file: the mount after the replay must see it (`input/output
#                 error`, no mount), not the cached root directory. The oracle is
#                 `debugfs -R jr` (`e2fsck` would go on and repair the root), whose
#                 only other changes to the superblock are bytes 64-67 and 631
#
# Images the kernel must not touch (byte for byte equal after the boot),
# each a pending journal (the first transaction of `replay`) with one change:
#
#   external, notfile, toosmall, longlog   the journal on another device
#                 (s_journal_dev, no inode); inode 8 a directory; inode 8 with a
#                 size of 100 blocks; s_maxlen 2048 on a file of 1024
#   badmagic, badtype, badblocksize, badfirst, shortlog, badstart
#                 the journal superblock with no magic; type 3; block size
#                 1024; s_first 1024; s_maxlen 512; s_start 2000
#   csumv3, checksum   incompat CSUM_V3 (0x10); compat CHECKSUM (1)
#   descoverrun, revokeoverrun, blockrange
#                 committed transactions with a descriptor whose tag UUID runs
#                 past its block, a revoke block with r_count 5000, a tag for
#                 block 20000 (past the file system)
#
# and the pins of what did not change: `cleanfeature` (a clean journal with an
# incompat feature the kernel does not know: read-only as before, the image
# byte for byte unchanged), `cleanrocompat` (a clean journal the kernel writes,
# on an image with a read-only-compatible feature it does not know: read-only
# with that reason, unchanged), `journaldev` (incompat JOURNAL_DEV: still
# refused) and `nojournal` (an image without has_journal that has RECOVER:
# still refused with the old reason). `clean` (a journal with nothing in it) is
# a journal the kernel writes: a read-write mount that changes nothing but the
# superblock fields of the mount and the journal's blocks.
#
# `boot` runs QEMU (the command must send COM1 to SERIAL-LOG and must not
# claim stdio) until the self-tests that follow the mount have run (the line of
# `disk mapping: self-test`) or the time ends, then stops it: after the mount the
# kernel writes nothing to the image (no self-test runs on an image it does not
# know), and the rest of the boot is what `make run-headless` checks.
#
# `check` requires, for a replayed image: `e2fsck -fn` returns 0 without
# repairs, `dumpe2fs` shows no needs_recovery and a journal start of 0,
# `logdump` an empty log, the logged blocks byte for byte equal to what was
# logged (the escaped block with its magic back), the revoked and uncommitted
# ones as they were, and the kernel's boot lines (a read-write mount: the
# replayed journal is one the kernel writes). As an oracle it replays a copy of
# IMAGE.before with `e2fsck -fy` and requires the kernel's image to be the same
# block for block, except the journal's own blocks (the mount's first
# transaction is written there and the sequence number goes on) and in the
# superblock the fields of that mount (time and count, state) and the bytes of
# `s_wtime` (48-51) and `s_lastcheck` (64-67): `e2fsck -fy` sets both to the time
# it ran, which the kernel, that never reads a clock for them, leaves as they
# were. For the images that must not change: the same bytes as IMAGE.before and
# the refusal line.

set -uo pipefail

usage() {
  echo "usage: journalgate.sh cases | orphancases | commitcrashbuild IMAGE UUID HASH-SEED DISKROOT SPEC | commitcrashstate IMAGE SERIAL-LOG SPEC | commitcrashcheck IMAGE CRASHED BEFORE SERIAL-LOG SPEC | killboot SERIAL-LOG SECONDS DELAY -- QEMU... | killoracle IMAGE ORACLE | killcheck IMAGE ORACLE SERIAL-LOG | orphancrashbuild IMAGE UUID HASH-SEED DISKROOT CASE | orphancrashstate IMAGE SERIAL-LOG CASE | orphancrashcheck IMAGE CRASHED SERIAL-LOG CASE | rwbuild IMAGE UUID HASH-SEED DISKROOT | rwcheck IMAGE | crashstate IMAGE SERIAL-LOG | crashcheck IMAGE CRASHED BEFORE SERIAL-LOG | build CASE IMAGE UUID HASH-SEED DISKROOT | boot SERIAL-LOG SECONDS -- QEMU... | check CASE IMAGE SERIAL-LOG" >&2
  exit 2
}

[ $# -ge 1 ] || usage

# The Python program: every case, its image and its expectations.
py() {
  python3 -I - "$@" <<'PYTHON'
import hashlib
import os
import re
import shutil
import struct
import subprocess
import sys
import tempfile

BLOCK = 4096
MAGIC = 0xC03B3998
SUPERBLOCK = 1024
JOURNAL_BLOCKS = 1024
PAYLOAD = 16000
FS_BLOCKS = 16384

EXT_COMPAT = 92
EXT_INCOMPAT = 96
EXT_RO_COMPAT = 100
EXT_JOURNAL_INUM = 0xE0
EXT_JOURNAL_DEV = 0xE4

READ_ONLY_LINES = [
    "vfs: mounted ext2 at /disk, 16384 blocks, read-only",
    "vfs: /disk is read-only, the file system has a journal (compat HAS_JOURNAL)",
]

# A journal the kernel writes: the mount is read-write, and the mount's own
# first transaction (the superblock marked in use) is all the kernel writes.
READ_WRITE_LINES = ["vfs: mounted ext2 at /disk, 16384 blocks, read-write"]

# What that mount changes in block 0, as byte ranges from the start of the
# superblock: the time and count of the mount (44-53), the state (58-59) and
# `e2fsck`'s write time and last check (48-51, 64-67).
MOUNT_FIELDS = [(SUPERBLOCK + 44, SUPERBLOCK + 53), (SUPERBLOCK + 58, SUPERBLOCK + 59), (SUPERBLOCK + 64, SUPERBLOCK + 67)]

REASON = "needs journal recovery and its journal "
REFUSED = {
    "external": REASON + "is on another device",
    "notfile": REASON + "inode is not a regular file or is too small",
    "toosmall": REASON + "inode is not a regular file or is too small",
    "longlog": REASON + "inode is not a regular file or is too small",
    "badmagic": REASON + "superblock is not a version 2 one for 4096-byte blocks",
    "badtype": REASON + "superblock is not a version 2 one for 4096-byte blocks",
    "badblocksize": REASON + "superblock is not a version 2 one for 4096-byte blocks",
    "badfirst": REASON + "superblock is not a version 2 one for 4096-byte blocks",
    "shortlog": REASON + "superblock is not a version 2 one for 4096-byte blocks",
    "badstart": REASON + "superblock is not a version 2 one for 4096-byte blocks",
    "csumv3": REASON + "has features the kernel does not support",
    "checksum": REASON + "has features the kernel does not support",
    "descoverrun": REASON + "is corrupt",
    "revokeoverrun": REASON + "is corrupt",
    "blockrange": REASON + "is corrupt",
    "journaldev": "has an unsupported incompatible feature",
    "nojournal": "needs journal recovery (incompat RECOVER)",
}

TORN = ["f1desc", "f1revoke", "f1range"]
SHAPES = ["twodesc", "manyrevoke", "uuidmid"]
REPLAYED = ["replay", "noflag", "extent", "emptyrecover", "wrapdesc", "wrapdata"] + TORN + SHAPES + ["f2cache"]
STALE_LINE = "vfs: nothing mounted at /disk, the data disk input/output error"

# The orphan list (T3). `orphan` and `orphanext` hold a truncated and a removed
# inode, which the mount finishes; the next ones a list the mount must refuse
# (the image stays as it was and the mount is read-only); `orphanro` a good list
# on a mount that is read-only anyway, which is left alone.
ORPHAN_PROCESSED = ["orphan", "orphanext", "orphannj"]
ORPHAN_LIGHT = ["orphandev", "orphansym", "orphanslow"]
ORPHAN_RANGE = "an inode of the list is not one a file can have"
ORPHAN_LOOP = "the list is longer than the file system has inodes"
ORPHAN_CORRUPT = {
    "orphanrange": ORPHAN_RANGE,
    "orphanlow": ORPHAN_RANGE,
    "orphanloop": ORPHAN_LOOP,
    "orphanself": ORPHAN_LOOP,
    "orphannext": ORPHAN_RANGE,
    "orphanfree": "an inode of the list is not in use",
}
ORPHAN_CASES = ORPHAN_PROCESSED + ORPHAN_LIGHT + list(ORPHAN_CORRUPT) + ["orphanro"]
CLEAN_WRITABLE = ["clean"]
UNTOUCHED_MOUNTED = ["cleanfeature", "cleanrocompat"]
ALL = REPLAYED + CLEAN_WRITABLE + UNTOUCHED_MOUNTED + list(REFUSED)


def fail(message):
    print("journal gate: " + message, file=sys.stderr)
    sys.exit(1)


def pat(n):
    return bytes(((n * 37 + i * 7 + 3) & 255) for i in range(BLOCK))


ESCAPED = bytes.fromhex("c03b3998") + pat(11)[4:]
ESCAPED_WRAP = bytes.fromhex("c03b3998") + pat(12)[4:]
FAKE_TIME = dict(os.environ, E2FSPROGS_FAKE_TIME="0")


def run(command, env=None, check=True):
    done = subprocess.run(command, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    if check and done.returncode != 0:
        fail("%s failed (%d): %s" % (" ".join(command), done.returncode, done.stdout.decode()))
    return done.stdout.decode()


def debugfs(image, commands, work, write=True):
    script = os.path.join(work, "debugfs.cmd")
    with open(script, "w") as handle:
        handle.write("\n".join(commands) + "\n")
    command = ["debugfs"] + (["-w"] if write else []) + ["-f", script, image]
    return run(command, env=FAKE_TIME)


# ---------------------------------------------------------------------------
# The image.
# ---------------------------------------------------------------------------


class Image:
    """One image file: its bytes read and written by block."""

    def __init__(self, path):
        self.path = path

    def read(self, block, offset=0, length=BLOCK):
        with open(self.path, "rb") as handle:
            handle.seek(block * BLOCK + offset)
            return handle.read(length)

    def write(self, block, data, offset=0):
        with open(self.path, "r+b") as handle:
            handle.seek(block * BLOCK + offset)
            handle.write(data)

    def u32(self, block, offset):
        return struct.unpack("<I", self.read(block, offset, 4))[0]

    def put32(self, block, offset, value):
        self.write(block, struct.pack("<I", value), offset)

    def be32(self, block, offset):
        return struct.unpack(">I", self.read(block, offset, 4))[0]

    def putbe32(self, block, offset, value):
        self.write(block, struct.pack(">I", value), offset)


class Context:
    """What a case needs to know about its image."""

    def __init__(self, path, work):
        self.image = Image(path)
        self.path = path
        self.work = work
        self.map = None
        self.jfile = None

    def journal_map(self):
        """The disk block of every block of the journal inode."""
        if self.map is None:
            commands = ["bmap <8> %d" % n for n in range(JOURNAL_BLOCKS)]
            output = debugfs(self.path, commands, self.work, write=False)
            self.map = [int(line) for line in output.splitlines() if line.isdigit()]
            if len(self.map) != JOURNAL_BLOCKS:
                fail("the journal inode maps %d blocks, not %d" % (len(self.map), JOURNAL_BLOCKS))
        return self.map

    def jblock(self, n):
        return self.journal_map()[n]

    def set_ext(self, offset, value):
        self.image.put32(0, SUPERBLOCK + offset, value)

    def get_ext(self, offset):
        return self.image.u32(0, SUPERBLOCK + offset)

    def set_journal(self, offset, value):
        self.image.putbe32(self.jblock(0), offset, value)

    def get_journal(self, offset):
        return self.image.be32(self.jblock(0), offset)

    def inode8(self):
        """The disk block and offset of inode 8 in the inode table."""
        table = self.image.u32(1, 8)
        return table, 7 * 128

    def make_recover(self, on):
        incompat = self.get_ext(EXT_INCOMPAT)
        self.set_ext(EXT_INCOMPAT, (incompat | 4) if on else (incompat & ~4))


def make_base(ctx, uuid, seed, root, extent=False, journal=True):
    features = "none," + ("has_journal," if journal else "") + "filetype,sparse_super" + (",extent" if extent else "")
    run(["mke2fs", "-q", "-t", "ext2", "-b", "4096", "-I", "128", "-O", features, "-U", uuid,
         "-E", "root_owner=0:0,hash_seed=" + seed, "-d", root, "-F", ctx.path, "64M"], env=FAKE_TIME)
    host = os.path.join(ctx.work, "jfile.host")
    with open(host, "wb") as handle:
        handle.write(pat(0x90))
    debugfs(ctx.path, ["cd /dir", "write %s jfile" % host], ctx.work)
    output = debugfs(ctx.path, ["bmap /dir/jfile 0"], ctx.work, write=False)
    numbers = [int(line) for line in output.splitlines() if line.isdigit()]
    if len(numbers) != 1:
        fail("bmap of /dir/jfile answered %r" % output)
    ctx.jfile = numbers[0]
    used = run(["debugfs", "-R", "testb %d 10" % PAYLOAD, ctx.path])
    if used.count("not in use") != 10:
        fail("the payload blocks %d-%d are in use: %s" % (PAYLOAD, PAYLOAD + 9, used))


def payload(n):
    return PAYLOAD + n


# ---------------------------------------------------------------------------
# Transactions written by debugfs.
# ---------------------------------------------------------------------------


def debugfs_transactions(ctx, transactions):
    """Leaves transactions in the journal. A transaction is
    (blocks, revokes, committed) with blocks a list of (block, content)."""
    commands = ["jo"]
    for index, (blocks, revokes, committed) in enumerate(transactions):
        flags = "" if committed else "-c "
        if blocks:
            host = os.path.join(ctx.work, "tx%d.bin" % index)
            with open(host, "wb") as handle:
                for _, content in blocks:
                    handle.write(content)
            commands.append("jw %s-b %s %s" % (flags, ",".join(str(b) for b, _ in blocks), host))
        else:
            commands.append("jw %s-r %s" % (flags, ",".join(str(b) for b in revokes)))
    commands.append("jc")
    debugfs(ctx.path, commands, ctx.work)
    dump = run(["debugfs", "-R", "logdump -a", ctx.path])
    committed = sum(1 for _, _, ok in transactions if ok)
    if len(re.findall(r"type 2 \(commit block\)", dump)) != committed:
        fail("debugfs left a log with another number of commit blocks than %d:\n%s" % (committed, dump))


def replay_transactions(ctx):
    jfile = ctx.jfile
    return [
        ([(jfile, pat(1)), (payload(0), pat(2)), (payload(1), pat(3)), (payload(2), pat(4)), (payload(3), pat(10))], [], True),
        ([(payload(0), pat(5)), (payload(4), pat(6))], [], True),
        ([(payload(5), ESCAPED), (payload(6), pat(7))], [], True),
        ([], [payload(2), payload(3)], True),
        ([(payload(7), pat(8)), (payload(2), pat(9))], [], True),
        ([(payload(8), pat(13))], [], False),
    ]


def first_transaction(ctx):
    return replay_transactions(ctx)[:1]


# ---------------------------------------------------------------------------
# Journals written by hand.
# ---------------------------------------------------------------------------


class Log:
    """Writes journal blocks at a position that wraps as the log does."""

    def __init__(self, ctx, start, sequence, first=1):
        self.ctx = ctx
        self.first = first
        self.position = start
        self.sequence = sequence
        ctx.set_journal(28, start)
        ctx.set_journal(24, sequence)
        ctx.set_journal(40, 1)

    def emit(self, content):
        self.ctx.image.write(self.ctx.jblock(self.position), content)
        used = self.position
        self.position += 1
        if self.position >= JOURNAL_BLOCKS:
            self.position -= JOURNAL_BLOCKS - self.first
        return used

    @staticmethod
    def header(kind, sequence):
        return struct.pack(">III", MAGIC, kind, sequence)

    def descriptor(self, sequence, tags):
        block = bytearray(BLOCK)
        block[0:12] = self.header(1, sequence)
        offset = 12
        for index, (number, flags) in enumerate(tags):
            last = 8 if index == len(tags) - 1 else 0
            block[offset:offset + 8] = struct.pack(">IHH", number, 0, flags | last)
            offset += 8
            if not flags & 2:
                offset += 16
        return bytes(block)

    def revoke(self, sequence, blocks):
        block = bytearray(BLOCK)
        block[0:12] = self.header(5, sequence)
        struct.pack_into(">I", block, 12, 16 + 4 * len(blocks))
        for index, number in enumerate(blocks):
            struct.pack_into(">I", block, 16 + 4 * index, number)
        return bytes(block)

    def commit(self, sequence):
        block = bytearray(BLOCK)
        block[0:12] = self.header(2, sequence)
        return bytes(block)

    def transaction(self, blocks, revokes=(), revoke_first=False, committed=True):
        sequence = self.sequence
        self.sequence = (self.sequence + 1) & 0xFFFFFFFF
        if revokes and revoke_first:
            self.emit(self.revoke(sequence, revokes))
        if blocks:
            tags = []
            contents = []
            for index, (number, content) in enumerate(blocks):
                flags = 0 if index == 0 else 2
                if content[:4] == struct.pack(">I", MAGIC):
                    flags |= 1
                    content = b"\0\0\0\0" + content[4:]
                tags.append((number, flags))
                contents.append(content)
            self.emit(self.descriptor(sequence, tags))
            for content in contents:
                self.emit(content)
        if revokes and not revoke_first:
            self.emit(self.revoke(sequence, revokes))
        if committed:
            self.emit(self.commit(sequence))


def wrapdesc(ctx):
    log = Log(ctx, JOURNAL_BLOCKS - 1, 100)
    log.transaction([(payload(0), pat(2)), (payload(1), pat(3)), (payload(2), pat(4))])
    log.transaction([], [payload(1)])
    log.transaction([(payload(3), pat(5))])
    log.transaction([(payload(4), pat(6)), (payload(5), pat(7))], [payload(4)], revoke_first=True)
    log.emit(log.commit(99))
    ctx.make_recover(True)


def wrapdata(ctx):
    log = Log(ctx, JOURNAL_BLOCKS - 3, 0xFFFFFFFF)
    log.transaction([(payload(0), pat(2)), (payload(1), pat(3)), (payload(2), ESCAPED_WRAP)])
    log.transaction([(payload(3), pat(5))])
    ctx.make_recover(True)


def pending(ctx, mutate):
    """A pending journal (the first transaction of `replay`), then `mutate`."""
    debugfs_transactions(ctx, first_transaction(ctx))
    mutate(ctx)


def hand_log(ctx, build):
    debugfs_transactions(ctx, first_transaction(ctx))
    ctx.set_journal(28, 1)
    ctx.set_journal(24, 1)
    build(ctx)
    ctx.make_recover(True)


def torn_descriptor(sequence):
    """A descriptor block whose last tag has no SAME_UUID and no room for its UUID."""
    block = bytearray(BLOCK)
    block[0:12] = Log.header(1, sequence)
    offset = 12
    for index in range(509):
        block[offset:offset + 8] = struct.pack(">IHH", payload(0) + index % 8, 0, 2)
        offset += 8
    block[offset:offset + 8] = struct.pack(">IHH", payload(0), 0, 0)
    return bytes(block)


def bad_revoke(sequence):
    """A revoke block whose count runs past the block."""
    block = bytearray(BLOCK)
    block[0:12] = Log.header(5, sequence)
    struct.pack_into(">I", block, 12, 5000)
    return bytes(block)


def desc_overrun(ctx):
    """The torn descriptor with its commit block where jbd2's tag counting
    (510 tags, each followed by a block) puts it."""
    ctx.image.write(ctx.jblock(1), torn_descriptor(1))
    ctx.image.write(ctx.jblock(512), Log(ctx, 1, 1).commit(1))


def revoke_overrun(ctx):
    ctx.image.write(ctx.jblock(1), bad_revoke(1))
    ctx.image.write(ctx.jblock(2), Log(ctx, 1, 1).commit(1))


def torn(ctx, name):
    """A committed transaction 1, then a transaction 2 with a malformed block
    and no commit block: the log ends there."""
    log = Log(ctx, 1, 1)
    log.transaction([(payload(0), pat(2))])
    if name == "f1desc":
        log.emit(torn_descriptor(2))
    elif name == "f1revoke":
        log.emit(bad_revoke(2))
    else:
        log.transaction([(20000, pat(3))], committed=False)
    ctx.make_recover(True)


def shape(ctx, name):
    log = Log(ctx, 1, 1)
    if name == "twodesc":
        log.emit(log.descriptor(1, [(payload(0), 0), (payload(1), 2)]))
        log.emit(pat(2))
        log.emit(pat(3))
        log.emit(log.descriptor(1, [(payload(2), 0)]))
        log.emit(pat(4))
        log.emit(log.commit(1))
    elif name == "uuidmid":
        log.emit(log.descriptor(1, [(payload(0), 0), (payload(1), 2), (payload(2), 0), (payload(3), 2)]))
        for tag in (2, 3, 4, 5):
            log.emit(pat(tag))
        log.emit(log.commit(1))
    else:
        log.transaction([(payload(n), pat(2 + n)) for n in range(4)])
        log.transaction([], [payload(1), payload(2)] + [9000 + n for n in range(38)])
        log.transaction([(payload(2), pat(6))])
    ctx.make_recover(True)


def stale_cache(ctx):
    """A committed transaction that logs the inode table block the mount has
    cached by reading inode 8, with the root inode turned into a regular file."""
    log = Log(ctx, 1, 1)
    table = ctx.image.u32(1, 8)
    data = bytearray(ctx.image.read(table))
    struct.pack_into("<H", data, 128, 0x81A4)
    log.transaction([(table, bytes(data))])
    ctx.make_recover(True)


def block_range(ctx):
    log = Log(ctx, 1, 1)
    log.transaction([(20000, pat(2))])


def inode_field(ctx, offset, size, value):
    table, base = ctx.inode8()
    ctx.image.write(table, value.to_bytes(size, "little"), base + offset)


def inode_of(ctx, path):
    match = re.search(r"Inode: (\d+)", debugfs(ctx.path, ["stat " + path], ctx.work, write=False))
    if not match:
        fail("no inode for %s" % path)
    return int(match.group(1))


def orphan_light(ctx, name):
    """One removed inode on the list whose `i_block` is not a block map, or is a
    single data block: a block device whose major and minor numbers (8, 1) read
    as block 2049, which a file of the image owns, and a fast and a slow
    symlink. `e2fsck -fy` frees the inode and, for the slow symlink, its block,
    and never the block a device number or a target reads as."""
    if name == "orphandev":
        make = "mknod odd b 8 1"
        owned = run(["debugfs", "-R", "testb 2049", ctx.path], check=False)
        if "marked in use" not in owned:
            fail("block 2049 is not in use in %s: %s" % (ctx.path, owned))
    elif name == "orphansym":
        make = "symlink odd /hello.txt"
    else:
        make = "symlink odd /" + "a" * 100
    debugfs(ctx.path, ["cd /", make], ctx.work)
    number = inode_of(ctx, "/odd")
    debugfs(ctx.path, ["unlink /odd", "set_inode_field <%d> links_count 0" % number, "set_inode_field <%d> dtime 0" % number,
                       "set_super_value last_orphan %d" % number], ctx.work)


def orphan_list(ctx, name):
    """The orphan list a crash in the middle of an unlink and of a truncation
    leaves: /huge cut to 8192 bytes with its blocks still mapped and /big with
    its name gone, no links and its blocks still allocated, linked from
    `s_last_orphan` through `i_dtime`, the later orphan first (the shapes
    `e2fsck -fy` finishes: checked with it)."""
    if name in ORPHAN_LIGHT:
        orphan_light(ctx, name)
        return
    huge = inode_of(ctx, "/huge")
    big = inode_of(ctx, "/big")
    if name == "orphanfree":
        debugfs(ctx.path, ["unlink /big", "set_inode_field <%d> links_count 0" % big, "set_inode_field <%d> dtime 0" % big,
                           "freei <%d>" % big, "set_super_value last_orphan %d" % big], ctx.work)
        return
    head = huge
    link = big
    removed = ["unlink /big", "set_inode_field <%d> links_count 0" % big]
    big_next = 0
    if name == "orphanrange":
        head = 99999
    elif name == "orphanlow":
        head = 5
    elif name == "orphanloop":
        big_next = huge
    elif name == "orphanself":
        link = huge
        removed = []
    elif name == "orphannext":
        link = 99999
        removed = []
    commands = ["set_inode_field <%d> size 8192" % huge, "set_inode_field <%d> dtime %d" % (huge, link)] + removed
    if removed:
        commands.append("set_inode_field <%d> dtime %d" % (big, big_next))
    commands.append("set_super_value last_orphan %d" % head)
    debugfs(ctx.path, commands, ctx.work)
    if name == "orphanro":
        ctx.set_ext(EXT_RO_COMPAT, ctx.get_ext(EXT_RO_COMPAT) | 0x10)


def build_case(name, ctx, uuid, seed, root):
    extent = name in ("extent", "orphanext")
    make_base(ctx, uuid, seed, root, extent=extent, journal=name not in ("nojournal", "orphannj"))

    if name == "replay":
        debugfs_transactions(ctx, replay_transactions(ctx))
    elif name in ("noflag", "extent"):
        debugfs_transactions(ctx, first_transaction(ctx))
        if name == "noflag":
            ctx.make_recover(False)
    elif name == "emptyrecover":
        ctx.make_recover(True)
    elif name == "wrapdesc":
        wrapdesc(ctx)
    elif name == "wrapdata":
        wrapdata(ctx)
    elif name in TORN:
        torn(ctx, name)
    elif name in SHAPES:
        shape(ctx, name)
    elif name == "f2cache":
        stale_cache(ctx)
    elif name in ("clean",):
        pass
    elif name == "cleanfeature":
        ctx.set_journal(40, 0x10)
    elif name == "cleanrocompat":
        ctx.set_ext(EXT_RO_COMPAT, ctx.get_ext(EXT_RO_COMPAT) | 0x10)
    elif name == "external":
        pending(ctx, lambda c: (c.set_ext(EXT_JOURNAL_INUM, 0), c.set_ext(EXT_JOURNAL_DEV, 0x801)))
    elif name == "notfile":
        pending(ctx, lambda c: inode_field(c, 0, 2, 0x41ED))
    elif name == "toosmall":
        pending(ctx, lambda c: inode_field(c, 4, 4, 100 * BLOCK))
    elif name == "longlog":
        pending(ctx, lambda c: c.set_journal(16, 2048))
    elif name == "badmagic":
        pending(ctx, lambda c: c.set_journal(0, 0))
    elif name == "badtype":
        pending(ctx, lambda c: c.set_journal(4, 3))
    elif name == "badblocksize":
        pending(ctx, lambda c: c.set_journal(12, 1024))
    elif name == "badfirst":
        pending(ctx, lambda c: c.set_journal(20, 1024))
    elif name == "shortlog":
        pending(ctx, lambda c: c.set_journal(16, 512))
    elif name == "badstart":
        pending(ctx, lambda c: c.set_journal(28, 2000))
    elif name == "csumv3":
        pending(ctx, lambda c: c.set_journal(40, c.get_journal(40) | 0x10))
    elif name == "checksum":
        pending(ctx, lambda c: c.set_journal(36, c.get_journal(36) | 1))
    elif name == "descoverrun":
        hand_log(ctx, desc_overrun)
    elif name == "revokeoverrun":
        hand_log(ctx, revoke_overrun)
    elif name == "blockrange":
        hand_log(ctx, block_range)
    elif name in ORPHAN_CASES:
        orphan_list(ctx, name)
    elif name == "journaldev":
        ctx.set_ext(EXT_INCOMPAT, ctx.get_ext(EXT_INCOMPAT) | 8)
    elif name == "nojournal":
        ctx.make_recover(True)
    else:
        fail("no case %r" % name)

    run(["e2fsck", "-fn", ctx.path], check=False)
    shutil.copyfile(ctx.path, ctx.path + ".before")


# ---------------------------------------------------------------------------
# What a boot must leave.
# ---------------------------------------------------------------------------


def expectations(name, ctx):
    """The replayed image: ({block: content or None for as before}, the counts)."""
    jfile = ctx.jfile
    first = {jfile: pat(1), payload(0): pat(2), payload(1): pat(3), payload(2): pat(4), payload(3): pat(10)}

    if name == "replay":
        return ({jfile: pat(1), payload(0): pat(5), payload(1): pat(3), payload(2): pat(9), payload(3): None,
                 payload(4): pat(6), payload(5): ESCAPED, payload(6): pat(7), payload(7): pat(8), payload(8): None},
                (5, 9, 2))
    if name in ("noflag", "extent"):
        return (first, (1, 5, 0))
    if name == "emptyrecover":
        return ({}, (0, 0, 0))
    if name == "wrapdesc":
        return ({payload(0): pat(2), payload(1): None, payload(2): pat(4), payload(3): pat(5), payload(4): None,
                 payload(5): pat(7)}, (4, 4, 2))
    if name == "wrapdata":
        return ({payload(0): pat(2), payload(1): pat(3), payload(2): ESCAPED_WRAP, payload(3): pat(5)}, (2, 4, 0))
    if name in TORN:
        return ({payload(0): pat(2)}, (1, 1, 0))
    if name == "twodesc":
        return ({payload(0): pat(2), payload(1): pat(3), payload(2): pat(4)}, (1, 3, 0))
    if name == "uuidmid":
        return ({payload(n): pat(2 + n) for n in range(4)}, (1, 4, 0))
    if name == "manyrevoke":
        return ({payload(0): pat(2), payload(1): None, payload(2): pat(6), payload(3): pat(5)}, (3, 3, 2))
    if name == "f2cache":
        table = ctx.image.u32(1, 8)
        data = bytearray(Image(ctx.path + ".before").read(table))
        struct.pack_into("<H", data, 128, 0x81A4)
        return ({table: bytes(data)}, (1, 1, 0))
    fail("no expectations for %r" % name)


def log_lines(path):
    with open(path, errors="replace") as handle:
        return [line.rstrip("\r\n") for line in handle]


def sha(path):
    with open(path, "rb") as handle:
        return hashlib.sha256(handle.read()).hexdigest()


def block_diff(left, right, allowed):
    """The blocks where the two images differ, except the byte ranges `allowed`
    ({block: [(first, last), ...]}); an image's size must match."""
    differences = []
    with open(left, "rb") as a, open(right, "rb") as b:
        index = 0
        while True:
            one = a.read(BLOCK)
            two = b.read(BLOCK)
            if not one and not two:
                break
            if one != two:
                ranges = allowed.get(index, [])
                bad = [i for i in range(max(len(one), len(two)))
                       if (one[i:i + 1] != two[i:i + 1]) and not any(lo <= i <= hi for lo, hi in ranges)]
                if bad:
                    differences.append((index, bad[0], len(bad)))
            index += 1
    return differences


def journal_blocks(path):
    """The disk blocks of the journal inode of the image at `path`."""
    listing = run(["debugfs", "-R", "blocks <8>", path], check=False)
    return {int(word) for word in listing.split() if word.isdigit()}


def mount_diff(path, other, extra=()):
    """The blocks where `path` differs from `other`, except the journal's blocks
    (the mount's first transaction is written there) and the superblock fields
    of the mount (`MOUNT_FIELDS`, and the byte ranges `extra`)."""
    skipped = journal_blocks(path)
    fields = MOUNT_FIELDS + list(extra)
    differences = []
    with open(path, "rb") as a, open(other, "rb") as b:
        index = 0
        while True:
            one = a.read(BLOCK)
            two = b.read(BLOCK)
            if not one and not two:
                break
            if one != two and index not in skipped:
                bad = [i for i in range(max(len(one), len(two)))
                       if one[i:i + 1] != two[i:i + 1] and not (index == 0 and any(lo <= i <= hi for lo, hi in fields))]
                if bad:
                    differences.append((index, bad[0], len(bad)))
            index += 1
    return differences


def check_empty_journal(name, path):
    """The journal of the image is empty and RECOVER is clear."""
    header = run(["dumpe2fs", "-h", path], check=False)
    if "needs_recovery" in header:
        fail("%s: the superblock says needs_recovery" % name)
    if not re.search(r"^Journal start:\s+0$", header, re.M):
        fail("%s: the journal is not empty: %s" % (name, header))
    if "Journal starts at block 0" not in run(["debugfs", "-R", "logdump", path], check=False):
        fail("%s: logdump does not show an empty journal" % name)
    if Image(path).u32(0, SUPERBLOCK + EXT_INCOMPAT) & 4:
        fail("%s: RECOVER is set" % name)


def check_clean(name, path, lines):
    """A clean journal the kernel writes: a read-write mount that changes
    nothing but the superblock fields of the mount and the journal's own blocks."""
    check_log(name, lines, READ_WRITE_LINES)
    if any(line.startswith("ext2: journal recovered") for line in lines):
        fail("%s: the kernel recovered a journal it had nothing to replay in" % name)
    if any("read-only" in line for line in lines):
        fail("%s: a read-only mount" % name)
    if subprocess.run(["e2fsck", "-fn", path], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode != 0:
        fail("%s: e2fsck -fn %s does not return 0" % (name, path))
    check_empty_journal(name, path)
    differences = mount_diff(path, path + ".before")
    if differences:
        fail("%s: the mount changed more than its superblock fields and the journal, in (block, first byte, bytes): %r" % (name, differences[:8]))


def check_log(name, lines, expected):
    for line in expected:
        if line not in lines:
            fail("%s: the boot log lacks the line %r" % (name, line))


def check_untouched(name, path, lines):
    if sha(path) != sha(path + ".before"):
        fail("%s: the image changed (first differences %r)" % (name, block_diff(path + ".before", path, {})[:5]))
    if name in REFUSED:
        check_log(name, lines, ["vfs: nothing mounted at /disk, the data disk " + REFUSED[name]])
        if any(line.startswith("vfs: mounted") for line in lines):
            fail("%s: the image was mounted" % name)
    else:
        reason = "vfs: /disk is read-only, the file system has a read-only-compatible feature other than SPARSE_SUPER"
        check_log(name, lines, [READ_ONLY_LINES[0], reason] if name == "cleanrocompat" else READ_ONLY_LINES)
        if any(line.startswith("ext2: journal recovered") for line in lines):
            fail("%s: the kernel recovered a journal it had nothing to replay in" % name)
        if any("read-write" in line for line in lines):
            fail("%s: a read-write mount" % name)


def listing(path, directory):
    """(name, size, inode) of every entry of `directory`."""
    out = run(["debugfs", "-R", "ls -l " + directory, path], check=False)
    entries = []
    for line in out.splitlines():
        match = re.match(r"^\s*(\d+)\s+\d+\s+\(\d+\)\s+\d+\s+\d+\s+(\d+)\s+\S+\s+\S+\s+(.*)$", line)
        if match:
            entries.append((match.group(3), int(match.group(2)), int(match.group(1))))
    return sorted(entries)


def fs_state(path):
    """What two images of the same files must share: the free counts of the
    superblock and the group, both bitmaps byte for byte and the listing of the
    directories."""
    image = Image(path)
    inode_bitmap = image.u32(1, 4)
    block_bitmap = image.u32(1, 0)
    return {
        "superblock": (image.u32(0, SUPERBLOCK + 12), image.u32(0, SUPERBLOCK + 16)),
        "group": struct.unpack("<HHH", image.read(1, 12, 6)),
        "block bitmap": image.read(block_bitmap),
        "inode bitmap": image.read(inode_bitmap),
        "root": listing(path, "/"),
        "dir": listing(path, "/dir"),
    }


def check_orphan(name, path, lines):
    before = path + ".before"
    if name in ORPHAN_CORRUPT:
        if sha(path) != sha(before):
            fail("%s: the image changed (first differences %r)" % (name, block_diff(before, path, {})[:5]))
        check_log(name, lines, ["ext2: orphan list not finished, " + ORPHAN_CORRUPT[name],
                                "vfs: mounted ext2 at /disk, 16384 blocks, read-only",
                                "vfs: /disk is read-only, the file system has an orphan list that cannot be trusted"])
        if any(line.startswith("ext2: orphan list finished") for line in lines):
            fail("%s: the kernel finished a list it refused" % name)
        return
    if name == "orphanro":
        if sha(path) != sha(before):
            fail("%s: the image changed (first differences %r)" % (name, block_diff(before, path, {})[:5]))
        check_log(name, lines, [READ_ONLY_LINES[0],
                                "vfs: /disk is read-only, the file system has a read-only-compatible feature other than SPARSE_SUPER"])
        if any(line.startswith("ext2: orphan list") for line in lines):
            fail("%s: the kernel touched the list of a read-only mount" % name)
        return

    work = tempfile.mkdtemp(prefix="journalgate.")
    light = name in ORPHAN_LIGHT
    try:
        counts = "0 truncated, 1 removed" if light else "1 truncated, 1 removed"
        check_log(name, lines, READ_WRITE_LINES + ["ext2: orphan list finished, %s, 0 not freed" % counts])
        if subprocess.run(["e2fsck", "-fn", path], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode != 0:
            fail("%s: e2fsck -fn %s does not return 0:\n%s" % (name, path, run(["e2fsck", "-fn", path], check=False)))
        if name != "orphannj":
            check_empty_journal(name, path)
        if "First orphan inode" in run(["dumpe2fs", "-h", path], check=False):
            fail("%s: the superblock still has an orphan list" % name)
        if Image(path).u32(0, SUPERBLOCK + 0xE8) != 0:
            fail("%s: s_last_orphan is not 0" % name)

        original = subprocess.run(["debugfs", "-R", "cat /huge", before], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL).stdout
        if light:
            if subprocess.run(["debugfs", "-R", "cat /huge", path], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL).stdout != original:
                fail("%s: /huge is not what it was" % name)
        elif subprocess.run(["debugfs", "-R", "cat /huge", path], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL).stdout != original[:8192] or len(original) < 8192:
            fail("%s: /huge is not the first 8192 bytes of what it was" % name)
        if not light and "File not found" not in run(["debugfs", "-R", "stat /big", path], check=False):
            fail("%s: /big is still there" % name)

        shutil.copyfile(before, os.path.join(work, "oracle.img"))
        oracle = subprocess.run(["e2fsck", "-fy", os.path.join(work, "oracle.img")], stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        if oracle.returncode > 1 or b"Clearing orphaned inode" not in oracle.stdout or (not light and b"Truncating orphaned inode" not in oracle.stdout):
            fail("%s: e2fsck -fy on a copy of the image before the boot returned %d:\n%s" % (name, oracle.returncode, oracle.stdout.decode()))
        ours = fs_state(path)
        theirs = fs_state(os.path.join(work, "oracle.img"))
        for key in ours:
            if ours[key] != theirs[key]:
                fail("%s: the kernel and e2fsck -fy differ in the %s: %r against %r" % (name, key, ours[key] if key not in ("block bitmap", "inode bitmap") else "(bitmap)", theirs[key] if key not in ("block bitmap", "inode bitmap") else "(bitmap)"))
    finally:
        shutil.rmtree(work, ignore_errors=True)


def check_replayed(name, path, lines):
    work = tempfile.mkdtemp(prefix="journalgate.")
    try:
        ctx = Context(path, work)
        ctx.jfile = int(run(["debugfs", "-R", "bmap /dir/jfile 0", path + ".before"]).split()[-1])
        blocks, (transactions, written, revoked) = expectations(name, ctx)
        before = Image(path + ".before")
        image = Image(path)

        stale = name == "f2cache"
        mount_lines = [STALE_LINE] if stale else READ_WRITE_LINES
        check_log(name, lines, mount_lines + [
            "ext2: journal recovered, %d transactions, %d blocks written, %d blocks revoked" % (transactions, written, revoked)])
        if stale and any(line.startswith("vfs: mounted") for line in lines):
            fail("%s: the mount used the root inode the block cache held before the replay" % name)

        if not stale and subprocess.run(["e2fsck", "-fn", path], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode != 0:
            fail("%s: e2fsck -fn %s does not return 0:\n%s" % (name, path, run(["e2fsck", "-fn", path], check=False)))

        header = run(["dumpe2fs", "-h", path], check=False)
        if "needs_recovery" in header:
            fail("%s: the superblock still says needs_recovery" % name)
        if not re.search(r"^Journal start:\s+0$", header, re.M):
            fail("%s: the journal is not empty: %s" % (name, header))
        if "Journal starts at block 0" not in run(["debugfs", "-R", "logdump", path], check=False):
            fail("%s: logdump does not show an empty journal" % name)
        if image.u32(0, SUPERBLOCK + EXT_INCOMPAT) & 4:
            fail("%s: RECOVER is still set" % name)

        for block, content in sorted(blocks.items()):
            want = content if content is not None else before.read(block)
            if image.read(block) != want:
                fail("%s: block %d is not what %s" % (name, block, "was logged" if content is not None else "it was before the boot"))

        shutil.copyfile(path + ".before", os.path.join(work, "oracle.img"))
        oracle_command = ["debugfs", "-w", "-R", "jr"] if stale else ["e2fsck", "-fy"]
        oracle = subprocess.run(oracle_command + [os.path.join(work, "oracle.img")], stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        if oracle.returncode != 0:
            fail("%s: %s on a copy of the image before the boot returned %d:\n%s" % (name, " ".join(oracle_command), oracle.returncode, oracle.stdout.decode()))
        extra = [(SUPERBLOCK + 631, SUPERBLOCK + 631)] if stale else []
        differences = mount_diff(path, os.path.join(work, "oracle.img"), extra)
        if differences:
            fail("%s: the kernel's image differs from the one e2fsck -fy replays in (block, first byte, bytes): %r" % (name, differences[:8]))
    finally:
        shutil.rmtree(work, ignore_errors=True)


def logged_tags(path):
    """The tags of the transaction in the journal of the image, in the order
    `logdump` lists them: (file system block, journal block, flags)."""
    dump = run(["debugfs", "-R", "logdump -a", path], check=False)
    found = re.findall(r"FS block (\d+) logged at journal block (\d+) \(flags 0x([0-9a-f]+)\)", dump)
    return [(int(block), int(journal), int(flags, 16)) for block, journal, flags in found], dump


def journal_copy(path, journal, flags):
    """What the replay would write for the logged block at journal block
    `journal`: its bytes with the magic put back when the tag says ESCAPE."""
    mapped = run(["debugfs", "-R", "bmap <8> %d" % journal, path], check=False).strip().splitlines()[-1]
    if not mapped.isdigit():
        fail("the journal block %d of %s is not mapped: %s" % (journal, path, mapped))
    copy = bytearray(Image(path).read(int(mapped)))
    if flags & 1:
        copy[0:4] = struct.pack(">I", MAGIC)
    return bytes(copy)


def check_stop_state(path, step, logged, tags_per_descriptor, workload):
    """The image a stop after STEP left (5 is the middle of the in-place
    writes): the journal is what the step leaves and the blocks of the
    transaction are in place as far as the step got. Block 0 is not looked at
    for that, since step 1 writes RECOVER to it straight."""
    header = run(["dumpe2fs", "-h", path], check=False)
    if "needs_recovery" not in header:
        fail("the image does not say needs_recovery after a stop at step %d" % step)
    tags, dump = logged_tags(path)

    if step == 4:
        if tags or "Journal starts at block 0" not in dump:
            fail("the journal is not empty after a stop at step 4")
        print("journal gate: a stop at step 4 leaves an empty journal and RECOVER set")
        return

    if len(tags) != logged:
        fail("logdump sees %d logged blocks, the kernel printed %d:\n%s" % (len(tags), logged, dump))
    if re.search(r"error|corrupt|invalid|bad", dump, re.I):
        fail("logdump complains about the journal the kernel wrote:\n%s" % dump)
    has_commit = "type 2 (commit block)" in dump
    if has_commit == (step == 1):
        fail("a stop at step %d leaves %s commit block" % (step, "a" if has_commit else "no"))

    descriptors = dump.count("type 1 (descriptor block)")
    if tags_per_descriptor and descriptors != -(-logged // tags_per_descriptor):
        fail("%d blocks at %d tags to a descriptor block should take %d descriptor blocks, logdump sees %d"
             % (logged, tags_per_descriptor, -(-logged // tags_per_descriptor), descriptors))
    if not tags_per_descriptor and descriptors != 1:
        fail("logdump sees %d descriptor blocks for %d blocks" % (descriptors, logged))

    escaped = [block for block, _, flags in tags if flags & 1]
    if (workload == "escape") != (escaped == [0]):
        fail("the escaped blocks are %r for the workload %s (only block 0 holds the magic)" % (escaped, workload))

    image = Image(path)
    in_place = [image.read(block) == journal_copy(path, journal, flags) for block, journal, flags in tags]

    if step in (1, 2):
        if any(in_place):
            fail("%d blocks of the transaction are already in place after a stop at step %d" % (sum(in_place), step))
    elif step == 3:
        if not all(in_place[1:]):
            fail("a block of the transaction is not in place after a stop at step 3")
    elif step == 5:
        half = len(tags) // 2
        if half < 2 or not all(in_place[1:half]) or all(in_place[half:]):
            fail("a stop in the middle of the in-place writes leaves %r of the blocks in place" % in_place)
    print("journal gate: a stop at step %d leaves %d blocks in %d descriptor blocks, %s commit block, %d of them in place"
          % (step, logged, descriptors, "a" if has_commit else "no", sum(in_place)))


def main(argv):
    action = argv[1]
    if action == "cases":
        print(" ".join(ALL))
    elif action == "orphancases":
        print(" ".join(ORPHAN_CASES))
    elif action == "statediff":
        ours = fs_state(argv[2])
        theirs = fs_state(argv[3])
        for key in ours:
            if ours[key] != theirs[key]:
                fail("the kernel's image and the one e2fsck -fy makes differ in the %s" % key)
        print("journal gate: the kernel's image and the one e2fsck -fy makes have the same free counts, bitmaps and files")
    elif action == "stopstate":
        check_stop_state(argv[2], int(argv[3]), int(argv[4]), int(argv[5]), argv[6])
    elif action == "build":
        name, image, uuid, seed, root = argv[2:7]
        if name not in ALL and name not in ORPHAN_CASES:
            fail("no case %r (the cases: %s %s)" % (name, " ".join(ALL), " ".join(ORPHAN_CASES)))
        work = tempfile.mkdtemp(prefix="journalgate.")
        try:
            if os.path.exists(image):
                os.remove(image)
            build_case(name, Context(image, work), uuid, seed, root)
        finally:
            shutil.rmtree(work, ignore_errors=True)
    elif action == "check":
        name, image, log = argv[2:5]
        lines = log_lines(log)
        if name in ORPHAN_CASES:
            check_orphan(name, image, lines)
        elif name in REPLAYED:
            check_replayed(name, image, lines)
        elif name in CLEAN_WRITABLE:
            check_clean(name, image, lines)
        else:
            check_untouched(name, image, lines)
        print("journal gate: %s ok" % name)
    else:
        fail("unknown action %r" % action)


main(sys.argv)
PYTHON
}

# Runs QEMU (the command after `--`) until the serial log shows the last
# self-test that follows the mount (the line of `disk mapping: self-test`, or
# the lines the environment variable BOOT_PATTERN matches, a grep pattern) or
# SECONDS pass, then stops it.
boot() {
  local log=$1
  local seconds=$2

  shift 2
  [ "${1:-}" = "--" ] || usage
  shift

  local pattern=${BOOT_PATTERN:-^disk mapping: self-test}

  rm -f "$log"
  "$@" &
  local pid=$!
  local waited=0

  while kill -0 "$pid" 2> /dev/null && [ "$waited" -lt $((seconds * 2)) ]; do
    if grep -q "$pattern" "$log" 2> /dev/null; then
      break
    fi

    sleep 0.5
    waited=$((waited + 1))
  done

  kill "$pid" 2> /dev/null
  wait "$pid" 2> /dev/null

  if ! grep -q "$pattern" "$log" 2> /dev/null; then
    echo "journal gate: the boot did not print '$pattern' in $log within $seconds seconds" >&2
    exit 1
  fi
}

# The image of `make journaltest` (storage S8, T2): the seeded tree of
# DISKROOT on 64 MiB with 4 KiB blocks, 128-byte inodes, `has_journal` (a
# 1024-block journal in inode 8, indirect), `filetype` and `sparse_super`, the
# UUID UUID, as `make datadisk` builds the default image otherwise (bytes
# 21-4095 of the block of hello.txt are 0xAA). The kernel mounts it
# read-write and journals its metadata.
rwbuild() {
  local image=$1 uuid=$2 seed=$3 root=$4 block

  rm -f "$image"
  E2FSPROGS_FAKE_TIME=0 mke2fs -q -t ext2 -b 4096 -I 128 -O none,has_journal,filetype,sparse_super -U "$uuid" \
    -E root_owner=0:0,hash_seed="$seed" -d "$root" -F "$image" 64M || return 1
  block=$(debugfs -R 'blocks /hello.txt' "$image" 2> /dev/null | tr -d ' ')

  if [ -z "$block" ]; then
    echo "journal gate: hello.txt has no block in $image" >&2
    return 1
  fi

  head -c 4075 /dev/zero | tr '\000' '\252' \
    | dd of="$image" bs=1 seek=$((block * 4096 + 21)) conv=notrunc status=none || return 1
  dumpe2fs -h "$image" 2> /dev/null | grep -q '^Filesystem features:.*has_journal' || {
    echo "journal gate: $image has no journal" >&2
    return 1
  }
  e2fsck -fn "$image" > /dev/null 2>&1 || {
    echo "journal gate: e2fsck -fn $image failed after the build" >&2
    return 1
  }
}

# After a boot that ended without a shutdown (the timeout): the journal of
# IMAGE is empty (`s_start` 0, no `needs_recovery`, `RECOVER` clear in the raw
# superblock, `logdump` finds no log) and `e2fsck -fn` returns 0, so the image
# is what its last committed transaction left, checkpointed, with nothing to
# replay.
rwcheck() {
  local image=$1 header recover

  header=$(dumpe2fs -h "$image" 2> /dev/null)

  if printf '%s\n' "$header" | grep -q 'needs_recovery'; then
    echo "journal gate: $image still says needs_recovery" >&2
    return 1
  fi

  if ! printf '%s\n' "$header" | grep -q '^Journal start: *0$'; then
    echo "journal gate: the journal of $image is not empty:" >&2
    printf '%s\n' "$header" | grep '^Journal' >&2
    return 1
  fi

  if ! debugfs -R logdump "$image" 2> /dev/null | grep -q 'Journal starts at block 0'; then
    echo "journal gate: logdump does not show an empty journal in $image" >&2
    return 1
  fi

  recover=$(od -An -tu4 -j $((1024 + 96)) -N4 "$image" | tr -d ' ')

  if [ $((recover & 4)) -ne 0 ]; then
    echo "journal gate: RECOVER is set in the superblock of $image" >&2
    return 1
  fi

  e2fsck -fn "$image" > /dev/null 2>&1 || {
    echo "journal gate: e2fsck -fn $image does not return 0:" >&2
    e2fsck -fn "$image" >&2
    return 1
  }

  echo "journal gate: $image has an empty journal, RECOVER clear and a consistent file system"
}


# After the first boot of `make commitreplaytest`, which stopped the machine
# after step 2 of a commit: the image has a transaction in its journal that the
# host's own tools read without complaint (`dumpe2fs` says needs_recovery,
# `logdump -a` walks one descriptor block, its blocks and a commit block, and
# the number of blocks it names is the one the kernel printed).
crashstate() {
  local image=$1 log=$2 logged dump tags

  logged=$(tr -d '\r' < "$log" | sed -n 's/^commit: stopped after step 2, \([0-9]*\) blocks are in the journal and not in place$/\1/p')

  if [ -z "$logged" ]; then
    echo "journal gate: no 'stopped after step 2' line in $log" >&2
    return 1
  fi

  if ! dumpe2fs -h "$image" 2> /dev/null | grep -q '^Filesystem features:.*needs_recovery'; then
    echo "journal gate: $image does not say needs_recovery after the stop" >&2
    return 1
  fi

  dump=$(debugfs -R 'logdump -a' "$image" 2>&1)

  if printf '%s\n' "$dump" | grep -qi 'error\|corrupt\|invalid\|bad'; then
    echo "journal gate: logdump complains about the journal the kernel wrote:" >&2
    printf '%s\n' "$dump" >&2
    return 1
  fi

  tags=$(printf '%s\n' "$dump" | grep -c '^  FS block [0-9]* logged at journal block')

  if [ "$tags" != "$logged" ] || ! printf '%s\n' "$dump" | grep -q 'Found expected sequence .*, type 2 (commit block)'; then
    echo "journal gate: logdump sees $tags logged blocks (the kernel printed $logged) or no commit block:" >&2
    printf '%s\n' "$dump" >&2
    return 1
  fi

  echo "journal gate: logdump reads the transaction the kernel committed: $logged blocks and a commit block"
}

# The kernel's image and the oracle's (`e2fsck -fy` of a copy of the crashed
# image) are the same block for block, but the journal's own blocks (listed one
# per line in JOURNAL-BLOCKS) and the superblock fields the mount changes.
blockdiff() {
  python3 -I - "$1" "$2" "$3" <<'PYTHON'
import sys

BLOCK = 4096
SUPERBLOCK = 1024
allowed = [(SUPERBLOCK + 44, SUPERBLOCK + 53), (SUPERBLOCK + 58, SUPERBLOCK + 59), (SUPERBLOCK + 64, SUPERBLOCK + 67)]
journal = {int(line) for line in open(sys.argv[3]) if line.strip()}
differences = []

with open(sys.argv[1], "rb") as kernel, open(sys.argv[2], "rb") as oracle:
    index = 0
    while True:
        one = kernel.read(BLOCK)
        two = oracle.read(BLOCK)
        if not one and not two:
            break
        if one != two and index not in journal:
            bad = [i for i in range(max(len(one), len(two)))
                   if one[i:i + 1] != two[i:i + 1] and not (index == 0 and any(lo <= i <= hi for lo, hi in allowed))]
            if bad:
                differences.append((index, bad[0], len(bad)))
        index += 1

if differences:
    print("journal gate: the kernel's replay differs from the one e2fsck -fy makes in (block, first byte, bytes): %r" % differences[:8], file=sys.stderr)
    sys.exit(1)
print("journal gate: the kernel's replay and e2fsck -fy leave the same blocks, but the journal's and the superblock fields of the mount")
PYTHON
}

# After the second boot: IMAGE (the kernel replayed the journal at mount and
# went on) is what `e2fsck -fy` makes of a copy of CRASHED (the image as the
# first boot left it), block for block, except the journal's own blocks (the
# kernel wrote its mount's first transaction there) and the superblock fields
# that mount changes (time and count of the mount, the state, the write time
# and last check, which `e2fsck` sets); the journal is empty and RECOVER clear,
# `e2fsck -fn` returns 0, the boot log says what was replayed and found, and
# the files of the transaction are what the kernel made of them. (`e2fsck -fy`
# returns 1 when it replays a journal of an image marked not clean, 0 for a
# clean one.)
crashcheck() {
  local image=$1 crashed=$2 before=$3 log=$4 work logged status

  work=$(mktemp -d) || return 1
  logged=$(tr -d '\r' < "$log.crash" | sed -n 's/^commit: stopped after step 2, \([0-9]*\) blocks are in the journal and not in place$/\1/p')

  if ! tr -d '\r' < "$log" | grep -q "^ext2: journal recovered, 1 transactions, $logged blocks written, 0 blocks revoked\$" \
    || ! grep -q '^commit: crash image replayed, ' "$log"; then
    echo "journal gate: the second boot did not replay one transaction of $logged blocks and find its files:" >&2
    grep '^ext2:\|^commit:\|^vfs:' "$log" >&2
    return 1
  fi

  cp "$crashed" "$work/oracle.img"

  e2fsck -fy "$work/oracle.img" > "$work/oracle.log" 2>&1
  status=$?

  if [ "$status" -gt 1 ] || ! grep -q 'recovering journal' "$work/oracle.log"; then
    echo "journal gate: e2fsck -fy on the crashed image returned $status without replaying the journal:" >&2
    cat "$work/oracle.log" >&2
    return 1
  fi

  debugfs -R 'blocks <8>' "$image" 2> /dev/null | tr ' ' '\n' | grep '^[0-9][0-9]*$' > "$work/journal.blocks"

  blockdiff "$image" "$work/oracle.img" "$work/journal.blocks" || return 1

  rwcheck "$image" > /dev/null || { rwcheck "$image"; return 1; }

  debugfs -R 'cat /dir/crashed' "$image" 2> /dev/null > "$work/crashed.bytes"
  python3 -I - "$work/crashed.bytes" <<'PYTHON' || { echo "journal gate: /dir/crashed is not what the first boot wrote" >&2; return 1; }
import sys

data = open(sys.argv[1], "rb").read()
sys.exit(0 if data == bytes((i * 3 + 1) & 255 for i in range(8192)) else 1)
PYTHON

  debugfs -R 'stat /dir/crashdir' "$image" 2> /dev/null | grep -q 'Type: directory' \
    || { echo "journal gate: /dir/crashdir is not a directory" >&2; return 1; }

  if debugfs -R 'stat /empty' "$image" 2>&1 | grep -q 'Type:'; then
    echo "journal gate: /empty was not removed" >&2
    return 1
  fi

  debugfs -R 'cat /big' "$before" 2> /dev/null | head -c 8192 > "$work/big.before"
  debugfs -R 'cat /big' "$image" 2> /dev/null > "$work/big.after"

  if [ "$(wc -c < "$work/big.after")" -ne 8192 ] || ! cmp -s "$work/big.before" "$work/big.after"; then
    echo "journal gate: /big is not the first 8192 bytes of what it was" >&2
    return 1
  fi

  rm -rf "$work"
  echo "journal gate: the replay of the kernel equals the replay of e2fsck, and the files of the committed transaction are there"
}

# The image of one case of `make orphancrashtest` (storage S8, T3): the journaled
# image of `rwbuild` (or, with the prefix `extent:`, the one `extentgate.sh`
# builds with a journal), the UUID UUID, and the file /case that tells the
# kernel what to do: `OPERATION STEP SKIP`, with OPERATION `unlink` or
# `truncate` (of /huge, 1280 blocks, in transactions of 100 blocks), and the
# commit stopped after step STEP of the commit that follows SKIP others.
orphancrashbuild() {
  local image=$1 uuid=$2 seed=$3 root=$4 spec=$5 flavor=indirect operation step skip work

  case $spec in
  extent:*)
    flavor=extent
    spec=${spec#extent:}
    ;;
  esac

  IFS=: read -r operation step skip <<< "$spec"

  case $operation in
  unlink | truncate) ;;
  *)
    echo "journal gate: the case '$spec' names no operation (unlink or truncate)" >&2
    return 1
    ;;
  esac

  rm -f "$image"

  if [ "$flavor" = extent ]; then
    JOURNAL=1 "$(dirname "$0")/extentgate.sh" build "$image" "$uuid" "$seed" "$root" > /dev/null || return 1
  else
    rwbuild "$image" "$uuid" "$seed" "$root" || return 1
  fi

  work=$(mktemp -d) || return 1
  printf '%s %s %s\n' "$operation" "$step" "$skip" > "$work/case"
  debugfs -w -R "write $work/case case" "$image" > /dev/null 2>&1 || {
    echo "journal gate: debugfs could not write /case in $image" >&2
    return 1
  }
  rm -rf "$work"

  e2fsck -fn "$image" > /dev/null 2>&1 || {
    echo "journal gate: e2fsck -fn $image failed after the build" >&2
    return 1
  }
}

# After the first boot of one case, which stopped the machine in the middle of
# a commit (the kernel printed the step and the commit): the superblock says
# needs_recovery, and the journal is what the step leaves: no commit block after
# step 1, a descriptor block, its blocks and a commit block after steps 2 and 3
# (`logdump` reads them), nothing in it after step 4.
orphancrashstate() {
  local image=$1 log=$2 spec=$3 step dump

  spec=${spec#extent:}
  step=$(printf '%s' "$spec" | cut -d: -f2)

  if ! tr -d '\r' < "$log" | grep -q "^orphans: stopped after step $step of commit "; then
    echo "journal gate: no 'stopped after step $step' line in $log" >&2
    return 1
  fi

  if ! dumpe2fs -h "$image" 2> /dev/null | grep -q '^Filesystem features:.*needs_recovery'; then
    echo "journal gate: $image does not say needs_recovery after the stop" >&2
    return 1
  fi

  dump=$(debugfs -R 'logdump -a' "$image" 2>&1)

  case $step in
  1)
    if printf '%s\n' "$dump" | grep -q 'type 2 (commit block)'; then
      echo "journal gate: logdump finds a commit block after a stop at step 1" >&2
      return 1
    fi
    ;;
  2 | 3)
    if ! printf '%s\n' "$dump" | grep -q 'Found expected sequence .*, type 2 (commit block)'; then
      echo "journal gate: logdump finds no commit block after a stop at step $step:" >&2
      printf '%s\n' "$dump" >&2
      return 1
    fi
    ;;
  4)
    if ! printf '%s\n' "$dump" | grep -q 'Journal starts at block 0'; then
      echo "journal gate: the journal is not empty after a stop at step 4" >&2
      return 1
    fi
    ;;
  esac

  echo "journal gate: the journal is what a stop after step $step leaves"
}

# After the second boot of one case: the mount's pass finished the orphan list
# the first boot left (the boot log says so exactly when the first transaction
# of the operation was durable: SKIP or more commits before the stop, or a stop
# after step 2 or later of the first), the journal is empty, `e2fsck -fn`
# returns 0, and the kernel's image has the free counts, bitmaps and files of
# what `e2fsck -fy` makes of a copy of the crashed image.
orphancrashcheck() {
  local image=$1 crashed=$2 log=$3 spec=$4 operation step skip work status expected

  spec=${spec#extent:}
  IFS=: read -r operation step skip <<< "$spec"

  if [ "$skip" -ge 1 ] || [ "$step" -ge 2 ]; then
    if [ "$operation" = unlink ]; then
      expected='ext2: orphan list finished, 0 truncated, 1 removed, 0 not freed'
    else
      expected='ext2: orphan list finished, 1 truncated, 0 removed, 0 not freed'
    fi

    if ! tr -d '\r' < "$log" | grep -q "^$expected\$"; then
      echo "journal gate: the second boot did not print '$expected':" >&2
      grep '^ext2:\|^orphans:\|^vfs:' "$log" >&2
      return 1
    fi
  elif tr -d '\r' < "$log" | grep -q '^ext2: orphan list'; then
    echo "journal gate: the second boot found an orphan list after a transaction that was never committed" >&2
    return 1
  fi

  if tr -d '\r' < "$log" | grep -q '^ext2: orphan list not finished'; then
    echo "journal gate: the second boot could not finish the list" >&2
    return 1
  fi

  work=$(mktemp -d) || return 1
  cp "$crashed" "$work/oracle.img"
  e2fsck -fy "$work/oracle.img" > "$work/oracle.log" 2>&1
  status=$?

  if [ "$status" -gt 1 ]; then
    echo "journal gate: e2fsck -fy on the crashed image returned $status:" >&2
    cat "$work/oracle.log" >&2
    return 1
  fi

  rwcheck "$image" > /dev/null || { rwcheck "$image"; return 1; }
  py statediff "$image" "$work/oracle.img" || return 1
  rm -rf "$work"
  echo "journal gate: the kernel finished what the stop left, as e2fsck -fy does"
}

# The image of one case of `make commitcrashtest` (storage S8, T4): the journaled
# image of `rwbuild` with the file /case, `STEP TAGS`, which tells the kernel
# where to stop the commit of the changes of `make commitreplaytest` (STEP 1 to
# 4 as `Ext2::Journal::armStop`, 5 for the middle of the in-place writes) and
# how many tags a descriptor block holds (0 for the default). SPEC is
# `STEP:TAGS:WORKLOAD`; with WORKLOAD `escape` the first four bytes of block 0
# (the boot sector, which no file system code reads) are the jbd2 magic, so the
# transaction logs one block that needs the ESCAPE flag.
commitcrashbuild() {
  local image=$1 uuid=$2 seed=$3 root=$4 spec=$5 step tags workload work

  IFS=: read -r step tags workload <<< "$spec"

  case $step:$tags:$workload in
  [1-5]:[0-9]*:plain | [1-5]:[0-9]*:escape) ;;
  *)
    echo "journal gate: the case '$spec' is not STEP:TAGS:WORKLOAD (STEP 1 to 5, TAGS a number, WORKLOAD plain or escape)" >&2
    return 1
    ;;
  esac

  rwbuild "$image" "$uuid" "$seed" "$root" || return 1

  if [ "$workload" = escape ]; then
    printf '\300\073\071\230' | dd of="$image" bs=1 seek=0 conv=notrunc status=none || return 1
  fi

  work=$(mktemp -d) || return 1
  printf '%s %s\n' "$step" "$tags" > "$work/case"
  debugfs -w -R "write $work/case case" "$image" > /dev/null 2>&1 || {
    echo "journal gate: debugfs could not write /case in $image" >&2
    return 1
  }
  rm -rf "$work"

  e2fsck -fn "$image" > /dev/null 2>&1 || {
    echo "journal gate: e2fsck -fn $image failed after the build" >&2
    return 1
  }
}

# The number of blocks the first boot of a case says its transaction has.
crashlogged() {
  tr -d '\r' < "$1" | sed -n "s/^commit: crash stop at step $2, \([0-9]*\) blocks in the transaction\$/\1/p"
}

# After the first boot of one case: the journal and the blocks in place are
# what the stop leaves (see `check_stop_state`).
commitcrashstate() {
  local image=$1 log=$2 spec=$3 step tags workload logged

  IFS=: read -r step tags workload <<< "$spec"
  logged=$(crashlogged "$log" "$step")

  if [ -z "$logged" ]; then
    echo "journal gate: no 'crash stop at step $step' line in $log" >&2
    return 1
  fi

  py stopstate "$image" "$step" "$logged" "$tags" "$workload"
}

# After the second boot of one case: the mount replayed what the step left (one
# transaction of the blocks the first boot named when the commit block was
# written, none otherwise), the kernel's image is what `e2fsck -fy` makes of a
# copy of the crashed one, the journal is empty, RECOVER clear and `e2fsck -fn`
# returns 0, and the files are the committed ones after a stop at step 2 or
# later and the old ones after a stop at step 1.
commitcrashcheck() {
  local image=$1 crashed=$2 before=$3 log=$4 spec=$5 step tags workload logged work status expected

  IFS=: read -r step tags workload <<< "$spec"
  logged=$(crashlogged "$log.crash" "$step")
  work=$(mktemp -d) || return 1

  if [ "$step" = 1 ]; then
    expected='commit: crash image after step 1 has none of the changes'
  else
    expected="commit: crash image after step $step has the changes of the committed transaction"
  fi

  if ! tr -d '\r' < "$log" | grep -q "^$expected\$"; then
    echo "journal gate: the second boot did not print '$expected':" >&2
    grep '^ext2:\|^commit:\|^vfs:' "$log" >&2
    return 1
  fi

  case $step in
  2 | 3 | 5)
    if ! tr -d '\r' < "$log" | grep -q "^ext2: journal recovered, 1 transactions, $logged blocks written, 0 blocks revoked\$"; then
      echo "journal gate: the second boot did not replay one transaction of $logged blocks:" >&2
      grep '^ext2:\|^commit:\|^vfs:' "$log" >&2
      return 1
    fi
    ;;
  *)
    if tr -d '\r' < "$log" | grep -q '^ext2: journal recovered, [1-9][0-9]* transactions'; then
      echo "journal gate: the second boot replayed a transaction after a stop at step $step:" >&2
      grep '^ext2:' "$log" >&2
      return 1
    fi
    ;;
  esac

  cp "$crashed" "$work/oracle.img"
  e2fsck -fy "$work/oracle.img" > "$work/oracle.log" 2>&1
  status=$?

  if [ "$status" -gt 1 ] || grep -q 'Fix?' "$work/oracle.log"; then
    echo "journal gate: e2fsck -fy on the crashed image returned $status and repaired more than the journal:" >&2
    cat "$work/oracle.log" >&2
    return 1
  fi

  debugfs -R 'blocks <8>' "$image" 2> /dev/null | tr ' ' '\n' | grep '^[0-9][0-9]*$' > "$work/journal.blocks"
  blockdiff "$image" "$work/oracle.img" "$work/journal.blocks" || return 1

  rwcheck "$image" > /dev/null || { rwcheck "$image"; return 1; }

  commitfiles "$image" "$before" "$step" "$work" || return 1

  rm -rf "$work"
  echo "journal gate: the stop at step $step is recovered: the replay of the kernel equals the replay of e2fsck, e2fsck -fn returns 0 and the files are those of the $([ "$step" = 1 ] && echo old || echo committed) state"
}

# The files of the crash image after the second boot of a stop at STEP: the
# marker of the first boot, and either the old state (STEP 1) or the changes of
# `Tests::Commit::makeChanges`.
commitfiles() {
  local image=$1 before=$2 step=$3 work=$4

  debugfs -R 'stat /dir/jstarted' "$image" 2> /dev/null | grep -q 'Type: regular' \
    || { echo "journal gate: /dir/jstarted, which the first boot committed, is gone" >&2; return 1; }

  debugfs -R 'cat /big' "$before" 2> /dev/null > "$work/big.before"
  debugfs -R 'cat /big' "$image" 2> /dev/null > "$work/big.after"

  if [ "$step" = 1 ]; then
    cmp -s "$work/big.before" "$work/big.after" || { echo "journal gate: /big changed after a stop at step 1" >&2; return 1; }
    debugfs -R 'stat /empty' "$image" 2> /dev/null | grep -q 'Type: regular' || { echo "journal gate: /empty is gone after a stop at step 1" >&2; return 1; }

    if debugfs -R 'stat /dir/crashed' "$image" 2>&1 | grep -q 'Type:' || debugfs -R 'stat /dir/crashdir' "$image" 2>&1 | grep -q 'Type:'; then
      echo "journal gate: the file or the directory of an uncommitted transaction is there" >&2
      return 1
    fi

    return 0
  fi

  debugfs -R 'cat /dir/crashed' "$image" 2> /dev/null > "$work/crashed.bytes"
  python3 -I - "$work/crashed.bytes" <<'PYTHON' || { echo "journal gate: /dir/crashed is not what the first boot wrote" >&2; return 1; }
import sys

data = open(sys.argv[1], "rb").read()
sys.exit(0 if data == bytes((i * 3 + 1) & 255 for i in range(8192)) else 1)
PYTHON

  debugfs -R 'stat /dir/crashdir' "$image" 2> /dev/null | grep -q 'Type: directory' \
    || { echo "journal gate: /dir/crashdir is not a directory" >&2; return 1; }

  if debugfs -R 'stat /empty' "$image" 2>&1 | grep -q 'Type:'; then
    echo "journal gate: /empty was not removed" >&2
    return 1
  fi

  head -c 8192 "$work/big.before" > "$work/big.head"

  if [ "$(wc -c < "$work/big.after")" -ne 8192 ] || ! cmp -s "$work/big.head" "$work/big.after"; then
    echo "journal gate: /big is not the first 8192 bytes of what it was" >&2
    return 1
  fi
}

# Runs QEMU (the command after `--`) until the workload of the kill loop prints
# its first line, waits DELAY seconds more and kills it with SIGKILL: SERIAL-LOG
# SECONDS DELAY -- QEMU...
killboot() {
  local log=$1 seconds=$2 delay=$3

  shift 3
  [ "${1:-}" = "--" ] || usage
  shift

  rm -f "$log"
  "$@" &
  local pid=$!
  local waited=0

  while kill -0 "$pid" 2> /dev/null && [ "$waited" -lt $((seconds * 2)) ]; do
    if grep -q '^commit: kill workload started' "$log" 2> /dev/null; then
      break
    fi

    sleep 0.5
    waited=$((waited + 1))
  done

  if ! grep -q '^commit: kill workload started' "$log" 2> /dev/null; then
    kill -KILL "$pid" 2> /dev/null
    wait "$pid" 2> /dev/null
    echo "journal gate: the workload did not start within $seconds seconds (see $log)" >&2
    return 1
  fi

  sleep "$delay"
  kill -KILL "$pid" 2> /dev/null
  wait "$pid" 2> /dev/null

  echo "journal gate: killed QEMU $delay seconds after the workload started: $(grep -c '^commit: kill workload round' "$log") round marks, $(du -k "$log" | cut -f1) KiB of log"
  return 0
}

# What the kill left, before any boot: `e2fsck -fy` of a copy replays the
# journal and finishes the orphan list and repairs nothing else (it prints no
# `Fix?` and returns 0 or 1). The copy is ORACLE.
killoracle() {
  local image=$1 oracle=$2 status

  cp "$image" "$oracle" || return 1
  e2fsck -fy "$oracle" > "$oracle.log" 2>&1
  status=$?

  if [ "$status" -gt 1 ] || grep -q 'Fix?' "$oracle.log"; then
    echo "journal gate: e2fsck -fy on the killed image returned $status and repaired more than the journal and the orphans:" >&2
    cat "$oracle.log" >&2
    return 1
  fi

  echo "journal gate: e2fsck -fy on the killed image repaired nothing besides the journal ($(grep -c 'orphaned inode' "$oracle.log") orphans finished)"
}

# After the boot that follows a kill: the kernel mounted read-write, read every
# file of the workload, left an empty journal, a clean RECOVER and `e2fsck -fn`
# 0, and the free counts, bitmaps and files are those of the oracle.
killcheck() {
  local image=$1 oracle=$2 log=$3

  if ! tr -d '\r' < "$log" | grep -q '^vfs: mounted ext2 at /disk, 16384 blocks, read-write$' \
    || ! tr -d '\r' < "$log" | grep -q '^commit: kill image read, [0-9]* files$'; then
    echo "journal gate: the boot after the kill did not mount read-write and read the workload's files:" >&2
    grep '^ext2:\|^commit:\|^vfs:\|panic' "$log" >&2
    return 1
  fi

  if tr -d '\r' < "$log" | grep -q '^ext2: orphan list not finished\|panic'; then
    echo "journal gate: the boot after the kill reports a failure:" >&2
    grep '^ext2:\|panic' "$log" >&2
    return 1
  fi

  rwcheck "$image" > /dev/null || { rwcheck "$image"; return 1; }
  py statediff "$image" "$oracle" || return 1
  echo "journal gate: the boot after the kill recovered the image: e2fsck -fn returns 0 and it equals what e2fsck -fy makes"
}

case $1 in
cases)
  py cases
  ;;
orphancases)
  py orphancases
  ;;
commitcrashbuild)
  [ $# -eq 6 ] || usage
  commitcrashbuild "$2" "$3" "$4" "$5" "$6"
  ;;
commitcrashstate)
  [ $# -eq 4 ] || usage
  commitcrashstate "$2" "$3" "$4"
  ;;
commitcrashcheck)
  [ $# -eq 6 ] || usage
  commitcrashcheck "$2" "$3" "$4" "$5" "$6"
  ;;
killboot)
  shift
  killboot "$@"
  ;;
killoracle)
  [ $# -eq 3 ] || usage
  killoracle "$2" "$3"
  ;;
killcheck)
  [ $# -eq 4 ] || usage
  killcheck "$2" "$3" "$4"
  ;;
orphancrashbuild)
  [ $# -eq 6 ] || usage
  orphancrashbuild "$2" "$3" "$4" "$5" "$6"
  ;;
orphancrashstate)
  [ $# -eq 4 ] || usage
  orphancrashstate "$2" "$3" "$4"
  ;;
orphancrashcheck)
  [ $# -eq 5 ] || usage
  orphancrashcheck "$2" "$3" "$4" "$5"
  ;;
rwbuild)
  [ $# -eq 5 ] || usage
  rwbuild "$2" "$3" "$4" "$5"
  ;;
rwcheck)
  [ $# -eq 2 ] || usage
  rwcheck "$2"
  ;;
crashstate)
  [ $# -eq 3 ] || usage
  crashstate "$2" "$3"
  ;;
crashcheck)
  [ $# -eq 5 ] || usage
  crashcheck "$2" "$3" "$4" "$5"
  ;;
build)
  [ $# -eq 6 ] || usage
  py build "$2" "$3" "$4" "$5" "$6"
  ;;
boot)
  shift
  boot "$@"
  ;;
check)
  [ $# -eq 4 ] || usage
  py check "$2" "$3" "$4"
  ;;
*)
  usage
  ;;
esac
