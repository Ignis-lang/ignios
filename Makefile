# IgniOS build. Run inside `nix develop`, which provides the toolchain and
# exports LIMINE_DIR, OVMF_CODE and OVMF_VARS.
#
# Build pipeline (see concept doc 02):
#
#   kernel/src/**/*.ign --ignis build--> build/ignis/user/obj/kernel.o  (one C unit, compiled by clang)
#   kernel/src/**/*.S   --clang -c-----> build/asm/**/*.o
#   kernel.o + asm .o   --ld.lld -T kernel/linker.ld--> build/kernel.elf
#   user/lib/FLAVOUR/start.S --clang -c--> build/user/start-FLAVOUR.o   (FLAVOUR: linux or native)
#   user/lib/linux/thread.S --clang -c--> build/user/thread-linux.o   (clone trampoline, Linux flavour)
#   user/NAME           --ignis build--> NAME.o --ld.lld -T user/user.ld (with its start)--> build/user/NAME.elf
#   initramfs/ + build/user/*.elf --tar--> build/initramfs.tar   (programs in /bin)
#   kernel.elf + initramfs.tar + Limine + boot/limine.conf --mtools--> build/ignios.img (FAT32 ESP)
#
# Common targets: `make run` (window), `make run-headless` (serial log check),
# `make keytest` (types keys and checks the echo), `make shelltest` (types a
# session of cat, ls, touch and mkdir and checks the output; it also runs the
# programs of the data disk and a program it copied there, which the disk gate
# finds byte for byte equal to the built ELF file), `make powertest`
# (reboots, then shuts down; the second boot finds the tree the first wrote on
# the data disk), `make twobootest` (boots twice on one data disk image; the
# second boot runs the program the first boot copied with the shell),
# `make journaltest` (the seeded tree on an image with a jbd2 journal, which
# the kernel mounts read-write and journals: every self-test and user program
# of the default image runs, and the host finds the journal empty and the
# file system consistent), `make journalextenttest` (the same on an image
# with a journal and extents), `make journaltwobootest` (boots the journaled
# image twice), `make commitreplaytest` (a transaction the kernel committed
# and did not checkpoint, which the host's `e2fsck -fy` and the kernel's next
# mount replay to the same blocks), `make commitcrashtest` (the machine stopped
# at each point of a commit, in the middle of the in-place writes too, and
# booted again: a transaction with a commit block is replayed, `e2fsck -fn`
# returns 0 and the files are those of the committed transactions),
# `make commitkilltest` (QEMU killed from outside at varied moments of a
# workload that writes on the journaled disk, then booted again),
# `make replaytest` (images with a pending
# jbd2 journal: the kernel replays them at mount, and `e2fsck -fn` accepts what
# it leaves), `make orphantest` (images whose orphan list the host made: the
# mount finishes it, or refuses it, and `e2fsck -fy` on a copy is the oracle),
# `make orphancrashtest` (the machine stopped in the middle of a truncation or a
# removal that takes several transactions, then booted again),
# `make compattest` (an image with an htree directory and files that carry
# extended attributes, which the kernel changes and `e2fsck -fn`
# accepts), `make extenttest` (the seeded tree on an image made with the
# `extent` feature, trees of depth 1 and 2, holes and unwritten extents; the
# kernel mounts it read-write, the read-write suites run on it and the host
# checks the extents it wrote), `make extenttwobootest` (boots that image
# twice: what the first boot wrote through extent trees is read back by the
# second), `make mixedtest` (an indirect image converted
# with `tune2fs -O extent`: indirect files that grow and extent files next to
# them), `make clean`. Every boot target attaches the
# 1 MiB scratch disk build/scratch.img and the 64 MiB ext2 data disk
# build/disk.img; `DISK=0` boots without either, `DISK=2` adds a third disk
# that must not change. After a boot with the data disk, the disk gate checks
# that the image is a consistent ext2 file system (`e2fsck -fn`) and that
# `debugfs` reads back the subtree `/dir/kept` the writer self-test leaves; the
# kernel writes it, so its bytes change; it also compares the four files of
# `/dir/mapped`, which processes wrote through writable shared mappings, byte
# for byte (storage S6). `baddisktest` checks that the disk that is
# not ext2 is byte for byte unchanged.

# The Ignis compiler. Override with `make IGNIS=/path/to/ignis`.
IGNIS ?= ignis
LD := ld.lld
QEMU := qemu-system-x86_64

# Output directory for everything generated.
BUILD := build
KERNEL := $(BUILD)/kernel.elf
IMAGE := $(BUILD)/ignios.img
ESP := $(BUILD)/esp
SERIAL_LOG := $(BUILD)/serial.log
OVMF_VARS_COPY := $(BUILD)/ovmf-vars.fd
SCREEN_PPM := $(BUILD)/screen.ppm
SCREEN_PNG := $(BUILD)/screen.png
# The boot runs every self-test before the prompt, and every headless target
# allows HEADLESS_SECONDS for it (`run-headless` always runs the whole time:
# the kernel halts instead of exiting). Measured on this host (12 cores, load
# 2 to 6), from QEMU's start to the prompt: 13.3 to 13.5 s with SMP=4 and
# 14.4 to 15.1 s with SMP=1, the slowest configuration; at load 5 to 9 (other
# jobs on the host) 13.4 to 16.8 s and 17.2 to 19.0 s. 40 s is twice the
# slowest of those 19.0 s and 2.6 times the 15.1 s of the quieter host.
# (With SMP=1 the boot took 35 s until `threadtest unmap-read` stopped
# waiting for a second processor.)
HEADLESS_SECONDS ?= 40

# Every kernel source file. Listing them makes `make` rebuild when any changes.
IGNIS_SOURCES := $(sort $(shell find kernel/src -name '*.ign'))
IGNIS_OBJECT := $(BUILD)/ignis/user/obj/kernel.o

# The user programs. Each NAME is an Ignis project in user/NAME whose ignis.toml
# writes its object to build/user/NAME and picks a library flavour with
# `std_path` (../lib/linux or ../lib/native). It is linked with that flavour's
# entry stub user/lib/FLAVOUR/start.S and shipped in the initramfs as
# /bin/NAME. A Linux program is also linked with user/lib/linux/thread.S,
# the `clone` trampoline of `std::thread`: every Linux program gets it, a
# few dozen bytes, so that importing the module is all a program does.
USER_PROGRAMS := hello fstest mmtest disktest nativetest stress threadtest sh cat ls touch mkdir rm rmdir pwd reboot shutdown sync
USER_ELFS := $(patsubst %,$(BUILD)/user/%.elf,$(USER_PROGRAMS))
USER_LIB_SOURCES := $(shell find user/lib -name '*.ign' -o -name '*.toml' -o -name '*.S')
USER_STARTS := $(BUILD)/user/start-linux.o $(BUILD)/user/start-native.o $(BUILD)/user/thread-linux.o

# The library flavour of program $(1): native when its std_path names it.
flavour = $(if $(shell grep -s 'lib/native' user/$(1)/ignis.toml),native,linux)

# The objects linked after the entry stub of flavour $(1).
flavour_objects = $(if $(filter linux,$(1)),$(BUILD)/user/thread-linux.o)

# The initramfs: the files under initramfs/ plus the user programs in /bin,
# packed as a ustar archive that Limine loads as the module `initramfs`.
# Owner, group and times are fixed so the archive depends only on the files.
INITRAMFS_DIR := $(BUILD)/initramfs
INITRAMFS := $(BUILD)/initramfs.tar
INITRAMFS_FILES := $(shell find initramfs -type f)

# Assembles the `.S` files. `ASFLAGS` use the kernel code model so symbol
# addresses match what the Ignis-generated C expects.
CLANG ?= clang
ASM_SOURCES := $(sort $(shell find kernel/src -name '*.S'))
ASM_OBJECTS := $(patsubst kernel/src/%.S,$(BUILD)/asm/%.o,$(ASM_SOURCES))
ASFLAGS := --target=x86_64-unknown-none -mcmodel=kernel -fno-pic -fno-pie -c

# Kernel link flags. `max-page-size=0x1000` makes `CONSTANT(MAXPAGESIZE)` in the
# linker script 4 KiB, so the segment boundaries are page aligned.
# `--build-id=none` leaves out the build-id note and `-z noexecstack` marks the
# stack non-executable.
LDFLAGS := -m elf_x86_64 -nostdlib -static --no-dynamic-linker \
	-z max-page-size=0x1000 -z noexecstack --build-id=none -T kernel/linker.ld

# q35 machine, KVM when available and software emulation otherwise, the `max`
# CPU model (every feature the host or the emulator has, SMEP and SMAP among
# them; the default qemu64 model has neither) and 256 MiB of RAM.
# OVMF is attached as two pflash drives (firmware code read-only, variables
# writable) and the boot image as a raw disk. `make run` and `make powertest`
# use these, so `reboot` resets the machine.
# Processors QEMU emulates; every automated target runs with them.
SMP ?= 4

# The scratch disk: 1 MiB of zeros, recreated before every boot, attached as
# a modern virtio-blk device (no legacy interface) whose virtio serial reads
# `scratch`. Only a disk with that serial is ever written by a self-test.
# `make DISK=0 ...` boots without it, so the path without a disk stays tested.
# `make DISK=2 ...` adds a second disk, build/other.img: 1 MiB of random
# bytes, recreated before every boot, with serial `other`. No test may write
# it; `run-headless` checks that its sha256 is the same after the boot.
DISK ?= 1
SCRATCH_IMAGE := $(BUILD)/scratch.img
OTHER_IMAGE := $(BUILD)/other.img
OTHER_SUM := $(BUILD)/other.sha256
OTHER_DISK := -drive if=none,id=other,file=$(OTHER_IMAGE),format=raw \
	-device virtio-blk-pci,drive=other,disable-legacy=on,serial=other

