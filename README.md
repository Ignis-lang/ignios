# IgniOS

A Unix-like x86_64 kernel written in [Ignis](https://github.com/Ignis-lang/ignis), booted by Limine on UEFI.

IgniOS is the first large Ignis program that lives outside the compiler. It doubles as a test bench: when the kernel hits a compiler bug, the bug is fixed in the compiler rather than worked around here. Volatile access, freestanding builds, C-layout records, C function pointers and Intel-syntax inline asm all landed in Ignis because this kernel needed them.

![IgniOS console after typing a few lines](docs/screenshot.png)

## Status

Early, and only tested in QEMU with OVMF.

| Area | State |
|---|---|
| Boot | Limine (base revision 6) on UEFI, higher-half ELF at `0xffffffff80000000` |
| Console | Framebuffer text console, Spleen 8x16 font, 16 ANSI colors, cursor, scrolling; mirrored to COM1 |
| CPU | Own GDT and TSS (IST stack for double faults), IDT with exception reports; x87 and SSE enabled with per-thread FXSAVE state; SMEP and SMAP on when the CPU has them; per-CPU data behind the GS base with `swapgs` |
| Interrupts | ACPI MADT parsed; keyboard routed through the IOAPIC to vector 0x21 with local APIC end of interrupt; 8259 remapped to 0x20-0x2F and fully masked; idle loop sleeps with `sti; hlt` |
| Timer | Local APIC timer calibrated against PIT channel 2, periodic 100 Hz tick on vector 0x30; `uptime` at the prompt prints the time since boot |
| Locks | Spinlocks with a per-CPU preemption counter and lock ranks, wait queues and a sleeping mutex; every subsystem behind them (frames, page tables, heap, console, run queue handed over across switches, process table, one VFS lock checked on every tree access, the keyboard line), per-thread system call buffers, and system calls that run with interrupts on and can be preempted halfway |
| Threads | Kernel threads with their own stacks and a guard page, a round-robin run queue, `yield`, `sleep`, `exit` and `join`, an idle thread, and preemption by the timer tick with 100 ms time slices; `ps` lists the threads and `threads` starts a demo; the boot thread runs the terminal |
| Processors | Every processor Limine reports, started through its MP feature (`-smp 4` in every test target), each with its own GDT slot, TSS, per-CPU block and idle thread; one shared run queue; a reschedule IPI wakes an idle processor and a stop IPI halts the others before a panic, a reboot or a shutdown |
| Devices | PCI configuration through ports 0xCF8/0xCFC, a scan of every bus with bridges and BARs sized and mapped uncached, `lspci`; a modern virtio-blk driver (one virtqueue, `VERSION_1` and `FLUSH`) that sleeps on its INTx interrupt and gives a request 30 s on the TSC before it marks the disk unusable for the rest of the boot (a host that answers an `fsync` late would otherwise fail a healthy disk; a timeout prints the disk, the request, the sector and the wait), `disks`; every test target attaches a 1 MiB scratch disk and a 64 MiB ext2 data disk seeded by `mke2fs -d`, checked by `e2fsck -fn` after every boot (`DISK=0` boots without them, `DISK=2` adds a disk the tests must not write, `baddisktest` boots with a data disk that is not ext2 and `journaltest` with an ext2 image that has a journal, both checked by sha256); a 256-block LRU block cache that writes dirty blocks back in ascending order, sends a FLUSH after them and evicts a clean block first |
| Input | PS/2 keyboard, scancode set 1, US layout, Shift and Caps Lock, line editing at a `>` prompt |
| Memory | Bitmap frame allocator over the Limine memory map (4 KiB frames and 2 MiB runs, frees of unmanaged frames rejected); own 4-level page tables (kernel image per segment with W^X, direct map with 2 MiB pages, write-combining framebuffer, NX and write protection on); kernel heap in the higher half behind the compiler's allocation handlers; reference-counted frames and frame reservations (commit accounting) |
| User mode | Per-process address spaces (own PML4, shared kernel half, U/S pages, frames freed on exit); ring 3 entered with `iretq`, left through `SYSCALL`/`SYSRET` or an interrupt (TSS.RSP0 follows the running thread); a Linux x86_64 syscall subset (`read`, `write`, `openat`, `close`, `lseek`, `fstat`, `newfstatat`, `getdents64`, `mkdirat`, `unlinkat`, `chdir`, `getcwd`, `kill`, `reboot`, `sync`, `fsync`, `fdatasync`, `ftruncate`, `mmap`, `munmap`, `exit`, `exit_group`, `getpid`, `sched_yield`, `nanosleep`, `clone`, `futex`, `set_tid_address`, `gettid`, `arch_prctl`, `getcpu`, `pipe`, `pipe2`, `dup`, `dup2`, `dup3`, `-ENOSYS` for the rest) behind a per-process ABI table; every user pointer validated before use; a static ELF64 loader that starts programs from the file tree, `/disk` included, with argc and argv (a program's pages come from the disk when it first touches them; the native `SPAWN` says `IO` when the disk cannot give bytes of the file and `INVALID` for any other refusal); a fault, privileged instruction or undefined instruction in ring 3 kills only that process, and a page fault that fails because the disk could not give the page, because the page lies wholly past the end of a disk file, or because a store to a hole found the disk full ends it with SIGBUS (status 135, where a refused access is 139); waiting for a process blocks until it is gone |
| User threads | Several threads per process with Linux `clone` (the pthread flag set), a tid and an FS base per thread (`arch_prctl`, `CLONE_SETTLS`), `futex` WAIT and WAKE, join through the cleared tid; `exit` ends a thread and `exit_group`, a kill or a fault end every thread; the address space belongs to the process and is freed with its last thread; a per-process lock serializes region changes, faults and user copies; a TLB shootdown IPI before a page of a multi-thread space is freed; `threadtest` and a small thread library in `user/lib/linux` |
| Keyboard input | Programs read lines from descriptor 0: echo, Backspace, Enter, Ctrl+D for the end of input, shared with the kernel terminal |
| Files | A ustar initramfs loaded by Limine and checked at boot; an in-memory file tree seeded from it with copy on write, `/dev/console`, path rules as on Linux; per-process descriptor tables (16 entries growing to 256, 0 to 2 on the console unless the parent passes others) and current directories; pipes with a 4 KiB buffer, end of file when the last writer closes and status 141 for a write with no reader left; `dup`, `dup2` and `dup3` sharing the open file; an ext2 data disk, with or without the ext4 `extent` feature, mounted at `/disk` (directories read on first lookup, file pages read into the page cache, a disk file readable to its full size, programs that run from it as they do from `/bin`: `hello` and `fstest` are on the seeded image, and a program the shell copies there runs too), read-write unless the image has a journal or a read-only-compatible feature the kernel does not write, which mounts read-only and refuses every change with `EROFS` in the Linux order (the ext4 row below says which images mount how); files under `/disk` survive `reboot` and `shutdown`, the rest of the tree lives in memory |
| ext2 writes | Under `/disk`: create, write, append, truncate (also `ftruncate`), unlink, mkdir and rmdir, with direct, single and double indirect blocks, or with an extent tree in an inode that has one (next row). A block is allocated when `write` copies into its page, so a full disk is `ENOSPC` at the `write`. A page written by `write` or stored to through a writable `MAP_SHARED` mapping is dirty in the page cache and reaches the disk through `sync` (Linux 162, native `SYNC` 27, the `/bin/sync` program), `fsync` (74), `fdatasync` (75, the same as `fsync`), and the sync in `reboot` and `shutdown`, which then mark the superblock clean; the stores of a mapping reach the disk through them also after `munmap` and after the process ended. The cache keeps at most 8192 disk pages (32 MiB): past that it drops clean pages first, and writes a dirty page back and then drops it only when no clean page is left to drop, and it does the same when no frame is free; a page a process maps stays. A file that grows past its end reads zeros there, whatever its last block held. Images with `dir_index` or `ext_attr` work: a directory with an htree index loses its index when a record is added or removed, and unlinking a file frees its extended attribute block (or drops one of its references), and a corrupt attribute block makes `rmdir`, or the `unlink` of a file's last name, fail with `EIO` before the name is removed. `fstat` and `newfstatat` report `i_blocks` of the inode as `st_blocks` (a hole counts for nothing, an attribute block does), and `open` of a directory with `O_TRUNC` is `EISDIR` on every file system, as on Linux. Limits: a write that ends past 64 MiB is `EFBIG`; no rename or link; a file with more than one link is not writable and cannot be mapped for writing (`EROFS`); a writable shared mapping of a disk file reaches no further than 64 MiB (`EFBIG`) and never grows the file; there is no `msync`, so a mapped store waits for one of the calls above, and every sync rewrites the pages stored to while the file is still mapped for writing (once the last writable mapping goes, the next sync writes them once more and cleans them); a truncate (`ftruncate`, or `open` with `O_TRUNC`) that would cut a page a writable shared mapping may still store to is `EBUSY` and changes nothing, where Linux allows the cut and gives a bus error at the next touch; no file times; no journal, and the order of writes (data pages, then metadata, the superblock last) holds in memory and at a completed sync but not at every instant on the disk, since a full block cache writes back in ascending order outside a sync, so a crash in the middle of a sync can leave the image inconsistent; no periodic writeback, only the calls above write dirty data |
| ext4 extents | The `extent` feature (incompatible 0x40) is read and written, in `kernel/src/ext2/extents.ign`. The inode decides the format, not the mount: an inode with the extents flag (`i_flags` 0x80000) keeps its blocks in an extent tree, one without it in indirect blocks, so an image converted with `tune2fs -O extent` holds both, and an indirect file there keeps its indirect map and stays writable. Every file and directory the kernel creates on an image with the feature has extents; on an image without it, none has. The tree is read at any depth up to 5, and a node is checked whole before it is trusted: a bad magic, more entries than the node holds, entries out of order or overlapping, an empty index node, a depth that is not one less per level, a block outside the file system or a node that points at one already on its path is `EIO`, never a panic or a loop. A hole and an unwritten extent (made by `fallocate` on Linux) read as zeros. A write joins the block to the extent beside it on the disk (up to 32768 blocks), else adds an extent, splits a full leaf or index node and, when the root is full, moves it into a block and grows the tree a level; a block is allocated next to its neighbours in the file, so sequential writes make long extents. `truncate` and `unlink` free the data blocks and the tree blocks and shrink the tree back towards its root. A change that cannot finish (no free block for a split) gives back what it took. `i_blocks` counts the tree blocks and not the root in the inode, so `st_blocks` of a file on an extent image has no indirect blocks. Mounts: **read-write** with `filetype`, `sparse_super` and `extent` (other compatible features such as `dir_index` and `ext_attr` as before); **read-only** with `has_journal` or any read-only-compatible feature but `sparse_super` (`huge_file`, `dir_nlink`, `extra_isize`, `uninit_bg` and the rest), because the kernel does not write what they describe; **refused** with `64bit`, `flex_bg`, `meta_bg`, an inode size other than 128, a journal that needs recovery or any other incompatible feature, so an image from a plain `mke2fs -t ext4` (256-byte inodes, `flex_bg`, a journal) does not mount until the later phases. Limits: an unwritten extent is read as zeros and a write into one is `EIO` and changes nothing, since the kernel has no `fallocate` and would have to split the extent in three; the tree is at most 5 levels deep; a file block from 1049612 (the end of the double indirect range, for both formats) is not read, and a write ends at 64 MiB as before; no journal. `make extenttest` and `make mixedtest` run it |
| Processes | Up to 64; each records its parent, only the parent may wait for it (`WAIT` or `WAIT_ANY`), orphans and unwaited children are freed on their own; `KILL` and Linux `kill(2)` end a process with status 137, waking it from a sleep, a wait or a keyboard read |
| Shell | `/bin/sh`, a user program the kernel starts after the boot: it runs programs with spawn and wait and has `cd` and `exit`; pipelines of up to 8 commands with `|`, and `<`, `>` and `>>` redirections; Ctrl+D or `exit` hands the keyboard back to the kernel terminal (`uptime`, `ps`, `threads`, `run`) |
| Commands | `cat`, `ls`, `touch`, `mkdir`, `rm`, `rmdir`, `pwd`, `sync`, `reboot` and `shutdown` in `/bin`, written in Ignis on the native IgniOS ABI |
| Memory mappings | lazy `mmap` of anonymous memory (pages get frames on first touch, from a reservation, so a granted mapping never runs out), file mappings from a page cache (`MAP_PRIVATE` copies a page on its first write, `MAP_SHARED` writes reach an in-memory file at once and a disk file at the next sync), a writable shared mapping of a disk file maps its pages read-only and the first store to each faults: the fault allocates the block of a hole (a full disk is SIGBUS, not a lost store), marks the page dirty and open, and makes it writable, with the stale entries of the other processors dropped; a page wholly past the end of a disk file is SIGBUS (status 135) for shared and private mappings, read or write, and the bytes of the last page past the end never reach the disk; `mmap` of a file refuses an `offset` plus `length` that overflows 64 bits with `EOVERFLOW` (the native `TOO_LARGE`; `ENOMEM` first when the `length` is more than the fixed mapping area holds and the range also wraps; Linux's `ENOMEM` depends on the free address space, so a `length` of exactly the area with a wrapping `offset` is `EOVERFLOW` here), and a writable shared mapping, after `EACCES` for a descriptor not open for writing, with `EROFS` (a disk file with more than one link), `EFBIG` (a range past 64 MiB) and `EBUSY` (a running program's file), program text and read-only data shared by every process of the same program, a stack that grows on demand up to 8 MiB, `munmap` that trims and splits regions, `PROT_READ`/`PROT_WRITE`/`PROT_EXEC`/`PROT_NONE` enforced by the page tables, write with execute refused; up to 1024 regions per process in a table that grows; `std::alloc`, a user heap on `mmap` behind the compiler's allocation hooks; `cat` reads files through `mmap` |
| Native ABI | A second system call ABI next to Linux, chosen per program by an `IgniOS` ELF note: own call numbers (28 calls: files, directories, the current directory, memory, process creation, waiting and killing, scheduling, power, pipes, `sync`), the status in RAX and the value in RDX, a published table of status codes, paths as pointer and length; both ABIs share descriptors and the checked transfers of `Syscall::Core`; `hello`, `cat`, `ls`, `touch` and `mkdir` are native programs, `fstest` and `mmtest` keep testing the Linux layer |
| Next | The journal (S8), then checksums, 64-bit block numbers, flexible groups and 256-byte inodes (S9) (proposal "persistent storage with virtio-blk and ext2" in the Atlas `Proposals` folder) |

## Quick start

You need Nix with flakes. The flake provides clang, lld, Limine, QEMU, OVMF, mtools and the font.

```sh
nix develop
make run
```

With [direnv](https://direnv.net) and nix-direnv, the repository's `.envrc` loads the same shell when you enter the directory. Allow it once, then `make run` works without `nix develop`:

```sh
direnv allow
make run
```

QEMU opens a window. Click it to give it the keyboard and type at the prompt: `ls /`, `cat /etc/motd`, `mkdir /tmp`, `touch /tmp/a`, `ls /tmp`. The prompt is `/bin/sh`: `cd /etc`, `pwd`, `rm`, `rmdir` work as on Unix, `cat` alone copies what you type until Ctrl+D. `reboot` boots the machine again and `shutdown` powers it off, which closes QEMU. The programs are in `/bin`, and the files you create live in memory until the next boot, except under `/disk`, which `reboot` and `shutdown` write to the data disk (every `make run` builds the disk again from `build/diskroot`, so a new run starts from the seeded files). The terminal shows the serial log.

The build also needs an Ignis compiler with freestanding support (Ignis `main` from October 2026 or later). The Makefile uses the `ignis` on your `PATH`; point elsewhere with `make IGNIS=/path/to/ignis`.

## Make targets

| Target | What it does |
|---|---|
| `kernel` | Builds `build/kernel.elf` |
| `user` | Builds the user programs `build/user/NAME.elf` from `user/NAME`, `user/lib` and the entry stub `user/lib/linux/start.S` |
| `image` | Builds `build/ignios.img`, a FAT32 EFI system partition with Limine, the kernel and the initramfs |
| `run` | Boots in QEMU with the serial console on stdio |
| `run-headless` | Boots without a display for `HEADLESS_SECONDS` (default 40, twice the slowest boot measured, `SMP=1` under load) and checks the banner, the prompt and the lines of `hello` in `build/serial.log`, then `e2fsck -fn` and the files the tests leave on the data disk (`/dir/kept`, the four files of `/dir/mapped` that processes stored through writable shared mappings, and the seeded programs, byte for byte) |
| `screenshot` | Boots headless and saves the screen to `build/screen.png` |
| `keytest` | Types keys through the QEMU monitor and checks the echo |
| `shelltest` | Types a session of `cat`, `ls`, `touch` and `mkdir`, their errors included, a `/disk` session with redirections and `sync`, runs the programs of `/disk` and a copy of `hello` it makes there with `cat`, and checks every line they print; the gate then finds the trees the self-tests left as after any boot and the copy equal to the built ELF file |
| `powertest` | Types `disktest persist` and `reboot`, waits for the second boot, which finds the file on the disk, types `shutdown` and checks that QEMU exits by itself, the disk consistent and marked clean |
| `twobootest` | Boots QEMU twice on the same data disk: the first boot writes a tree, copies `hello` to `/disk` with the shell, stores through a writable shared mapping and ends without a sync, and shuts down; the second finds the tree and the mapped bytes, runs the copy, removes them and shuts down; `e2fsck -fn` returns 0 and the superblock is clean after each |
| `baddisktest` | Boots with a data disk that is not ext2, then with the scratch disk alone, and checks that nothing is mounted and the bad disk is unchanged |
| `journaltest` | Boots an ext2 image with a journal: it mounts read-only, every change under `/disk` is `-EROFS`, the programs of `/disk` still run and the image is byte for byte unchanged |
| `compattest` | Builds an ext2 image with `dir_index` and `ext_attr` (a directory of 400 files with an htree index, files with extended attributes, some sharing an attribute block (two or three files), files whose last block holds stale bytes) and a fixed UUID (`COMPAT_UUID`, which the kernel's `Tests::Seeded::isCompat` knows), boots it, lets `disktest compat` unlink, create, cut and grow files there, shuts down, and requires `e2fsck -fn` to return 0, the free counts to agree and the names and bytes to be what the program left; then boots a second image with another UUID and a file `/compat` and requires that no test wrote it but for the write time and mount count of its superblock (`scripts/compatgate.sh`) |
| `extenttest` | Builds an image of the seeded tree with the `extent` feature (`mke2fs -O extent`, its own UUID) and, in `/dir/extents`, a file with more than 4 extents (a root that points at a leaf block), one with 2000 (a tree of depth 2) and one with unwritten extents over blocks that hold 0xEE, and boots it read-write. The kernel reads every block of those files against the layout and then writes: extent inodes made by `create` and `mkdir`, files grown to depth 2 (the leaf splits at 341 extents, the root grows at 851) and cut back, unwritten extents, corrupt trees refused, an indirect inode kept; the whole `disktest` suite runs on it. The host then requires `e2fsck -fn` to return 0, the seeded files byte for byte, the trees `debugfs ex` shows for the files the kernel wrote and the block counts (`scripts/extentgate.sh`, `scripts/diskgate.sh` with `DISK_FORMAT=extent`) |
| `extenttwobootest` | Builds the image of `extenttest` and boots it twice without rebuilding it, as `twobootest` does: `disktest persist`, the shell copy of `hello` and `mmtest shared persist` run across the boots on extent inodes. The self-tests of the second boot start from what the first left: they read `/dir/ext` (the depth 2 trees `twoa` and `twob` and the file `seq`) and `/dir/kept` back from the disk, check every byte and the shape of the trees, panic on a difference, and only then remove them and write them again. After each boot `e2fsck -fn` returns 0, the superblock is clean and the checks of `extenttest` hold |
| `mixedtest` | Builds the seeded image without `extent` and converts it with `tune2fs -O extent`, so every file is indirect and the feature is on; the kernel grows the indirect `/big` into the double indirect range and cuts it back, and makes `/dir/mixed` and `/dir/mixed/new`; the host requires `e2fsck -fn` 0, flags 0 on the files that were there and 0x80000 on the two the kernel made |
| `font` | Regenerates `kernel/src/drivers/font_8x16.ign` from the Spleen package |
| `clean` | Removes `build/` |

## How it is built

Ignis compiles the whole kernel to one C unit, which clang compiles for `x86_64-unknown-none` with kernel flags (no red zone, no SSE in the kernel, `-mcmodel=kernel`). The few routines that cannot be written in Ignis are small `.S` files under `kernel/src/arch/x86_64/`: interrupt entry stubs, the code segment reload, the stack switch, the ring 3 entry and the `SYSCALL` stub, the per-CPU block, the fault probes, and the throwaway user programs of the boot self-tests. `ld.lld` links everything with `kernel/linker.ld`, and `mtools` writes the boot image. No cross GCC is involved.

User programs are Ignis projects under `user/` built with `std = false` and the small user standard library in `user/lib`, shared code in `common/` and one `sys` per system call ABI in `linux/` and `native/` (`std::sys` wraps the system calls in inline asm, `std::io` prints, `std::args` reads argv, `std::alloc` is a heap on `mmap`, `std::panic` is the shared panic handler; `Sys::exit` with a status above 255, which the kernel would cut to 8 bits, prints a line and ends with 255, and so does a `main` that returns one). The Makefile links each one after the entry stub `user/lib/linux/start.S` with `user/user.ld` into a static ELF64 at `0x400000` and packs it into the initramfs as `/bin/NAME`. The kernel runs `hello one two` at boot, before the keyboard line, and `run hello` at the prompt runs it again; `run PROGRAM ARG...` passes arguments.

## Layout

New to the code? [docs/READING.md](docs/READING.md) is a reading guide in the order the code runs, with a virtual address space map and the boot log explained line by line.

The kernel is split into subsystems. Each one is a directory under `kernel/src/` with a `mod.ign` facade, a namespace with the same name, and an import alias in `ignis.toml` (`import Mm from "@mm"`). Other subsystems import only the facade and call `Mm::Pmm::allocateFrame()`. The `//!` header of every `mod.ign` has the public API and the dependencies of its subsystem.

| Directory | Namespace | Alias | What is in it |
|---|---|---|---|
| `kernel/src/lib/` | `Lib` | `@lib` | `memcpy` and friends, integer formatting, the scancode ring buffer |
| `kernel/src/arch/` | `Arch` | `@arch` | CPU instructions, port I/O, GDT, IDT, PIC, PIT, context switch, ring 3 entry, the interrupt frame, x87/SSE state, SMEP/SMAP and fault probes, per-CPU data, all `.S` files (in `arch/x86_64/`) |
| `kernel/src/boot/` | `Boot` | `@boot` | Limine requests and responses, the higher half direct map |
| `kernel/src/drivers/` | `Drivers` | `@drivers` | COM1, the framebuffer console and its font, the PS/2 controller, the keyboard decoder |
| `kernel/src/acpi/` | `Acpi` | `@acpi` | RSDP, XSDT/RSDT, MADT and FADT parsing, the S5 sleep type |
| `kernel/src/mm/` | `Mm` | `@mm` | physical frames, page tables, address spaces, the kernel heap, Limine modules |
| `kernel/src/apic/` | `Apic` | `@apic` | local APIC and IOAPIC |
| `kernel/src/time/` | `Time` | `@time` | APIC timer calibration, the tick counter, uptime |
| `kernel/src/sched/` | `Sched` | `@sched` | the thread table and stacks, the run queue, sleep and timer preemption, wait queues and mutexes |
| `kernel/src/smp/` | `Smp` | `@smp` | starting the other processors |
| `kernel/src/pci/` | `Pci` | `@pci` | configuration space through ports 0xCF8/0xCFC, the scan of every bus, BAR sizing and mapping, capability lists |
| `kernel/src/virtio/` | `Virtio` | `@virtio` | the modern virtio PCI transport and the virtio-blk driver: one request at a time, completed by interrupt or polling, and the test hooks that fail a disk or delay a completion |
| `kernel/src/dev/` | `Dev` | `@dev` | the 4 KiB block cache over the virtio disks: LRU, dirty blocks, write-back, sync |
| `kernel/src/ext2/` | `Ext2` | `@ext2` | the ext2 reader, directory walker and writer (allocators, block map, truncate, directory records, create, mkdir, unlink, rmdir) over the block cache, and the extent trees of inodes that have them (`extents.ign`) |
| `kernel/src/fs/` | `Fs` | `@fs` | the initramfs (ustar), the file tree in memory and on the ext2 data disk mounted at `/disk` (nodes, the page cache with dirty and open marks and eviction, sync), descriptor tables and open files, pipes, the console line editor |
| `kernel/src/proc/` | `Proc` | `@proc` | process table, ELF loader, running a program from a path with arguments |
| `kernel/src/power/` | `Power` | `@power` | ACPI power-off (S5) and reset |
| `kernel/src/syscall/` | `Syscall` | `@syscall` | dispatch, the kernel operations, the Linux ABI table and handlers |
| `kernel/src/trap/` | `Trap` | `@trap` | the interrupt dispatcher, exception reports, GDT/IDT/`SYSCALL` setup with their log lines |
| `kernel/src/shell/` | `Shell` | `@shell` | the terminal loop and its commands |
| `kernel/src/tests/` | `Tests` | `@tests` | boot self-tests |
| `kernel/src/main.ign` | | | `kmain`: the boot order, one call per step |
| `kernel/src/panic.ign` | | | the panic handler |

The dependencies run one way, and the compiler rejects an import cycle. `Lib`, `Arch` and `Boot` import nothing else in the kernel, and each later subsystem imports only the ones before it. The table in [docs/READING.md](docs/READING.md) lists what every subsystem imports and why.

```
kernel/linker.ld               higher-half layout
user/lib/                      the user standard library (entry stub, syscalls, text output, argv)
user/hello/                    the first user program
user/sh/                       the shell
user/cat, ls, touch, mkdir, rm, rmdir, pwd/  the commands
user/reboot, shutdown/         reset and power off
user/fstest/                   ring 3 checks of the file system calls
user/disktest/                 ring 3 checks of the ext2 data disk at /disk, read-write and read-only
user/sync/                     the sync command
user/mmtest/                   ring 3 checks of mmap, munmap and std::alloc, and of writable shared mappings of disk files (`mmtest shared`)
user/nativetest/               ring 3 checks of the native ABI
user/stress/                   four processes on the file tree and memory at once
user/user.ld                   user program layout
initramfs/                     files packed into the initramfs next to the programs in /bin
boot/limine.conf               boot entry and the initramfs module
docs/READING.md                reading guide: subsystem by subsystem, address space map, annotated boot log
scripts/                       font generator, screenshot and key test drivers, the data disk image (with the programs `hello` and `fstest`) and its host gate, the compatibility image of `make compattest` and its gate, the extent and mixed images of `make extenttest`, `make extenttwobootest` and `make mixedtest` and their gate (`extentgate.sh`)
```

## Acknowledgements

The overall approach (Limine, one generated C unit, clang and lld, assembly entry stubs) follows [Vinix](https://github.com/vlang/vinix), the operating system written in V.

## License

GPL-3.0-only, the same as the Ignis compiler. See `LICENSE`.

The console font is Spleen 8x16 by Frederic Cambus, under the BSD 2-Clause license. See `THIRD_PARTY.md` and `LICENSES/`.
