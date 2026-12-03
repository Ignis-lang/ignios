#!/usr/bin/env bash
# The journal replay gate (storage S8, task T1: decisions D1, D2, D3 and D10).
#
# Usage: journalgate.sh cases
#        journalgate.sh build CASE IMAGE UUID HASH-SEED DISKROOT
#        journalgate.sh boot SERIAL-LOG TIMEOUT-SECONDS -- QEMU-COMMAND...
#        journalgate.sh check CASE IMAGE SERIAL-LOG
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
# and the pins of what did not change: `clean` (a journal with nothing in it:
# read-only, the image unchanged, no write at all), `cleanfeature` (a clean
# journal with an incompat feature the kernel does not know: read-only as
# before), `journaldev` (incompat JOURNAL_DEV: still refused) and
# `nojournal` (an image without has_journal that has RECOVER: still refused with
# the old reason).
#
# `boot` runs QEMU (the command must send COM1 to SERIAL-LOG and must not
# claim stdio) until the self-tests that follow the mount have run (the line of
# `disk mapping: self-test`) or the time ends, then stops it: after the mount the
# kernel writes nothing to a read-only mount, and the rest of the boot is what
# `make run-headless` checks.
#
# `check` requires, for a replayed image: `e2fsck -fn` returns 0 without
# repairs, `dumpe2fs` shows no needs_recovery and a journal start of 0,
# `logdump` an empty log, the logged blocks byte for byte equal to what was
# logged (the escaped block with its magic back), the revoked and uncommitted
# ones as they were, and the kernel's boot lines. As an oracle it replays a copy
# of IMAGE.before with `e2fsck -fy` and requires the kernel's image to be the
# same block for block, except in the superblock the bytes of `s_wtime` (48-51)
# and `s_lastcheck` (64-67): `e2fsck -fy` sets both to the time it ran, which the
# kernel, that never reads a clock for them, leaves as they were. For the images
# that must not change: the same bytes as IMAGE.before and the refusal line.

set -uo pipefail

usage() {
  echo "usage: journalgate.sh cases | build CASE IMAGE UUID HASH-SEED DISKROOT | boot SERIAL-LOG SECONDS -- QEMU... | check CASE IMAGE SERIAL-LOG" >&2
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
EXT_JOURNAL_INUM = 0xE0
EXT_JOURNAL_DEV = 0xE4

READ_ONLY_LINES = [
    "vfs: mounted ext2 at /disk, 16384 blocks, read-only",
    "vfs: /disk is read-only, the file system has a journal (compat HAS_JOURNAL)",
]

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
UNTOUCHED_MOUNTED = ["clean", "cleanfeature"]
ALL = REPLAYED + UNTOUCHED_MOUNTED + list(REFUSED)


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


def build_case(name, ctx, uuid, seed, root):
    extent = name == "extent"
    make_base(ctx, uuid, seed, root, extent=extent, journal=name != "nojournal")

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
        check_log(name, lines, READ_ONLY_LINES)
        if any(line.startswith("ext2: journal recovered") for line in lines):
            fail("%s: the kernel recovered a journal it had nothing to replay in" % name)
        if any("read-write" in line for line in lines):
            fail("%s: a read-write mount" % name)


def check_replayed(name, path, lines):
    work = tempfile.mkdtemp(prefix="journalgate.")
    try:
        ctx = Context(path, work)
        ctx.jfile = int(run(["debugfs", "-R", "bmap /dir/jfile 0", path + ".before"]).split()[-1])
        blocks, (transactions, written, revoked) = expectations(name, ctx)
        before = Image(path + ".before")
        image = Image(path)

        stale = name == "f2cache"
        mount_lines = [STALE_LINE] if stale else READ_ONLY_LINES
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
        allowed = {0: [(SUPERBLOCK + 48, SUPERBLOCK + 51), (SUPERBLOCK + 64, SUPERBLOCK + 67)]}
        if stale:
            allowed[0].append((SUPERBLOCK + 631, SUPERBLOCK + 631))
        differences = block_diff(path, os.path.join(work, "oracle.img"), allowed)
        if differences:
            fail("%s: the kernel's image differs from the one e2fsck -fy replays in (block, first byte, bytes): %r" % (name, differences[:8]))
    finally:
        shutil.rmtree(work, ignore_errors=True)


def main(argv):
    action = argv[1]
    if action == "cases":
        print(" ".join(ALL))
    elif action == "build":
        name, image, uuid, seed, root = argv[2:7]
        if name not in ALL:
            fail("no case %r (the cases: %s)" % (name, " ".join(ALL)))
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
        if name in REPLAYED:
            check_replayed(name, image, lines)
        else:
            check_untouched(name, image, lines)
        print("journal gate: %s ok" % name)
    else:
        fail("unknown action %r" % action)


main(sys.argv)
PYTHON
}

# Runs QEMU (the command after `--`) until the serial log shows the last
# self-test that follows the mount or SECONDS pass, then stops it.
boot() {
  local log=$1
  local seconds=$2

  shift 2
  [ "${1:-}" = "--" ] || usage
  shift

  rm -f "$log"
  "$@" &
  local pid=$!
  local waited=0

  while kill -0 "$pid" 2> /dev/null && [ "$waited" -lt $((seconds * 2)) ]; do
    if grep -q '^disk mapping: self-test' "$log" 2> /dev/null; then
      break
    fi

    sleep 0.5
    waited=$((waited + 1))
  done

  kill "$pid" 2> /dev/null
  wait "$pid" 2> /dev/null

  if ! grep -q '^disk mapping: self-test' "$log" 2> /dev/null; then
    echo "journal gate: the boot did not get past the mount in $log within $seconds seconds" >&2
    exit 1
  fi
}

case $1 in
cases)
  py cases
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