# The data disk (storage S4, D1): a 64 MiB ext2 image seeded from
# build/diskroot, which scripts/mkdiskroot.py writes (D2). Revision 1, 4 KiB
# blocks, 128-byte inodes and only the `filetype` and `sparse_super`
# features. The UUID, the hash seed, the creation time
# (E2FSPROGS_FAKE_TIME) and the seeded tree's times and modes are fixed, so
# the image is the same byte for byte on every build. It is attached with
# serial `data` next to the scratch disk and rewritten before every boot, so
# no earlier run can leave state in it. The kernel mounts it read-write
# (storage S5): the self-tests write it, so `diskgate.sh check` requires
# `e2fsck -fn` to return 0 after every boot that attached it and `debugfs` to
# show the subtree `/dir/kept` that Tests::Writer leaves (names, sizes, links
# and bytes), and no longer an unchanged sha256 (S5 decision D9). The image
# also carries the programs `hello` and `fstest` (storage S6), copies of the
# ELF files of the initramfs that the kernel runs from /disk.
DATA_IMAGE := $(BUILD)/disk.img
DISKROOT := $(BUILD)/diskroot
DISKROOT_STAMP := $(BUILD)/diskroot.stamp
DATA_UUID := 6a1f0e2c-5d3b-4e8a-9c7f-1b2d3e4f5a60
DATA_HASH_SEED := 6a1f0e2c-5d3b-4e8a-9c7f-1b2d3e4f5a61
DATA_DISK := -drive if=none,id=data,file=$(DATA_IMAGE),format=raw \
	-device virtio-blk-pci,drive=data,disable-legacy=on,serial=data

# The disk gate, a no-op with DISK=0 (no data disk attached). DISK_CLEAN is
# the check that the superblock is marked clean, which only the sync of
# `reboot` and `shutdown` does.
DISK_CHECK := $(if $(filter 0,$(DISK)),true,ELF_DIR=$(BUILD)/user scripts/diskgate.sh check $(DATA_IMAGE))
DISK_CLEAN := $(if $(filter 0,$(DISK)),true,scripts/diskgate.sh clean $(DATA_IMAGE))

# The shelltest session copies a program to /disk, which the gate compares
# with the built ELF file.
DISK_CHECK_COPY := $(if $(filter 0,$(DISK)),true,ELF_DIR=$(BUILD)/user scripts/diskgate.sh check-copy $(DATA_IMAGE))

SCRATCH_DISK := $(if $(filter 0,$(DISK)),,-drive if=none,id=scratch,file=$(SCRATCH_IMAGE),format=raw \
	-device virtio-blk-pci,drive=scratch,disable-legacy=on,serial=scratch $(DATA_DISK)) $(if $(filter 2,$(DISK)),$(OTHER_DISK))

# The machine without the virtio disks, which `baddisktest` attaches itself.
QEMU_BASE := -machine q35,accel=kvm:tcg -cpu max -m 256M -smp $(SMP) \
	-drive if=pflash,unit=0,format=raw,readonly=on,file=$(OVMF_CODE) \
	-drive if=pflash,unit=1,format=raw,file=$(OVMF_VARS_COPY) \
	-drive format=raw,file=$(IMAGE)
QEMU_MACHINE := $(QEMU_BASE) $(SCRATCH_DISK)

# `baddisktest` (storage S4, D10): a data disk that is not the seeded image,
# build/bad.img (64 MiB of zeros, serial `data`), and then the scratch disk
# alone. Both boots must reach the prompt with the seeded-image self-tests
# skipped; bad.img must not change.
BAD_IMAGE := $(BUILD)/bad.img
BAD_SUM := $(BUILD)/bad.sha256
SCRATCH_ONLY := -drive if=none,id=scratch,file=$(SCRATCH_IMAGE),format=raw \
	-device virtio-blk-pci,drive=scratch,disable-legacy=on,serial=scratch
BAD_DISK := $(SCRATCH_ONLY) -drive if=none,id=data,file=$(BAD_IMAGE),format=raw \
	-device virtio-blk-pci,drive=data,disable-legacy=on,serial=data

# `journaltest` (storage S8, T2, D10): the seeded tree on an image with a jbd2
# journal (`has_journal`, 1024 blocks in inode 8), which the kernel mounts
# read-write and writes through transactions (`Ext2::Journal`). The suites of
# `run-headless` run on it as they do on the default image, with its own pinned
# UUID, `Tests::Seeded::JOURNAL_HIGH`, which must match JOURNAL_UUID or the
# self-tests that need the image skip and the target fails.
# `journalextenttest` does the same on an image made with extents and a journal
# (JOURNAL_EXTENT_UUID, `Tests::Seeded::JOURNAL_EXTENT_HIGH`).
JOURNAL_IMAGE := $(BUILD)/journal.img
JOURNAL_UUID := 6a1f0e2c-5d3b-4e8a-9c7f-1b2d3e4f5a66
JOURNAL_EXTENT_UUID := 6a1f0e2c-5d3b-4e8a-9c7f-1b2d3e4f5a67
JOURNAL_DISK := $(SCRATCH_ONLY) -drive if=none,id=data,file=$(JOURNAL_IMAGE),format=raw \
	-device virtio-blk-pci,drive=data,disable-legacy=on,serial=data

# `commitreplaytest` (storage S8, T2): the journaled image with a UUID of its
# own, CRASH_UUID, which `Tests::Seeded::CRASH_HIGH` must match. No seeded
# self-test runs on it: `Tests::Commit::runCrash` makes changes, stops the
# machine after step 2 of their commit and halts, and the second boot finds
# them after the replay of the mount.
CRASH_UUID := 6a1f0e2c-5d3b-4e8a-9c7f-1b2d3e4f5a68
CRASH_IMAGE := $(BUILD)/crash.img
CRASH_DISK := $(SCRATCH_ONLY) -drive if=none,id=data,file=$(CRASH_IMAGE),format=raw \
	-device virtio-blk-pci,drive=data,disable-legacy=on,serial=data

# `commitcrashtest` and `commitkilltest` (storage S8, T4) use the same image and
# UUID. COMMIT_CRASH_CASES are `STEP:TAGS:WORKLOAD` for `journalgate.sh
# commitcrashbuild`: the stop (1 to 4 the steps of a commit, 5 the middle of the
# in-place writes), the tags to a descriptor block (0 the default) and `escape`
# for a transaction that logs a block starting with the jbd2 magic. The kill loop
# starts the kernel with a second disk, whose serial is `kill`, which makes it run
# a workload for ever; the host kills QEMU KILL_DELAY seconds after the workload
# says it started, with a delay that is a fixed function of the round number
# (0.15 to 3.25 s), for KILL_ROUNDS rounds on one image.
COMMIT_CRASH_CASES ?= 1:0:plain 2:0:plain 5:0:plain 3:0:plain 4:0:plain 2:0:escape 5:0:escape 2:3:plain 3:3:plain
KILL_ROUNDS ?= 6
KILL_IMAGE := $(BUILD)/kill.img
KILL_DISK := -drive if=none,id=kill,file=$(KILL_IMAGE),format=raw \
	-device virtio-blk-pci,drive=kill,disable-legacy=on,serial=kill

# `replaytest` (storage S8, T1): scripts/journalgate.sh builds one image per
# case (a pending journal with committed, revoked, escaped, wrapped and
# uncommitted transactions, and the journals the kernel must refuse), boots
# each as the data disk until the shell prompt and checks the image and the
# boot log. Each case has a UUID of its own, REPLAY_UUID with the case's number
# added to its last byte, which no self-test knows, so only the mount and the
# suites that need no seeded image run. `make replaytest CASES="replay clean"`
# runs only those cases.
REPLAY_IMAGE := $(BUILD)/replay.img
CASES ?= $(shell scripts/journalgate.sh cases)
REPLAY_UUID := 6a1f0e2c-5d3b-4e8a-9c7f-1b2d3e4f5a
REPLAY_DISK := $(SCRATCH_ONLY) -drive if=none,id=data,file=$(REPLAY_IMAGE),format=raw \
	-device virtio-blk-pci,drive=data,disable-legacy=on,serial=data

# `orphancrashtest` (storage S8, T3): `scripts/journalgate.sh orphancrashbuild`
# makes, for each of CRASH_CASES, the journaled image (or the one with extents,
# with the prefix `extent:`) with ORPHAN_UUID, which `Tests::Seeded::ORPHAN_HIGH`
# must match, and the file /case, `OPERATION STEP SKIP`. The first boot
# (`Tests::Orphans::runCrash`) removes or cuts /huge in transactions of 100
# blocks and stops the commit after step STEP of the commit that follows SKIP
# others; the host reads the journal that leaves, copies the image, and the
# second boot's mount finishes the orphan list. The gate requires the journal
# empty, `e2fsck -fn` 0 and the free counts, bitmaps and files of what
# `e2fsck -fy` makes of the copy.
ORPHAN_UUID := 6a1f0e2c-5d3b-4e8a-9c7f-1b2d3e4f5a69
ORPHAN_IMAGE := $(BUILD)/orphan.img
CRASH_CASES ?= unlink:1:0 unlink:2:0 unlink:3:3 unlink:4:5 truncate:2:2 truncate:3:4 truncate:1:3 extent:unlink:2:6 extent:truncate:3:3
ORPHAN_DISK := $(SCRATCH_ONLY) -drive if=none,id=data,file=$(ORPHAN_IMAGE),format=raw \
	-device virtio-blk-pci,drive=data,disable-legacy=on,serial=data

# `orphantest` (storage S8, T3): scripts/journalgate.sh builds one image per
# case of ORPHAN_CASES (an orphan list of a truncated and a removed inode, with
# and without extents; lists the mount must refuse; a list on a read-only mount),
# boots each as the data disk and checks the image and the boot log. The cases
# take the UUID REPLAY_UUID with the case's number added to 0x90, which no
# self-test knows.
ORPHAN_CASES ?= $(shell scripts/journalgate.sh orphancases)

# `compattest` (storage S5, D14 and D15): an image with features the writer
# does not model, `dir_index` (a directory with an htree index) and `ext_attr`
# (files that carry extended attributes, some sharing a block), which the
# kernel changes and `e2fsck -fn` must still accept. scripts/compatgate.sh
# builds it, boots it and checks it. The kernel runs `disktest compat` only
# on a disk with COMPAT_UUID (superblock bytes 104-119), so it must match
# Tests::Seeded::COMPAT_HIGH; if it does not the run never happens and the
# target fails.
COMPAT_IMAGE := $(BUILD)/compat.img
COMPAT_UUID := 6a1f0e2c-5d3b-4e8a-9c7f-1b2d3e4f5a62
FOREIGN_IMAGE := $(BUILD)/foreign.img
FOREIGN_UUID := 6a1f0e2c-5d3b-4e8a-9c7f-1b2d3e4f5a63
COMPAT_DISK := $(SCRATCH_ONLY) -drive if=none,id=data,file=$(COMPAT_IMAGE),format=raw \
	-device virtio-blk-pci,drive=data,disable-legacy=on,serial=data
FOREIGN_DISK := $(SCRATCH_ONLY) -drive if=none,id=data,file=$(FOREIGN_IMAGE),format=raw \
	-device virtio-blk-pci,drive=data,disable-legacy=on,serial=data

# `extenttest` (storage S7, D9): the seeded tree on an image made with
# `-O extent`, plus /dir/extents/ (a file with 13 extents, so a root that
# points at a leaf block; one with 2000, a tree of depth 2; one with unwritten
# extents), whose presence is the mark that gives disktest the block counts of
# this format. scripts/extentgate.sh builds and checks it. The kernel mounts it
# read-write and writes extent trees, so only the file system's consistency
# (`diskgate.sh`: `e2fsck -fn` and the files the tests left) and the host's
# view of the extents are checked, and `Tests::Seeded::EXTENT_HIGH` must match
# EXTENT_UUID, or the self-tests that need the image skip and the target fails.
EXTENT_IMAGE := $(BUILD)/extent.img
EXTENT_UUID := 6a1f0e2c-5d3b-4e8a-9c7f-1b2d3e4f5a64
EXTENT_DISK := $(SCRATCH_ONLY) -drive if=none,id=data,file=$(EXTENT_IMAGE),format=raw \
	-device virtio-blk-pci,drive=data,disable-legacy=on,serial=data

# `mixedtest` (storage S7, D2): an image made without `extent` and converted
# with `tune2fs -O extent` (scripts/extentgate.sh mixed-build), whose files
# are indirect: the kernel appends to and cuts an indirect file there and
# makes files with extents next to it, `Tests::ExtentWriter::checkMixed`.
# `Tests::Seeded::MIXED_HIGH` must match MIXED_UUID.
MIXED_IMAGE := $(BUILD)/mixed.img
MIXED_UUID := 6a1f0e2c-5d3b-4e8a-9c7f-1b2d3e4f5a65
MIXED_DISK := $(SCRATCH_ONLY) -drive if=none,id=data,file=$(MIXED_IMAGE),format=raw \
	-device virtio-blk-pci,drive=data,disable-legacy=on,serial=data

# The automated runs add -no-reboot: QEMU exits instead of resetting, so a
# triple fault ends the run instead of rebooting in a loop.
QEMU_FLAGS := $(QEMU_MACHINE) -no-reboot

# User program link flags, the same as the kernel's with `user/user.ld`.
USER_LDFLAGS := -m elf_x86_64 -nostdlib -static --no-dynamic-linker \
	-z max-page-size=0x1000 -z noexecstack --build-id=none -T user/user.ld

# Targets that name an action, not a file. `make` with no target builds
# `all`, the boot image.
.PHONY: all kernel user esp image scratch datadisk run run-headless baddisktest journaltest journalextenttest journaltwobootest commitreplaytest commitcrashtest commitkilltest replaytest orphantest orphancrashtest compattest extenttest extenttwobootest mixedtest twobootest screenshot keytest shelltest powertest font clean

all: image

kernel: $(KERNEL)

# One Ignis invocation compiles the whole kernel to C and then to an object.
$(IGNIS_OBJECT): $(IGNIS_SOURCES) ignis.toml
	$(IGNIS) build

user: $(USER_ELFS)

# The entry stub of a library flavour (`_start`).
$(BUILD)/user/start-%.o: user/lib/%/start.S
	@mkdir -p $(dir $@)
	$(CLANG) --target=x86_64-unknown-none -fno-pic -fno-pie -c -o $@ $<

# The thread trampoline of a library flavour (`ignis_thread_clone`).
$(BUILD)/user/thread-%.o: user/lib/%/thread.S
	@mkdir -p $(dir $@)
	$(CLANG) --target=x86_64-unknown-none -fno-pic -fno-pie -c -o $@ $<

# One user program: compile its Ignis project, then link its object after the
# entry stub of its flavour. The second expansion lists the program's own
# sources.
.SECONDEXPANSION:
$(BUILD)/user/%.elf: $$(shell find user/$$* -name '*.ign' -o -name '*.toml') $(USER_LIB_SOURCES) $(USER_STARTS) user/user.ld
	cd user/$* && $(IGNIS) build
	$(LD) $(USER_LDFLAGS) -o $@ $(BUILD)/user/start-$(call flavour,$*).o $(call flavour_objects,$(call flavour,$*)) $(BUILD)/user/$*/user/obj/$*.o

# Packs initramfs/ and the user programs (as /bin/NAME) into the archive.
$(INITRAMFS): $(INITRAMFS_FILES) $(USER_ELFS)
	rm -rf $(INITRAMFS_DIR)
	mkdir -p $(INITRAMFS_DIR)/bin
	cp -R initramfs/. $(INITRAMFS_DIR)/
	for program in $(USER_PROGRAMS); do cp $(BUILD)/user/$$program.elf $(INITRAMFS_DIR)/bin/$$program; done
	tar --format=ustar --owner=0 --group=0 --numeric-owner --mtime=@0 --sort=name \
		-cf $@ -C $(INITRAMFS_DIR) .

# Assembles one `.S` file.
$(BUILD)/asm/%.o: kernel/src/%.S
	@mkdir -p $(dir $@)
	$(CLANG) $(ASFLAGS) -o $@ $<

# Links the Ignis object and the assembly objects with the kernel linker
# script.
$(KERNEL): $(IGNIS_OBJECT) $(ASM_OBJECTS) kernel/linker.ld
	$(LD) $(LDFLAGS) -o $@ $(IGNIS_OBJECT) $(ASM_OBJECTS)

# Lays out the EFI System Partition tree: the Limine EFI binary at the removable
# media path firmware boots from, Limine's configuration, the kernel and the
# initramfs.
esp: $(KERNEL) $(INITRAMFS) boot/limine.conf
	@test -n "$(LIMINE_DIR)" || { echo "LIMINE_DIR is not set; run inside nix develop" >&2; exit 1; }
	rm -rf $(ESP)
	mkdir -p $(ESP)/EFI/BOOT
	cp $(LIMINE_DIR)/BOOTX64.EFI $(ESP)/EFI/BOOT/BOOTX64.EFI
	cp boot/limine.conf $(ESP)/EFI/BOOT/limine.conf
	cp $(KERNEL) $(ESP)/kernel.elf
	cp $(INITRAMFS) $(ESP)/initramfs.tar

image: $(IMAGE)

# Writes the 64 MiB FAT32 image with `mformat` and `mcopy`, without needing
# root or a loop device.
$(IMAGE): esp
	rm -f $@
	truncate -s 64M $@
	mformat -i $@ -F -v IGNIOS ::
	mcopy -i $@ -s $(ESP)/EFI ::/
	mcopy -i $@ $(ESP)/kernel.elf ::/kernel.elf
	mcopy -i $@ $(ESP)/initramfs.tar ::/initramfs.tar

# A private copy of the firmware variable store, so firmware writes never touch
# the read-only Nix store file.
$(OVMF_VARS_COPY):
	@test -n "$(OVMF_VARS)" || { echo "OVMF_VARS is not set; run inside nix develop" >&2; exit 1; }
	@mkdir -p $(BUILD)
	install -m 644 $(OVMF_VARS) $@

# Writes a fresh scratch disk image, and with DISK=2 a fresh other disk and
# its sha256. Phony, so every boot starts from zeros.
scratch:
	@mkdir -p $(BUILD)
	rm -f $(SCRATCH_IMAGE)
	truncate -s 1M $(SCRATCH_IMAGE)
	$(if $(filter 2,$(DISK)),head -c 1048576 /dev/urandom > $(OTHER_IMAGE) && sha256sum $(OTHER_IMAGE) > $(OTHER_SUM))

# The seeded tree of the data disk, rewritten when its generator or one of
# its programs changes: `hello` and `fstest`, byte for byte the ELF files
# the initramfs carries (storage S6).
DISKROOT_PROGRAMS := hello fstest
DISKROOT_ELFS := $(patsubst %,$(BUILD)/user/%.elf,$(DISKROOT_PROGRAMS))

$(DISKROOT_STAMP): scripts/mkdiskroot.py $(DISKROOT_ELFS)
	@mkdir -p $(BUILD)
	python3 scripts/mkdiskroot.py $(DISKROOT) $(DISKROOT_ELFS)
	touch $@

# Writes the data disk from the seeded tree. Phony, so every boot starts
# from the same image; nothing with DISK=0. mke2fs zeroes the tail of a
# file's last block, so the reader's zero fill would go untested: bytes
# 21-4095 of hello.txt's only block are then set to 0xAA (outside the file,
# so e2fsck still passes), and disktest checks that a mapping shows zeros.
# The kernel tests recognize the image by DATA_UUID (superblock bytes
# 104-119), so it must match Tests::Seeded::UUID.
datadisk: $(DISKROOT_STAMP)
	$(if $(filter 0,$(DISK)),,rm -f $(DATA_IMAGE) && E2FSPROGS_FAKE_TIME=0 mke2fs -q -t ext2 -b 4096 -I 128 \
		-O none,filetype,sparse_super -U $(DATA_UUID) -E root_owner=0:0,hash_seed=$(DATA_HASH_SEED) \
		-d $(DISKROOT) -F $(DATA_IMAGE) 64M \
		&& block=$$(debugfs -R 'blocks /hello.txt' $(DATA_IMAGE) 2> /dev/null | tr -d ' ') \
		&& test -n "$$block" \
		&& head -c 4075 /dev/zero | tr '\000' '\252' \
			| dd of=$(DATA_IMAGE) bs=1 seek=$$((block * 4096 + 21)) conv=notrunc status=none)

# Opens a QEMU window. The serial port is connected to the terminal.
run: $(IMAGE) $(OVMF_VARS_COPY) scratch datadisk
	$(QEMU) $(QEMU_MACHINE) -serial stdio

# Boots without a display for HEADLESS_SECONDS, then checks the serial log:
# the boot banner, the prompt, and the i64 minimum the hello program prints
# (it cannot check its own output). The kernel halts instead of exiting, so
# the timeout is the normal end.
run-headless: $(IMAGE) $(OVMF_VARS_COPY) scratch datadisk
	rm -f $(SERIAL_LOG)
	timeout $(HEADLESS_SECONDS) $(QEMU) $(QEMU_FLAGS) -display none \
		-serial file:$(SERIAL_LOG) || test $$? -eq 124
	cat $(SERIAL_LOG)
	$(DISK_CHECK)
	if [ "$(DISK)" = 2 ]; then \
		sha256sum -c --quiet $(OTHER_SUM) \
			&& grep -q '^virtio: blk [0-9a-f:.]* capacity 2048 sectors, serial "other", features version_1 flush, ' $(SERIAL_LOG); \
	fi
	grep -q 'IgniOS booting' $(SERIAL_LOG)
	grep -q '^ IgniOS ' $(SERIAL_LOG)
	grep -q '^> ' $(SERIAL_LOG)
	grep -q '^i64 minimum = -9223372036854775808[^0-9]' $(SERIAL_LOG)
	grep -q '^argv: hello one two[^ ]' $(SERIAL_LOG)
	grep -q '^user: nativetest passed' $(SERIAL_LOG)
	grep -q '^user: stress passed' $(SERIAL_LOG)
	grep -q '^memory: demand paging self-test ok' $(SERIAL_LOG)
	grep -q '^vfs: page cache self-test ok' $(SERIAL_LOG)
	grep -q '^memory: file mapping self-test ok' $(SERIAL_LOG)
	grep -q '^proc: program image self-test ok' $(SERIAL_LOG)
	grep -q '^smp: $(SMP) processors\? online' $(SERIAL_LOG)
	grep -q '^smp: reschedule self-test ok\|^smp: self-test skipped' $(SERIAL_LOG)
	grep -q '^smp: spinlock stress ok\|^smp: self-test skipped' $(SERIAL_LOG)
	grep -q '^smp: mutex stress ok\|^smp: self-test skipped' $(SERIAL_LOG)
	grep -q '^proc: thread lifetime self-test ok' $(SERIAL_LOG)
	grep -q '^proc: process end self-test ok' $(SERIAL_LOG)
	grep -q '^memory: concurrent fault self-test ok' $(SERIAL_LOG)
	grep -q '^proc: user copy lock self-test ok' $(SERIAL_LOG)
	grep -q '^shootdown: self-test ok\|^shootdown: self-test skipped' $(SERIAL_LOG)
	grep -q '^user: mmtest passed.*no TLB shootdown was sent' $(SERIAL_LOG)
	grep -q '^user: clone made a thread with the parent.s registers' $(SERIAL_LOG)
	grep -q '^user: futex WAIT and WAKE between threads' $(SERIAL_LOG)
	grep -q '^user: threadtest passed' $(SERIAL_LOG)
	grep -q '^user: threadtest eagain passed' $(SERIAL_LOG)
	grep -q '^proc: reap self-test ok' $(SERIAL_LOG)
	grep -q '^files: open file borrow self-test ok' $(SERIAL_LOG)
	grep -q '^locks: spinlock self-test ok' $(SERIAL_LOG)
	grep -q '^locks: mutex and wait queue self-test ok' $(SERIAL_LOG)
	grep -q '^locks: scratch self-test ok' $(SERIAL_LOG)
	grep -q '^locks: wake token self-test ok' $(SERIAL_LOG)
	grep -q '^locks: vfs self-test ok' $(SERIAL_LOG)
	grep -q '^pci: [0-9][0-9]* functions' $(SERIAL_LOG)
	grep -q '^pci: [0-9a-f:.]* [0-9a-f]*:[0-9a-f]* class 06\.00\.' $(SERIAL_LOG)
	if [ "$(DISK)" = 0 ]; then \
		grep -q '^pci: self-test ok, no virtio-blk device present' $(SERIAL_LOG) && ! grep -q '1af4:1042' $(SERIAL_LOG) \
			&& grep -q '^virtio: no virtio-blk device found' $(SERIAL_LOG) \
			&& grep -q '^virtio: block self-test skipped, no scratch disk' $(SERIAL_LOG) \
			&& grep -q '^blocks: self-test skipped, no scratch disk' $(SERIAL_LOG) \
			&& grep -q '^ext2: self-test skipped, no data disk' $(SERIAL_LOG) \
			&& grep -q '^extents: self-test ok, roots, holes, unwritten extents and every corruption of a root answered with a status, no trees on the scratch disk' $(SERIAL_LOG) \
			&& grep -q '^extents: writer self-test ok, joins and splits in memory, no trees on the scratch disk' $(SERIAL_LOG) \
			&& grep -q '^writer: self-test skipped, no data disk' $(SERIAL_LOG) \
			&& grep -q '^vfs: no data disk, nothing mounted at /disk' $(SERIAL_LOG) \
			&& grep -q '^eviction: self-test skipped, nothing mounted at /disk' $(SERIAL_LOG) \
			&& grep -q '^virtio: remote wake self-test skipped, no scratch disk' $(SERIAL_LOG) \
			&& grep -q '^disk program: self-test skipped, nothing mounted at /disk' $(SERIAL_LOG) \
			&& grep -q '^disk mapping: self-test skipped, nothing mounted at /disk' $(SERIAL_LOG) \
			&& ! grep -q '^user: writable shared mappings of disk files' $(SERIAL_LOG) \
			&& ! grep -q '^user: programs on /disk' $(SERIAL_LOG) \
			&& grep -q '^user: disktest passed, no /disk without a data disk' $(SERIAL_LOG); \
	else \
		grep -q '^pci: [0-9a-f:.]* 1af4:1042 class 01\.00\.' $(SERIAL_LOG) && grep -q '^pci: self-test ok, virtio-blk checked' $(SERIAL_LOG) \
			&& grep -q '^virtio: blk [0-9a-f:.]* capacity 2048 sectors, serial "scratch", features version_1 flush, interrupt gsi [0-9]* vector 0x34' $(SERIAL_LOG) \
			&& grep -q '^virtio: block self-test ok, 64 sectors written and read back' $(SERIAL_LOG) \
			&& grep -q '^virtio: block interrupt self-test ok, [0-9]* interrupts for 16 requests, [0-9]* woke a parked waiter, [0-9]* extra reads' $(SERIAL_LOG) \
			&& grep -q '^virtio: block polling self-test ok' $(SERIAL_LOG) \
			&& grep -q '^virtio: block delayed completion self-test ok' $(SERIAL_LOG) \
			&& ! grep -q 'request timed out' $(SERIAL_LOG) \
			&& grep -q '^virtio: block broken disk self-test ok' $(SERIAL_LOG) \
			&& grep -q '^virtio: remote wake self-test \(ok, [0-9]* waiters parked on another processor woke\|skipped, one processor\)' $(SERIAL_LOG) \
			&& grep -q '^virtio: blk [0-9a-f:.]* capacity 131072 sectors, serial "data", features version_1 flush, ' $(SERIAL_LOG) \
			&& grep -q '^blocks: self-test ok, 16 blocks read back, 300 data blocks through 256 entries, ext2 magic on the data disk' $(SERIAL_LOG) \
			&& grep -q '^ext2: self-test ok, 11 root entries, hello.txt, dir/sub/note.txt, big and huge through the double indirect block, 4 superblocks refused or read-only' $(SERIAL_LOG) \
			&& grep -q '^extents: self-test ok, roots, holes, unwritten extents, trees of depth 1 to 5 and every corruption answered with a status' $(SERIAL_LOG) \
			&& ! grep -q '^extents: image self-test' $(SERIAL_LOG) \
			&& grep -q '^extents: writer self-test ok, joins, splits and growth in memory and on the scratch disk to depth 5, cuts, NO_SPACE rolled back' $(SERIAL_LOG) \
			&& ! grep -q '^extents: image writer self-test' $(SERIAL_LOG) \
			&& grep -q '^writer: self-test ok, allocators, a file through the double indirect range and back to 0, NO_SPACE, 4 groups, directory records, create, mkdir, unlink, rmdir, /dir/kept left' $(SERIAL_LOG) \
			&& grep -q '^vfs: mounted ext2 at /disk, 16384 blocks, read-write' $(SERIAL_LOG) \
			&& grep -q '^mount: self-test ok' $(SERIAL_LOG) \
			&& grep -q '^eviction: self-test ok, a lowered limit held' $(SERIAL_LOG) \
			&& grep -q '^disk program: self-test ok, two spaces of /disk/fstest share their text frames' $(SERIAL_LOG) \
			&& grep -q '^disk mapping: self-test ok, a page is not writable before its first store' $(SERIAL_LOG) \
			&& grep -q '^user: writable shared mappings of disk files reach the disk: stores in the direct, single and double indirect ranges' $(SERIAL_LOG) \
			&& grep -q '^user: disktest passed' $(SERIAL_LOG) \
			&& grep -q '^user: a page fault that failed on the disk ended the process with SIGBUS (135)' $(SERIAL_LOG) \
			&& grep -q '^user: programs on /disk ran as those of /bin do: hello and fstest from the image, a copy before' $(SERIAL_LOG); \
	fi
	grep -q '^user: [1-9][0-9]* interrupts from ring 3 with RFLAGS.AC set ran their handlers with AC clear' $(SERIAL_LOG)

# Boots without a display until the console prompt appears on COM1, then
# saves the framebuffer to build/screen.ppm and build/screen.png.
screenshot: $(IMAGE) $(OVMF_VARS_COPY) scratch datadisk
	scripts/screenshot.sh $(SERIAL_LOG) $(SCREEN_PPM) $(HEADLESS_SECONDS) -- \
		$(QEMU) $(QEMU_FLAGS) -display none -serial file:$(SERIAL_LOG)
	$(DISK_CHECK)
	pnmtopng $(SCREEN_PPM) > $(SCREEN_PNG)
	@echo "wrote $(SCREEN_PNG)"

# Boots twice without the seeded data disk (D10): with build/bad.img (zeros,
# serial `data`) the mount must refuse it and the seeded-image self-tests
# skip; with the scratch disk alone there is no data disk. Both reach the
# prompt, and bad.img is byte for byte unchanged.
baddisktest: $(IMAGE) $(OVMF_VARS_COPY) scratch
	rm -f $(BAD_IMAGE) $(SERIAL_LOG)
	truncate -s 64M $(BAD_IMAGE)
	sha256sum $(BAD_IMAGE) > $(BAD_SUM)
	timeout $(HEADLESS_SECONDS) $(QEMU) $(QEMU_BASE) $(BAD_DISK) -no-reboot -display none \
		-serial file:$(SERIAL_LOG) || test $$? -eq 124
	cat $(SERIAL_LOG)
	sha256sum -c --quiet $(BAD_SUM)
	grep -q '^vfs: nothing mounted at /disk, the data disk no ext2 magic' $(SERIAL_LOG)
	grep -q '^blocks: self-test skipped, the data disk is not the seeded image' $(SERIAL_LOG)
	grep -q '^ext2: self-test skipped, the data disk is not the seeded image' $(SERIAL_LOG)
	grep -q '^writer: self-test skipped, the data disk is not the seeded image' $(SERIAL_LOG)
	grep -q '^mount: self-test skipped, nothing mounted at /disk' $(SERIAL_LOG)
	grep -q '^user: disktest skipped, the data disk is not the seeded image' $(SERIAL_LOG)
	grep -q '^> ' $(SERIAL_LOG)
	rm -f $(SERIAL_LOG)
	truncate -s 0 $(SCRATCH_IMAGE) && truncate -s 1M $(SCRATCH_IMAGE)
	timeout $(HEADLESS_SECONDS) $(QEMU) $(QEMU_BASE) $(SCRATCH_ONLY) -no-reboot -display none \
		-serial file:$(SERIAL_LOG) || test $$? -eq 124
	cat $(SERIAL_LOG)
	grep -q '^vfs: no data disk' $(SERIAL_LOG)
	grep -q '^blocks: self-test skipped, no data disk' $(SERIAL_LOG)
	grep -q '^ext2: self-test skipped, no data disk' $(SERIAL_LOG)
	grep -q '^writer: self-test skipped, no data disk' $(SERIAL_LOG)
	grep -q '^user: disktest passed, no /disk without a data disk' $(SERIAL_LOG)
	grep -q '^> ' $(SERIAL_LOG)

# Boots headless, types a key sequence through the QEMU monitor once the
# prompt appears, checks the echo in the serial log and saves the screen to
# build/screen.png.
keytest: $(IMAGE) $(OVMF_VARS_COPY) scratch datadisk
	scripts/keytest.sh $(SERIAL_LOG) $(SCREEN_PPM) $(HEADLESS_SECONDS) -- \
		$(QEMU) $(QEMU_FLAGS) -display none -serial file:$(SERIAL_LOG)
	$(DISK_CHECK)
	pnmtopng $(SCREEN_PPM) > $(SCREEN_PNG)
	@echo "wrote $(SCREEN_PNG)"

# Boots without a display, types a shell session (cat, ls, touch, mkdir,
# pipes, redirections and their errors) through the QEMU monitor and checks the serial log.
shelltest: $(IMAGE) $(OVMF_VARS_COPY) scratch datadisk
	scripts/shelltest.sh $(SERIAL_LOG) $(HEADLESS_SECONDS) -- \
		$(QEMU) $(QEMU_FLAGS) -display none -serial file:$(SERIAL_LOG)
	$(DISK_CHECK)
	$(DISK_CHECK_COPY)

# Boots without a display and without -no-reboot, types `reboot`, waits for
# the second boot, types `shutdown` and checks that QEMU exits by itself. With
# the data disk the first boot also writes a tree on it (`disktest persist`),
# which `reboot` syncs, and the second boot finds it, checks every byte and
# removes it; the disk is consistent and marked clean at the end.
powertest: $(IMAGE) $(OVMF_VARS_COPY) scratch datadisk
	POWERTEST_DISK=$(DISK) scripts/powertest.sh $(SERIAL_LOG) $(HEADLESS_SECONDS) -- \
		$(QEMU) $(QEMU_MACHINE) -display none -serial file:$(SERIAL_LOG)
	$(DISK_CHECK)
	$(DISK_CLEAN)

# Boots QEMU twice on the same data disk image (storage S5, D9): the first
# boot writes a tree and shuts down through the `shutdown` call, the second
# finds it from the disk, checks every byte, removes it and shuts down.
# `e2fsck -fn` returns 0 and the superblock is clean after each boot. The data
# disk is not rebuilt between them; it needs the data disk, so there is no
# DISK=0 form.
twobootest: $(IMAGE) $(OVMF_VARS_COPY) scratch datadisk
	@test "$(DISK)" != 0 || { echo "twobootest needs the data disk" >&2; exit 1; }
	ELF_DIR=$(BUILD)/user scripts/twoboottest.sh $(SERIAL_LOG) $(HEADLESS_SECONDS) $(DATA_IMAGE) -- \
		$(QEMU) $(QEMU_MACHINE) -display none -serial file:$(SERIAL_LOG)
	cat $(SERIAL_LOG).first $(SERIAL_LOG) | grep -q '^vfs: mounted ext2 at /disk, 16384 blocks, read-write'
	grep -q '^writer: self-test ok' $(SERIAL_LOG).first
	grep -q '^writer: self-test ok' $(SERIAL_LOG)
	grep -q '^user: disktest passed' $(SERIAL_LOG)

# Boots the journaled image of `scripts/journalgate.sh rwbuild` (storage S8, T2,
# D10): the kernel mounts it read-write, journals every change of its metadata
# and runs the suites of `run-headless` on it. After the boot (ended by the
# timeout, not a shutdown) the host requires `e2fsck -fn` to return 0, the
# files the tests left (`diskgate.sh`), and a journal that is empty, with
# `RECOVER` clear (`journalgate.sh rwcheck`): the last commit was checkpointed.
journaltest: $(IMAGE) $(OVMF_VARS_COPY) scratch $(DISKROOT_STAMP)
	rm -f $(JOURNAL_IMAGE) $(SERIAL_LOG)
	scripts/journalgate.sh rwbuild $(JOURNAL_IMAGE) $(JOURNAL_UUID) $(DATA_HASH_SEED) $(DISKROOT)
	timeout $(HEADLESS_SECONDS) $(QEMU) $(QEMU_BASE) $(JOURNAL_DISK) -no-reboot -display none \
		-serial file:$(SERIAL_LOG) || test $$? -eq 124
	cat $(SERIAL_LOG)
	ELF_DIR=$(BUILD)/user scripts/diskgate.sh check $(JOURNAL_IMAGE)
	scripts/journalgate.sh rwcheck $(JOURNAL_IMAGE)
	grep -q '^vfs: mounted ext2 at /disk, 16384 blocks, read-write' $(SERIAL_LOG)
	! grep -q '^vfs: /disk is read-only' $(SERIAL_LOG)
	! grep -q '^ext2: journal recovered' $(SERIAL_LOG)
	grep -q '^blocks: self-test ok, ' $(SERIAL_LOG)
	grep -q '^ext2: self-test ok, 11 root entries, hello.txt, dir/sub/note.txt, big and huge through the double indirect block, 4 superblocks refused or read-only' $(SERIAL_LOG)
	grep -q '^journal: self-test ok, ' $(SERIAL_LOG)
	grep -q '^commit: self-test ok, steps 1 and 2 as the replay reads them, escape, 3 descriptor blocks, frozen blocks, the held disk and a transaction that does not fit' $(SERIAL_LOG)
	grep -q '^commit: mounted self-test ok, data on the disk and metadata in the journal after step 1, in place and the journal empty after the commit, no room is IO and writes nothing' $(SERIAL_LOG)
	grep -q '^orphans: self-test ok, no operation above [0-9]* dirty blocks, ' $(SERIAL_LOG)
	! grep -q '^ext2: orphan list' $(SERIAL_LOG)
	grep -q '^mount: self-test ok' $(SERIAL_LOG)
	grep -q '^eviction: self-test ok, a lowered limit held' $(SERIAL_LOG)
	grep -q '^disk program: self-test ok, two spaces of /disk/fstest share their text frames' $(SERIAL_LOG)
	grep -q '^disk mapping: self-test ok, a page is not writable before its first store' $(SERIAL_LOG)
	grep -q '^user: writable shared mappings of disk files reach the disk: stores in the direct, single and double indirect ranges' $(SERIAL_LOG)
	grep -q '^user: disktest passed, files and directories created, written, appended, truncated, synced and removed under /disk' $(SERIAL_LOG)
	grep -q '^user: a page fault that failed on the disk ended the process with SIGBUS (135)' $(SERIAL_LOG)
	grep -q '^user: programs on /disk ran as those of /bin do: hello and fstest from the image, a copy before' $(SERIAL_LOG)
	grep -q '^> ' $(SERIAL_LOG)
	grep -q '^extents: self-test ok, roots, holes, unwritten extents, trees of depth 1 to 5 and every corruption answered with a status' $(SERIAL_LOG)
	grep -q '^writer: self-test ok, allocators, a file through the double indirect range and back to 0, NO_SPACE, 4 groups, directory records, create, mkdir, unlink, rmdir, /dir/kept left' $(SERIAL_LOG)

# Boots the image of `scripts/extentgate.sh build` made with a journal
# (JOURNAL=1: `has_journal`, so a 1024-block journal in an inode with extents)
# as `journaltest` boots the indirect one: the kernel mounts it read-write,
# journals its metadata, and the suites of `extenttest` run on it. The host then
# requires what `extenttest` requires (`e2fsck -fn` 0, the files the tests left,
# the extents of the image and of the files the tests grew) and a journal that
# is empty with `RECOVER` clear.
journalextenttest: $(IMAGE) $(OVMF_VARS_COPY) scratch $(DISKROOT_STAMP)
	rm -f $(JOURNAL_IMAGE) $(SERIAL_LOG)
	JOURNAL=1 scripts/extentgate.sh build $(JOURNAL_IMAGE) $(JOURNAL_EXTENT_UUID) $(DATA_HASH_SEED) $(DISKROOT)
	timeout $(HEADLESS_SECONDS) $(QEMU) $(QEMU_BASE) $(JOURNAL_DISK) -no-reboot -display none \
		-serial file:$(SERIAL_LOG) || test $$? -eq 124
	cat $(SERIAL_LOG)
	DISK_FORMAT=extent ELF_DIR=$(BUILD)/user scripts/diskgate.sh check $(JOURNAL_IMAGE)
	JOURNAL=1 scripts/extentgate.sh check $(JOURNAL_IMAGE) $(BUILD)/user
	scripts/journalgate.sh rwcheck $(JOURNAL_IMAGE)
	grep -q '^vfs: mounted ext2 at /disk, 16384 blocks, read-write' $(SERIAL_LOG)
	! grep -q '^vfs: /disk is read-only' $(SERIAL_LOG)
	! grep -q '^ext2: journal recovered' $(SERIAL_LOG)
	grep -q '^blocks: self-test ok, ' $(SERIAL_LOG)
	grep -q '^ext2: self-test ok, 11 root entries, hello.txt, dir/sub/note.txt, big and huge through the double indirect block, 4 superblocks refused or read-only' $(SERIAL_LOG)
	grep -q '^journal: self-test ok, ' $(SERIAL_LOG)
	grep -q '^commit: self-test ok, steps 1 and 2 as the replay reads them, escape, 3 descriptor blocks, frozen blocks, the held disk and a transaction that does not fit' $(SERIAL_LOG)
	grep -q '^commit: mounted self-test ok, data on the disk and metadata in the journal after step 1, in place and the journal empty after the commit, no room is IO and writes nothing' $(SERIAL_LOG)
	grep -q '^orphans: self-test ok, no operation above [0-9]* dirty blocks, ' $(SERIAL_LOG)
	! grep -q '^ext2: orphan list' $(SERIAL_LOG)
	grep -q '^mount: self-test ok' $(SERIAL_LOG)
	grep -q '^eviction: self-test ok, a lowered limit held' $(SERIAL_LOG)
	grep -q '^disk program: self-test ok, two spaces of /disk/fstest share their text frames' $(SERIAL_LOG)
	grep -q '^disk mapping: self-test ok, a page is not writable before its first store' $(SERIAL_LOG)
	grep -q '^user: writable shared mappings of disk files reach the disk: stores in the direct, single and double indirect ranges' $(SERIAL_LOG)
	grep -q '^user: disktest passed, files and directories created, written, appended, truncated, synced and removed under /disk' $(SERIAL_LOG)
	grep -q '^user: a page fault that failed on the disk ended the process with SIGBUS (135)' $(SERIAL_LOG)
	grep -q '^user: programs on /disk ran as those of /bin do: hello and fstest from the image, a copy before' $(SERIAL_LOG)
	grep -q '^> ' $(SERIAL_LOG)
	grep -q '^extents: self-test ok, roots, holes, unwritten extents, trees of depth 1 to 5 and every corruption answered with a status' $(SERIAL_LOG)
	grep -q '^extents: image self-test ok, depth 1 and depth 2 trees, holes and unwritten extents read back from the extent image' $(SERIAL_LOG)
	grep -q '^extents: writer self-test ok, joins, splits and growth in memory and on the scratch disk to depth 5, cuts, NO_SPACE rolled back' $(SERIAL_LOG)
	grep -q '^extents: image writer self-test ok, extent inodes created, grown to depth 2 and cut back, unwritten extents, corrupt trees refused, an indirect inode kept' $(SERIAL_LOG)
	grep -q '^writer: self-test ok, allocators, directory records, create, mkdir, unlink, rmdir on extent inodes, /dir/kept left' $(SERIAL_LOG)

# Boots the journaled image twice, without rebuilding it between the boots
# (storage S8, T2): `scripts/twoboottest.sh` as `twobootest` runs it, on the
# image of `journaltest`. The first boot writes the tree through transactions
# and shuts down (the sync of `shutdown` commits and leaves the journal empty,
# `RECOVER` clear and the superblock clean); the second mounts an image whose
# journal is empty, reads back every byte the first wrote, removes it and
# shuts down. After each boot `e2fsck -fn` returns 0 and
# `scripts/journalgate.sh rwcheck` finds the journal empty.
journaltwobootest: $(IMAGE) $(OVMF_VARS_COPY) scratch $(DISKROOT_STAMP)
	rm -f $(JOURNAL_IMAGE) $(SERIAL_LOG) $(SERIAL_LOG).first
	scripts/journalgate.sh rwbuild $(JOURNAL_IMAGE) $(JOURNAL_UUID) $(DATA_HASH_SEED) $(DISKROOT)
	JOURNAL_CHECK=1 ELF_DIR=$(BUILD)/user scripts/twoboottest.sh $(SERIAL_LOG) $(HEADLESS_SECONDS) $(JOURNAL_IMAGE) -- \
		$(QEMU) $(QEMU_BASE) $(JOURNAL_DISK) -display none -serial file:$(SERIAL_LOG)
	cat $(SERIAL_LOG).first $(SERIAL_LOG) | grep -q '^vfs: mounted ext2 at /disk, 16384 blocks, read-write'
	grep -q '^writer: self-test ok' $(SERIAL_LOG).first
	grep -q '^writer: self-test ok' $(SERIAL_LOG)
	grep -q '^commit: mounted self-test ok' $(SERIAL_LOG).first
	grep -q '^commit: mounted self-test ok' $(SERIAL_LOG)
	grep -q '^user: disktest passed' $(SERIAL_LOG)

# A transaction the kernel committed and did not checkpoint, replayed by the
# host's tools and by the kernel (storage S8, T2, S4 of the proposal in part):
# the first boot of the image of `journalgate.sh rwbuild` with CRASH_UUID makes
# changes, stops after step 2 of their commit (`Ext2::Journal::armStop`) and
# halts; the gate requires `logdump` to read the journal and `e2fsck -fy` on a
# copy to replay it; the second boot's mount replays it and `journalgate.sh
# crashcheck` requires the kernel's image to be that copy block for block (but
# the journal and the superblock fields of the mount), consistent, with the
# files of the transaction.
commitreplaytest: $(IMAGE) $(OVMF_VARS_COPY) scratch $(DISKROOT_STAMP)
	rm -f $(CRASH_IMAGE) $(CRASH_IMAGE).before $(CRASH_IMAGE).crashed $(SERIAL_LOG) $(SERIAL_LOG).crash
	scripts/journalgate.sh rwbuild $(CRASH_IMAGE) $(CRASH_UUID) $(DATA_HASH_SEED) $(DISKROOT)
	cp $(CRASH_IMAGE) $(CRASH_IMAGE).before
	BOOT_PATTERN='^commit: stopped after step 2' scripts/journalgate.sh boot $(SERIAL_LOG) $(HEADLESS_SECONDS) -- \
		$(QEMU) $(QEMU_BASE) $(CRASH_DISK) -no-reboot -display none -serial file:$(SERIAL_LOG) \
		|| { cat $(SERIAL_LOG); exit 1; }
	cp $(SERIAL_LOG) $(SERIAL_LOG).crash
	scripts/journalgate.sh crashstate $(CRASH_IMAGE) $(SERIAL_LOG).crash
	cp $(CRASH_IMAGE) $(CRASH_IMAGE).crashed
	scripts/journalgate.sh boot $(SERIAL_LOG) $(HEADLESS_SECONDS) -- \
		$(QEMU) $(QEMU_BASE) $(CRASH_DISK) -no-reboot -display none -serial file:$(SERIAL_LOG) \
		|| { cat $(SERIAL_LOG); exit 1; }
	scripts/journalgate.sh crashcheck $(CRASH_IMAGE) $(CRASH_IMAGE).crashed $(CRASH_IMAGE).before $(SERIAL_LOG) \
		|| { cat $(SERIAL_LOG); exit 1; }

# Stops the machine at each point of a commit and boots again (storage S8, T4,
# S4 of the proposal): for each of COMMIT_CRASH_CASES the first boot commits a
# marker, makes the changes of `commitreplaytest`, stops their commit after the
# logged blocks (1), after the commit block (2), in the middle of the in-place
# writes (5), after them (3) or after the journal is marked empty (4) and halts;
# the host checks the journal and the blocks in place that stop leaves, the
# second boot's mount replays it (a transaction with a commit block, none
# without) and the gate requires the kernel's image to be what `e2fsck -fy`
# makes of a copy of the crashed one, the journal empty, `e2fsck -fn` 0 and the
# files of the committed transaction (or the old ones after a stop at step 1).
commitcrashtest: $(IMAGE) $(OVMF_VARS_COPY) scratch $(DISKROOT_STAMP)
	for spec in $(COMMIT_CRASH_CASES); do \
		rm -f $(CRASH_IMAGE) $(CRASH_IMAGE).before $(CRASH_IMAGE).crashed $(SERIAL_LOG) $(SERIAL_LOG).crash; \
		scripts/journalgate.sh commitcrashbuild $(CRASH_IMAGE) $(CRASH_UUID) $(DATA_HASH_SEED) $(DISKROOT) $$spec || exit 1; \
		cp $(CRASH_IMAGE) $(CRASH_IMAGE).before; \
		BOOT_PATTERN='^commit: crash stop at step [1-5], [0-9]* blocks in the transaction.\?$$' scripts/journalgate.sh boot $(SERIAL_LOG) $(HEADLESS_SECONDS) -- \
			$(QEMU) $(QEMU_BASE) $(CRASH_DISK) -no-reboot -display none -serial file:$(SERIAL_LOG) \
			|| { cat $(SERIAL_LOG); exit 1; }; \
		cp $(SERIAL_LOG) $(SERIAL_LOG).crash; \
		scripts/journalgate.sh commitcrashstate $(CRASH_IMAGE) $(SERIAL_LOG).crash $$spec || exit 1; \
		cp $(CRASH_IMAGE) $(CRASH_IMAGE).crashed; \
		BOOT_PATTERN='^commit: crash image after step [1-5] has \(none of the changes\|the changes of the committed transaction\).\?$$' scripts/journalgate.sh boot $(SERIAL_LOG) $(HEADLESS_SECONDS) -- \
			$(QEMU) $(QEMU_BASE) $(CRASH_DISK) -no-reboot -display none -serial file:$(SERIAL_LOG) \
			|| { cat $(SERIAL_LOG); exit 1; }; \
		scripts/journalgate.sh commitcrashcheck $(CRASH_IMAGE) $(CRASH_IMAGE).crashed $(CRASH_IMAGE).before $(SERIAL_LOG) $$spec \
			|| { cat $(SERIAL_LOG); exit 1; }; \
		echo "commitcrashtest: $$spec ok"; \
	done

# Kills QEMU from outside while a workload writes on the journaled disk
# (storage S8, T4): KILL_ROUNDS times, on one image, the kernel runs the
# workload of `Tests::CommitCrash` (files made, written, cut and removed in
# several transactions, directories, a sync every second round), the host kills
# QEMU with SIGKILL at a moment that depends only on the round, checks that
# `e2fsck -fy` on a copy repairs nothing besides replaying the journal and
# finishing orphans, and boots the image again without the second disk: the
# mount replays and finishes the orphans, the kernel reads every file back, and
# the gate requires an empty journal, `e2fsck -fn` 0 and the free counts,
# bitmaps and files of what `e2fsck -fy` made. `make commitkilltest
# KILL_ROUNDS=40` runs more rounds.
commitkilltest: $(IMAGE) $(OVMF_VARS_COPY) scratch $(DISKROOT_STAMP)
	rm -f $(CRASH_IMAGE) $(CRASH_IMAGE).killed $(CRASH_IMAGE).oracle $(CRASH_IMAGE).oracle.log $(SERIAL_LOG) $(KILL_IMAGE)
	truncate -s 1M $(KILL_IMAGE)
	scripts/journalgate.sh rwbuild $(CRASH_IMAGE) $(CRASH_UUID) $(DATA_HASH_SEED) $(DISKROOT)
	round=1; \
	while [ $$round -le $(KILL_ROUNDS) ]; do \
		delay=$$(awk -v n=$$round 'BEGIN { printf "%.2f", 0.15 + ((n * 7919) % 3100) / 1000 }'); \
		scripts/journalgate.sh killboot $(SERIAL_LOG) $(HEADLESS_SECONDS) $$delay -- \
			$(QEMU) $(QEMU_BASE) $(CRASH_DISK) $(KILL_DISK) -no-reboot -display none -serial file:$(SERIAL_LOG) \
			|| { cat $(SERIAL_LOG); exit 1; }; \
		cp $(CRASH_IMAGE) $(CRASH_IMAGE).killed; \
		scripts/journalgate.sh killoracle $(CRASH_IMAGE).killed $(CRASH_IMAGE).oracle || exit 1; \
		BOOT_PATTERN='^commit: kill image read, [0-9]* files.\?$$' scripts/journalgate.sh boot $(SERIAL_LOG) $(HEADLESS_SECONDS) -- \
			$(QEMU) $(QEMU_BASE) $(CRASH_DISK) -no-reboot -display none -serial file:$(SERIAL_LOG) \
			|| { cat $(SERIAL_LOG); exit 1; }; \
		scripts/journalgate.sh killcheck $(CRASH_IMAGE) $(CRASH_IMAGE).oracle $(SERIAL_LOG) \
			|| { cat $(SERIAL_LOG); exit 1; }; \
		echo "commitkilltest: round $$round ($$delay s) ok"; \
		round=$$((round + 1)); \
	done

# Boots every image of scripts/journalgate.sh (storage S8, T1) as the data
# disk: the journals the kernel replays at mount (committed transactions,
# a later copy of a block, a revoked block, an escaped block, a log that wraps,
# a transaction without its commit block, a journal in an extent inode) and
# the ones it must refuse or leave alone. After each boot the gate requires
# `e2fsck -fn` to return 0 on a replayed image, the logged blocks byte for
# byte, the revoked and unfinished ones untouched, the journal empty and the
# image the same block for block as the one `e2fsck -fy` replays in a copy; and
# an image the kernel refuses or leaves alone unchanged.
replaytest: $(IMAGE) $(OVMF_VARS_COPY) scratch $(DISKROOT_STAMP)
	number=0; \
	for case in $(CASES); do \
		rm -f $(REPLAY_IMAGE) $(REPLAY_IMAGE).before $(SERIAL_LOG); \
		scripts/journalgate.sh build $$case $(REPLAY_IMAGE) $$(printf '$(REPLAY_UUID)%02x' $$((0x70 + number))) \
			$(DATA_HASH_SEED) $(DISKROOT) || exit 1; \
		scripts/journalgate.sh boot $(SERIAL_LOG) $(HEADLESS_SECONDS) -- \
			$(QEMU) $(QEMU_BASE) $(REPLAY_DISK) -no-reboot -display none -serial file:$(SERIAL_LOG) \
			|| { cat $(SERIAL_LOG); exit 1; }; \
		scripts/journalgate.sh check $$case $(REPLAY_IMAGE) $(SERIAL_LOG) || { cat $(SERIAL_LOG); exit 1; }; \
		number=$$((number + 1)); \
	done

# Boots every image of the orphan cases of scripts/journalgate.sh (storage S8,
# T3) as the data disk: the list of a truncated and a removed inode the mount
# finishes (indirect and with extents), the lists it refuses (a number past the
# inodes or below the first one, a loop, a self loop, a link past the inodes: the
# mount is read-only and the image byte for byte unchanged) and a list on a
# mount that is read-only anyway (left alone). After a finished list the gate
# requires `e2fsck -fn` 0, an empty journal, /huge cut to its first 8192 bytes,
# /big gone, and the free counts, bitmaps and files of what `e2fsck -fy` makes
# of a copy of the image before the boot.
orphantest: $(IMAGE) $(OVMF_VARS_COPY) scratch $(DISKROOT_STAMP)
	number=0; \
	for case in $(ORPHAN_CASES); do \
		rm -f $(REPLAY_IMAGE) $(REPLAY_IMAGE).before $(SERIAL_LOG); \
		scripts/journalgate.sh build $$case $(REPLAY_IMAGE) $$(printf '$(REPLAY_UUID)%02x' $$((0x90 + number))) \
			$(DATA_HASH_SEED) $(DISKROOT) || exit 1; \
		scripts/journalgate.sh boot $(SERIAL_LOG) $(HEADLESS_SECONDS) -- \
			$(QEMU) $(QEMU_BASE) $(REPLAY_DISK) -no-reboot -display none -serial file:$(SERIAL_LOG) \
			|| { cat $(SERIAL_LOG); exit 1; }; \
		scripts/journalgate.sh check $$case $(REPLAY_IMAGE) $(SERIAL_LOG) || { cat $(SERIAL_LOG); exit 1; }; \
		number=$$((number + 1)); \
	done

# Stops the machine in the middle of an operation that takes several
# transactions and boots again (storage S8, T3; the cases and what the gate
# requires are with ORPHAN_UUID above): for each of CRASH_CASES the first boot
# prints `orphans: stopped after step S of commit N`, the host checks the
# journal that step leaves, copies the image, the second boot's mount finishes
# the orphan list and the host compares the result with `e2fsck -fy` on the copy.
orphancrashtest: $(IMAGE) $(OVMF_VARS_COPY) scratch $(DISKROOT_STAMP)
	for spec in $(CRASH_CASES); do \
		rm -f $(ORPHAN_IMAGE) $(ORPHAN_IMAGE).crashed $(SERIAL_LOG) $(SERIAL_LOG).crash; \
		scripts/journalgate.sh orphancrashbuild $(ORPHAN_IMAGE) $(ORPHAN_UUID) $(DATA_HASH_SEED) $(DISKROOT) $$spec || exit 1; \
		BOOT_PATTERN='^orphans: stopped after step' scripts/journalgate.sh boot $(SERIAL_LOG) $(HEADLESS_SECONDS) -- \
			$(QEMU) $(QEMU_BASE) $(ORPHAN_DISK) -no-reboot -display none -serial file:$(SERIAL_LOG) \
			|| { cat $(SERIAL_LOG); exit 1; }; \
		cp $(SERIAL_LOG) $(SERIAL_LOG).crash; \
		scripts/journalgate.sh orphancrashstate $(ORPHAN_IMAGE) $(SERIAL_LOG).crash $$spec || exit 1; \
		cp $(ORPHAN_IMAGE) $(ORPHAN_IMAGE).crashed; \
		BOOT_PATTERN='^orphans: crash image finished' scripts/journalgate.sh boot $(SERIAL_LOG) $(HEADLESS_SECONDS) -- \
			$(QEMU) $(QEMU_BASE) $(ORPHAN_DISK) -no-reboot -display none -serial file:$(SERIAL_LOG) \
			|| { cat $(SERIAL_LOG); exit 1; }; \
		scripts/journalgate.sh orphancrashcheck $(ORPHAN_IMAGE) $(ORPHAN_IMAGE).crashed $(SERIAL_LOG) $$spec \
			|| { cat $(SERIAL_LOG); exit 1; }; \
		echo "orphancrashtest: $$spec ok"; \
	done

# Boots the extent image twice, without rebuilding it between the boots
# (storage S7, D9): `scripts/twoboottest.sh` with DISK_FORMAT=extent, so
# `disktest persist`, the shell copy of `hello` and `mmtest shared persist`
# run across the boots on extent inodes. The self-tests of the second boot
# start from what the first left: `Tests::ExtentWriter` and `Tests::Writer`
# read back `/dir/ext` and `/dir/kept` (the depth 2 trees among them) from the
# disk, panic on a differing byte, and remove and write them again. After each
# boot `e2fsck -fn` returns 0, the superblock is clean and the extent checks of
# `extenttest` hold.
extenttwobootest: $(IMAGE) $(OVMF_VARS_COPY) scratch $(DISKROOT_STAMP)
	rm -f $(EXTENT_IMAGE) $(SERIAL_LOG) $(SERIAL_LOG).first
	scripts/extentgate.sh build $(EXTENT_IMAGE) $(EXTENT_UUID) $(DATA_HASH_SEED) $(DISKROOT)
	DISK_FORMAT=extent ELF_DIR=$(BUILD)/user scripts/twoboottest.sh $(SERIAL_LOG) $(HEADLESS_SECONDS) $(EXTENT_IMAGE) -- \
		$(QEMU) $(QEMU_BASE) $(EXTENT_DISK) -display none -serial file:$(SERIAL_LOG)
	cat $(SERIAL_LOG).first $(SERIAL_LOG) | grep -q '^vfs: mounted ext2 at /disk, 16384 blocks, read-write'
	for log in $(SERIAL_LOG).first $(SERIAL_LOG); do \
		grep -q '^extents: image self-test ok, depth 1 and depth 2 trees, holes and unwritten extents read back from the extent image' $$log || exit 1; \
		grep -q '^extents: image writer self-test ok, extent inodes created, grown to depth 2 and cut back, unwritten extents, corrupt trees refused, an indirect inode kept' $$log || exit 1; \
		grep -q '^writer: self-test ok, allocators, directory records, create, mkdir, unlink, rmdir on extent inodes, /dir/kept left' $$log || exit 1; \
		grep -q '^user: disktest passed' $$log || exit 1; \
	done

# Boots the image of scripts/extentgate.sh (storage S7, D9): the seeded tree
# built with extents, which the kernel mounts read-write and whose inodes it
# changes through their extent trees. The suites of `run-headless` run on it
# with the counts of that format (`Tests::ExtentWriter` is the writer test of
# the format; `disktest` takes its `st_blocks` from the mark /dir/extents).
# The host then requires `e2fsck -fn` to return 0, the files the tests left
# (`diskgate.sh` with DISK_FORMAT=extent), the files the image was built with
# unchanged and the extents the host sees for the files the tests grew
# (`extentgate.sh check`).
extenttest: $(IMAGE) $(OVMF_VARS_COPY) scratch $(DISKROOT_STAMP)
	rm -f $(EXTENT_IMAGE) $(SERIAL_LOG)
	scripts/extentgate.sh build $(EXTENT_IMAGE) $(EXTENT_UUID) $(DATA_HASH_SEED) $(DISKROOT)
	dumpe2fs -h $(EXTENT_IMAGE) 2> /dev/null | grep '^Filesystem features:'
	timeout $(HEADLESS_SECONDS) $(QEMU) $(QEMU_BASE) $(EXTENT_DISK) -no-reboot -display none \
		-serial file:$(SERIAL_LOG) || test $$? -eq 124
	cat $(SERIAL_LOG)
	DISK_FORMAT=extent ELF_DIR=$(BUILD)/user scripts/diskgate.sh check $(EXTENT_IMAGE)
	scripts/extentgate.sh check $(EXTENT_IMAGE) $(BUILD)/user
	grep -q '^vfs: mounted ext2 at /disk, 16384 blocks, read-write' $(SERIAL_LOG)
	! grep -q '^vfs: /disk is read-only' $(SERIAL_LOG)
	grep -q '^blocks: self-test ok, ' $(SERIAL_LOG)
	grep -q '^ext2: self-test ok, 11 root entries, hello.txt, dir/sub/note.txt, big and huge through the double indirect block, 4 superblocks refused or read-only' $(SERIAL_LOG)
	grep -q '^extents: self-test ok, roots, holes, unwritten extents, trees of depth 1 to 5 and every corruption answered with a status' $(SERIAL_LOG)
	grep -q '^extents: image self-test ok, depth 1 and depth 2 trees, holes and unwritten extents read back from the extent image' $(SERIAL_LOG)
	grep -q '^extents: writer self-test ok, joins, splits and growth in memory and on the scratch disk to depth 5, cuts, NO_SPACE rolled back' $(SERIAL_LOG)
	grep -q '^extents: image writer self-test ok, extent inodes created, grown to depth 2 and cut back, unwritten extents, corrupt trees refused, an indirect inode kept' $(SERIAL_LOG)
	grep -q '^writer: self-test ok, allocators, directory records, create, mkdir, unlink, rmdir on extent inodes, /dir/kept left' $(SERIAL_LOG)
	grep -q '^mount: self-test ok' $(SERIAL_LOG)
	grep -q '^eviction: self-test ok, a lowered limit held' $(SERIAL_LOG)
	grep -q '^disk program: self-test ok, two spaces of /disk/fstest share their text frames' $(SERIAL_LOG)
	grep -q '^disk mapping: self-test ok, a page is not writable before its first store' $(SERIAL_LOG)
	grep -q '^user: writable shared mappings of disk files reach the disk: stores in the direct, single and double indirect ranges' $(SERIAL_LOG)
	grep -q '^user: disktest passed, files and directories created, written, appended, truncated, synced and removed under /disk' $(SERIAL_LOG)
	grep -q '^user: a page fault that failed on the disk ended the process with SIGBUS (135)' $(SERIAL_LOG)
	grep -q '^user: programs on /disk ran as those of /bin do: hello and fstest from the image, a copy before' $(SERIAL_LOG)
	grep -q '^> ' $(SERIAL_LOG)

# Boots the image of `scripts/extentgate.sh mixed-build` (storage S7, D2): the
# seeded tree, indirect, on a file system with the `extent` feature. The
# kernel appends to and cuts the indirect `/big` and makes `/dir/mixed` and
# `/dir/mixed/new` with extents; the host requires `e2fsck -fn` to return 0,
# the flag on the new inodes only, and the files as they should be.
mixedtest: $(IMAGE) $(OVMF_VARS_COPY) scratch $(DISKROOT_STAMP)
	rm -f $(MIXED_IMAGE) $(SERIAL_LOG)
	scripts/extentgate.sh mixed-build $(MIXED_IMAGE) $(MIXED_UUID) $(DATA_HASH_SEED) $(DISKROOT)
	timeout $(HEADLESS_SECONDS) $(QEMU) $(QEMU_BASE) $(MIXED_DISK) -no-reboot -display none \
		-serial file:$(SERIAL_LOG) || test $$? -eq 124
	cat $(SERIAL_LOG)
	scripts/extentgate.sh mixed-check $(MIXED_IMAGE) $(BUILD)/user
	grep -q '^vfs: mounted ext2 at /disk, 16384 blocks, read-write' $(SERIAL_LOG)
	grep -q '^extents: writer self-test ok, joins, splits and growth in memory and on the scratch disk to depth 5, cuts, NO_SPACE rolled back' $(SERIAL_LOG)
	grep -q '^extents: mixed image self-test ok, an indirect file grown into the double indirect range and cut back, files and a directory with extents made next to it' $(SERIAL_LOG)
	! grep -q '^extents: image writer self-test' $(SERIAL_LOG)
	grep -q '^writer: self-test skipped, the data disk is not the seeded image' $(SERIAL_LOG)
	grep -q '^> ' $(SERIAL_LOG)

# Boots the image of scripts/compatgate.sh (D14, D15): the kernel mounts it
# read-write, `disktest compat` changes its htree directory and unlinks files
# that carry extended attributes, `shutdown` syncs and marks it clean, and the
# gate requires `e2fsck -fn` to return 0, the free counts to agree and the
# names to be the ones the program left. A second boot, of an image with
# another UUID and a file `/compat`, must leave it as it was but for the write
# time and mount count of its superblock (D21).
compattest: $(IMAGE) $(OVMF_VARS_COPY) scratch
	rm -f $(COMPAT_IMAGE) $(SERIAL_LOG)
	scripts/compatgate.sh build $(COMPAT_IMAGE) $(COMPAT_UUID)
	scripts/compatgate.sh boot $(SERIAL_LOG) $(HEADLESS_SECONDS) -- \
		$(QEMU) $(QEMU_BASE) $(COMPAT_DISK) -no-reboot -display none -serial file:$(SERIAL_LOG)
	cat $(SERIAL_LOG)
	grep -q '^vfs: mounted ext2 at /disk, 4096 blocks, read-write' $(SERIAL_LOG)
	grep -q '^user: disktest compat passed' $(SERIAL_LOG)
	scripts/compatgate.sh check $(COMPAT_IMAGE)
	rm -f $(FOREIGN_IMAGE) $(SERIAL_LOG)
	scripts/compatgate.sh foreign $(FOREIGN_IMAGE) $(FOREIGN_UUID)
	scripts/compatgate.sh boot $(SERIAL_LOG) $(HEADLESS_SECONDS) -- \
		$(QEMU) $(QEMU_BASE) $(FOREIGN_DISK) -no-reboot -display none -serial file:$(SERIAL_LOG)
	cat $(SERIAL_LOG)
	grep -q '^vfs: mounted ext2 at /disk, 4096 blocks, read-write' $(SERIAL_LOG)
	grep -q '^user: disktest skipped, the data disk is not the seeded image' $(SERIAL_LOG)
	! grep -q '^user: disktest compat' $(SERIAL_LOG)
	scripts/compatgate.sh check-foreign $(FOREIGN_IMAGE)

# Regenerates the committed console font from the Spleen BDF in the devShell.
font:
	@test -n "$(SPLEEN_DIR)" || { echo "SPLEEN_DIR is not set; run inside nix develop" >&2; exit 1; }
	python3 scripts/gen-font.py $(SPLEEN_DIR)/spleen-8x16.bdf kernel/src/drivers/font_8x16.ign

clean:
	rm -rf $(BUILD)
