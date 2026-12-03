# Reading the IgniOS source

This guide gives a reading order for the whole source tree. It follows the order in which the code runs, from the bootloader to the first user program. Each file has a short paragraph with what to look at and which concept document to read next to it. A map of the virtual address space and the boot log, annotated line by line, close the guide.

The kernel is split into subsystems, one directory each. The section "The subsystems" below says what each one owns and what it may import. Names in the text are written as the code writes them: `Mm::Pmm::allocateFrame` is the function `allocateFrame` in the namespace `Pmm` of the subsystem `Mm`, and it lives in `kernel/src/mm/pmm.ign`.

Every `.ign` file starts with a `//!` header that explains the file, and every declaration has a `///` comment. The `mod.ign` of a subsystem has its public API and its dependencies. The assembly files carry comments on every routine. Read the header of a file first, then the code.

## Quick path

1. Read `kernel/src/main.ign`, which is the boot sequence and is short, then the boot log below. They name every step.
2. Follow the parts below in order. Each part ends in something you can see in the boot log.
3. Run `make run-headless` and compare the output of `build/serial.log` with the annotated log.

## Concept documents

The concept documents explain the x86_64 and kernel background, and this guide refers to them by number ("doc 09"). They are the Atlas "Concepts" collection. The source comments point to the same numbers.

| Doc | Topic | Doc | Topic |
|---|---|---|---|
| 00 | Index and glossary | 08 | Physical memory |
| 01 | Boot | 09 | Paging |
| 02 | CPU modes and toolchain | 10 | Kernel heap |
| 03 | GDT and TSS | 11 | Debugging |
| 04 | Interrupts and exceptions | 12 | ACPI, IOAPIC and the APIC timer |
| 05 | Interrupt controllers | 13 | Kernel threads and scheduling |
| 06 | Devices and I/O | 14 | Address spaces and user mode |
| 07 | Framebuffer console | 15 | System calls and ELF programs |
| 16 | x87 and SSE state | 17 | SMEP, SMAP and fault probes |
| 18 | Per-CPU data and `swapgs` | 19 | Files: initramfs, VFS and descriptors |
| 20 | Memory mappings: `mmap` and a user heap | 21 | The native IgniOS ABI |
| 22 | Processes from user space and the shell | 23 | The process lifecycle: parents, waiting and killing |
| 24 | Locks: spinlocks, ranks, wait queues and mutexes | 25 | Locking the kernel: from interrupts off to explicit locks |
| 26 | Demand paging: frame references, reservations and a growing stack | 27 | Several processors: Limine MP, per-CPU state and IPIs |
| 28 | The page cache: file mappings and shared program text | 29 | User threads: clone, futex and TLB shootdown |
| 30 | Pipes, descriptor duplication and shell pipelines | 31 | PCI and a virtio-blk driver |
| 32 | A block cache and ext2 mounted read-only | 33 | Writing ext2: allocation, sync and page cache eviction |
| 34 | Programs and shared mappings on disk: write faults, open pages and SIGBUS | 35 | ext4 extents: ranges in a tree instead of block lists |

## The subsystems

Each subsystem is a directory under `kernel/src/` with a `mod.ign` facade. The facade declares the namespace (`export namespace Mm {}`) and imports the files that add to it, the same way `std/libc` does. `ignis.toml` has one alias per subsystem, so another subsystem writes `import Mm from "@mm"` and never imports a file inside the directory. A file that no import reaches is not compiled, even when assembly refers to its `@externName` symbols, which is why every file is listed in its facade.

| Directory | Namespace | Alias | Imports | Owns |
|---|---|---|---|---|
| `lib/` | `Lib` | `@lib` | nothing | `Mem`, `Format`, `ScancodeQueue`, `Rank`, `MutexRank` |
| `arch/` | `Arch` | `@arch` | nothing | `Cpu`, `Port`, `Gdt`, `Idt`, `Pic`, `Pit`, `Context`, `UserMode`, `InterruptFrame`, `Spin`, all `.S` files |
| `boot/` | `Boot` | `@boot` | nothing | `Limine`, `Hhdm` |
| `drivers/` | `Drivers` | `@drivers` | Arch, Boot, Lib | `Serial`, `Console`, `Color`, `Font`, `Ps2`, `Keyboard` |
| `acpi/` | `Acpi` | `@acpi` | Boot, Drivers | `Rsdp`, `Xsdt`, `Madt`, `Fadt`, `Table` |
| `mm/` | `Mm` | `@mm` | Arch, Boot, Drivers, Lib | `Pmm`, `Vmm`, `AddressSpace`, `Heap`, `Modules` |
| `apic/` | `Apic` | `@apic` | Acpi, Arch, Drivers, Mm | `Lapic`, `Ioapic` |
| `time/` | `Time` | `@time` | Apic, Arch, Drivers | `Timer` |
| `sched/` | `Sched` | `@sched` | Apic, Arch, Lib, Mm, Time | `Thread`, `Scheduler`, `Wait`, `Mutex` |
| `pci/` | `Pci` | `@pci` | Arch, Drivers, Lib, Mm | `Config`, `Devices` |
| `virtio/` | `Virtio` | `@virtio` | Acpi, Apic, Arch, Boot, Drivers, Lib, Mm, Pci, Sched, Time | `Device`, `Block` |
| `dev/` | `Dev` | `@dev` | Boot, Lib, Mm, Sched, Virtio | `Blocks` |
| `ext2/` | `Ext2` | `@ext2` | Boot, Dev, Lib, Mm, Virtio | `Reader`, `Extents`, `Directory`, `Writer`, the records `FileSystem`, `Inode`, `ExtentPath` and `ExtentWork` |
| `fs/` | `Fs` | `@fs` | Arch, Boot, Drivers, Ext2, Lib, Mm, Sched, Virtio | `Tar`, `Initramfs`, `Vfs`, `Files`, `Pipes`, `Tty`, `Mount` |
| `proc/` | `Proc` | `@proc` | Arch, Boot, Drivers, Fs, Lib, Mm, Sched, Time | `Process`, `Elf`, `Programs`, `Memory`, `User` |
| `power/` | `Power` | `@power` | Acpi, Apic, Arch, Drivers | power off and reset |
| `syscall/` | `Syscall` | `@syscall` | Arch, Drivers, Fs, Lib, Mm, Power, Proc, Sched, Time | `Operation`, `Core`, `Linux`, `Native` |
| `trap/` | `Trap` | `@trap` | Apic, Arch, Drivers, Fs, Proc, Sched, Time, Virtio | `Exception`, `Setup`, the dispatcher |
| `smp/` | `Smp` | `@smp` | Apic, Arch, Boot, Drivers, Mm, Sched, Time | `Smp` (start the processors) |
| `shell/` | `Shell` | `@shell` | Arch, Drivers, Fs, Pci, Proc, Sched, Time, Virtio | `Terminal`, `Commands`, `ThreadCommands` |
| `tests/` | `Tests` | `@tests` | Arch, Boot, Dev, Drivers, Ext2, Fs, Lib, Mm, Pci, Proc, Sched, Smp, Syscall, Time, Trap, Virtio | the boot self-tests |

`main.ign` imports every facade and `panic.ign`. The compiler rejects an import cycle, so the table is a layering: a subsystem imports only rows above it. A few places in it need a reason, because a plain layering would put them elsewhere.

- **`Apic` is not in `Arch`.** The local APIC maps its register page with `Mm::Vmm::map` and the IOAPIC reads the MADT, so they need `Mm` and `Acpi`. `Mm` imports `Arch`, so `Arch` cannot import them back. `Arch::Idt::initialize` takes the spurious vector as a parameter for the same reason.
- **`Trap` is not in `Arch`.** The dispatcher the interrupt stubs call reaches into the drivers, the clock, the scheduler and the processes. It also owns the GDT, IDT and `SYSCALL` setup steps that print a log line (`Trap::Setup`), because `Arch` cannot print.
- **The disk stack is `Pci`, `Virtio`, `Dev`, `Ext2`, then `Fs`.** Each imports the one before it: `Virtio::Block` finds its function through `Pci` and reaches its interrupt through `Apic`, `Dev::Blocks` caches the blocks `Virtio::Block` reads, `Ext2` keeps its metadata in `Dev::Blocks` and reads file data straight through `Virtio::Block`. `Fs` is the first subsystem that knows there is a disk: `Fs::Mount` finds the data disk by its serial and mounts it at `/disk`, and `Fs::Vfs` calls `Ext2::Reader` and `Ext2::Writer`. So `Fs` comes after all four in the table and before `Proc`, and `Sched` (the VFS and block cache mutexes) and `Apic` (the disk interrupts) come before the whole stack.
- **`Mm::Modules` is not in `Boot`.** It maps the module pages with `Mm::Vmm::mapRange`.
- **`Mm` and `Acpi` import `Drivers`** to print their boot report. `Drivers` imports none of them.

## Contents

| Part | Topic | Files |
|---|---|---|
| 1 | Build and boot | `Makefile`, `ignis.toml`, `kernel/linker.ld`, `boot/limine.conf`, `boot/mod.ign`, `boot/limine.ign` |
| 2 | The entry point | `main.ign`, `panic.ign`, the `mod.ign` files |
| 3 | Serial port, console and library | `lib/mod.ign`, `lib/format.ign`, `lib/mem.ign`, `arch/x86_64/io.ign`, `drivers/serial.ign`, `drivers/font.ign`, `drivers/font_8x16.ign`, `drivers/console.ign` |
| 4 | CPU tables and interrupts | `arch/x86_64/cpu.ign`, `gdt.ign`, `gdt_asm.S`, `idt.ign`, `interrupt_frame.ign`, `interrupt_asm.S`, `trap/dispatch.ign`, `trap/exception.ign`, `trap/setup.ign` |
| 5 | Memory | `boot/hhdm.ign`, `mm/pmm.ign`, `mm/vmm.ign`, `mm/heap.ign`, `mm/address_space.ign` |
| 6 | ACPI, APIC, the timer and power | `acpi/*.ign`, `power/mod.ign`, `arch/x86_64/pic.ign`, `apic/lapic.ign`, `apic/ioapic.ign`, `arch/x86_64/pit.ign`, `time/timer.ign` |
| 7 | Keyboard | `drivers/ps2.ign`, `lib/scancode_queue.ign`, `drivers/keyboard.ign`, `fs/tty.ign` |
| 8 | Threads, scheduling, locks, processors and the shell | `arch/x86_64/context.ign`, `context_asm.S`, `sched/thread.ign`, `sched/scheduler.ign`, `arch/x86_64/spinlock.ign`, `sched/sync.ign`, `smp/start.ign`, `tests/smp.ign`, `lib/rank.ign`, `shell/*.ign` |
| 9 | User mode | `arch/x86_64/usermode.ign`, `usermode_asm.S`, `proc/process.ign`, `syscall/*.ign`, `proc/elf.ign`, `mm/modules.ign`, `proc/programs.ign`, `user/` |
| 10 | Files | `initramfs/`, `fs/tar.ign`, `fs/initramfs.ign`, `fs/vfs.ign`, `fs/files.ign`, `fs/mount.ign`, `syscall/linux/files.ign`, `syscall/linux/sync.ign`, `user/fstest/`, `user/disktest/`, `user/sync/`, `user/cat/`, `user/ls/`, `user/touch/`, `user/mkdir/` |
| 11 | Boot self-tests | `tests/*.ign`, `arch/x86_64/user_test_asm.S` |
| 12 | Scripts | `scripts/` |

All paths are under `kernel/src/` unless they say otherwise. The assembly files and the architecture code are in `kernel/src/arch/x86_64/`.

---

## Part 1. Build and boot

Read these first. They define what the kernel is made of and how it gets the machine. Concept docs 01 and 02.

**`Makefile`.** The header comment draws the build pipeline. Ignis compiles all of `kernel/src/**/*.ign` to one C file, clang compiles it, clang assembles the `.S` files, `ld.lld` links them with `kernel/linker.ld`, and `mtools` puts the result in a FAT32 disk image. Look at `QEMU_FLAGS` (q35 machine, the `max` CPU model so SMEP and SMAP exist, OVMF firmware as two flash drives, `-no-reboot`) and at the `run-headless` target, which is the quickest way to see a boot. It checks the banner, the prompt and the i64 minimum line that `hello` prints. One thing to know: the link order of the `.S` objects follows the order of `find`, so the layout of `build/kernel.elf` can differ between checkouts.

**`ignis.toml`.** The Ignis project file. `std = false` means no standard library. The `cflags` comment explains each clang flag (no red zone, no SSE, kernel code model, no stack protector). The kernel never uses SSE, user programs may: `user/hello/ignis.toml` leaves it on. Doc 02.

**`kernel/linker.ld`.** Puts the kernel at `0xffffffff80000000` in three segments (text, rodata, data) with the page-aligned boundary symbols `__text_start` and so on. The table in the header shows the layout. `Mm::Vmm::mapKernelImage` uses these symbols to map each segment with its own permissions. Doc 01.

**`boot/limine.conf`.** The Limine configuration: the kernel path and the only module, the initramfs archive with the user programs in `/bin`. Doc 01.

**`boot/mod.ign` and `boot/limine.ign`.** The Limine boot protocol. A request is a global record with a fixed identifier that Limine finds by scanning the loaded image and answers by writing a pointer into its `response` field. Look at the diagram in the header and at `readResponse`, which reads the pointer with a volatile load because Limine wrote it behind the compiler's back. The memory map entry types are in the table above `MEMMAP_USABLE`. `requireBaseRevision` and `requireFramebuffer` are the two checks `kmain` makes before anything else. Doc 01.

## Part 2. The entry point

**`main.ign`.** `kmain` is the ELF entry point. The header lists the boot sequence with the subsystem and concept doc of each step, and the body follows it in order. `kmain` is a list of calls: each step belongs to a subsystem, and the subsystem prints its own boot log line (`Mm::Pmm::report`, `Apic::Lapic::report`, `Time::Timer::report` and so on). The self-tests of `Tests` run in the places where the subsystem they check is ready. Read `kmain` top to bottom. The comments in it give the reasons for the order of the GDT and IDT, of the PMM, VMM and heap, and of the keyboard last. Docs 01, 04 and 11.

**`panic.ign`.** `onPanic`, the one place every panic ends. The panic report goes to COM1 and, once it is up, to the console.

**The `mod.ign` files.** Read the header of each one when you enter a subsystem: it has the API table and the imports with the reason for each. Then read the namespaces it lists.

## Part 3. Serial port and console

**`lib/mod.ign`.** The library facade: the three files of `Lib`, which import nothing from the kernel.

**`arch/x86_64/io.ign`.** Two functions, `in` and `out` on a port. The header table lists every port the kernel uses and the file that uses it. Doc 06.

**`drivers/serial.ign`.** The COM1 driver, polled, no interrupts. The header has the register map and the values written by `initialize`. Look at the second write to `INTERRUPT_ENABLE` in `initialize`, which is the divisor high byte because DLAB is set. Doc 06.

**`lib/format.ign`.** Number to text through a callback, so serial and console share the code and nothing needs a buffer or a heap. Doc 06.

**`lib/mem.ign`.** `memcpy`, `memset`, `memmove` and `memcmp`, which clang calls on its own. They use `rep movsb` and `rep stosb` in inline assembly so that clang does not turn the loop back into a call to itself. Look at the direction flag handling in `move`. Doc 02.

**`drivers/font.ign` and `drivers/font_8x16.ign`.** The 8x16 bitmap font. `font_8x16.ign` is generated by `scripts/gen-font.py` and must not be edited by hand. `font.ign` has an example glyph bitmap and the address formula. Doc 07.

**`drivers/console.ign`.** The text console. Look at the geometry diagram (pitch and the pixel address formula), at the cell grid with its character and color arrays, and at how the cursor is drawn from the cell copy instead of reading the framebuffer back. Every public function holds the console lock and then the serial port lock, so a line is never interleaved with another thread's or processor's output; the panic report skips both locks, since it may come from code that holds one. Every byte is mirrored to COM1, which is why `build/serial.log` contains the whole screen. `printBanner` draws the banner and the framebuffer line. Doc 07.

## Part 4. CPU tables and interrupts

Read `gdt.ign` before `idt.ign`, because the IDT gates name a GDT selector and the double fault gate names a TSS stack. Docs 03 and 04.

**`arch/x86_64/cpu.ign`.** Short wrappers for `cli`, `sti`, `hlt`, `rdmsr`, `wrmsr`, `cpuid` and control registers. `saveAndDisableInterrupts` and `restoreInterrupts` turn interrupts off on this processor only; shared data is guarded by the locks of `spinlock.ign` and `sched/sync.ign`, ranked in `lib/rank.ign`. Doc 02.

**`arch/x86_64/gdt.ign` and `gdt_asm.S`.** The GDT has five entries and one TSS descriptor per processor: the table is shared, but `ltr` marks the descriptor it loads busy, so each processor needs its own, with its own TSS and double fault stack. The header decodes every descriptor value bit by bit and draws the TSS. The selector order (kernel code, kernel data, user data, user code) is the order `SYSCALL` and `SYSRET` need. `gdt_asm.S` reloads `CS` with a far return, because `CS` cannot be loaded with `mov`. Doc 03.

**`arch/x86_64/idt.ign`.** The 256-entry table. The header draws the 16-byte gate and explains the attribute byte `0x8E`. Only 50 gates are filled (vectors 0 to 48 and the APIC spurious vector 255). Doc 04.

**`arch/x86_64/interrupt_asm.S`.** One thunk per vector, then one common stub. The header draws what the stack looks like when the dispatcher runs, which is the `Arch::InterruptFrame` record of `interrupt_frame.ign`. Notice that the thunk pushes a dummy error code for the vectors where the CPU pushes none, so the frame has one shape. Doc 04.

**`trap/dispatch.ign`, `trap/exception.ign` and `trap/setup.ign`.** `Trap::dispatch` is the one place every vector arrives. The header diagram shows the routing. `exception.ign` has the table of exceptions: read `killUserProcess` and `isUserFault` for the rule that a fault in ring 3 kills the process and a fault in ring 0 halts the machine. `setup.ign` has the boot steps that install the GDT, the IDT, the x87 and SSE units, SMEP and SMAP and the `SYSCALL` registers and log what they did. `dispatch` starts with `clac`, because an interrupt from ring 3 keeps the user's AC flag, counts the entries that came with AC set so `Tests::User` can prove the `clac` works, and asks `Arch::Probe::recover` before it treats a ring 0 fault as fatal. A user page fault that `Proc::User::resolveFault` reports as `FAULT_IO` (the disk could not give the page of a disk file) or as `FAULT_BUS` (the page lies wholly past the end of a disk file, or a store to a hole found the disk full) ends the process with SIGBUS, status 135, through `killUserProcessWith`; a refused access stays SIGSEGV, 139. Doc 04.

**`arch/x86_64/fpu.ign`.** Turns on the x87 and SSE units (CR0 and CR4 bits in the header table) and saves and restores them with `fxsave64` and `fxrstor64`. The scheduler calls `save` and `restore` on every switch, so each thread has its own vector and floating point registers. The header explains why the switch is eager and not lazy. Doc 16.

**`arch/x86_64/protection.ign`, `probe.ign` and `probe_asm.S`.** SMEP and SMAP: ring 0 may not run or touch user pages. `allowUserAccess` and `forbidUserAccess` (`stac` and `clac`) open and close the window for code that has to read a user address directly. The probes are the two places where a ring 0 fault is not fatal: `Arch::Probe::recover` moves the saved RIP past the fault, which is how the self-test checks that SMEP and SMAP fault. Doc 17.

## Part 5. Memory

Read in this order: `hhdm`, `pmm`, `vmm`, `heap`, `address_space`. Each uses the one before. `mm/modules.ign` comes with part 9.

**`boot/hhdm.ign`.** Physical address `p` is at `offset + p` in the higher half direct map. Two functions. Doc 09.

**`mm/pmm.ign`.** The frame allocator, a bitmap with one bit per 4 KiB frame. The header shows how a bit maps to a frame number and an address, and where the bitmap itself is placed. A second bitmap marks the frames the allocator manages, so freeing a frame that was never usable panics instead of adding firmware or kernel memory to the free list. `allocateLargeFrame` hands out 2 MiB aligned runs of 512 frames. Frame 0 is never handed out so address 0 can mean "no frame". A third array holds a reference count per frame: `freeFrame` drops one and returns the frame only at zero, so a frame two spaces map survives the first teardown. `reserve` promises free frames to a lazy mapping; `allocateFrame` leaves them alone and `allocateReserved` takes them, which is the commit accounting of demand paging. Doc 08, 26.

**`mm/vmm.ign`.** The page tables. This is the longest explanation in the tree. The header shows the address split (9+9+9+9+12 bits), the page table entry bits, the PAT memory types and the virtual address space map. `initialize` has the numbered order of operations. The `*In` functions work on any PML4, which is what lets the same code build a process address space. `allowWriteIn` sets the writable bit of a present 4 KiB page and drops the local TLB entry, which is how the first store to a page of a writable shared mapping of a disk file makes it writable. Doc 09.

**`mm/heap.ign`.** A first-fit allocator over a region that grows on demand. The header draws the 16-byte block header, the address-ordered free list, how an aligned request splits a block and how a free merges neighbours. The compiler's allocation handlers (`onAllocate` and `onFree`) at the end of the namespace are what escaping closures use. Doc 10.

**`mm/address_space.ign`.** One PML4 per process. The lower half is private and the upper half is a copy of the kernel's 256 entries, so kernel mappings made later still show up in every process. The user-pointer functions (`copyFromUser` and the others) translate through the process page tables instead of dereferencing a user address, which is why SMAP costs the kernel nothing. A process may also hold 2 MiB pages (`mapLargePage`), and `destroy` frees them as their 512 frames. `prepareRange` builds the page tables of a range without mapping anything, so a later page fault there needs only its own frame. `makeWritable` is `allowWriteIn` for a user page; the caller holds the address space lock and sends `Sched::Shootdown::flush` after. Doc 14, 26.

## Part 6. ACPI, APIC and the timer

Docs 05 and 12.

**`acpi/mod.ign`, `rsdp.ign`, `xsdt.ign`, `madt.ign`, `table.ign`.** Finds the MADT through the RSDP and the XSDT. `mod.ign` draws the walk, `rsdp.ign` and `table.ign` show the structure layouts, `xsdt.ign` searches the root table by signature and `madt.ign` parses the interrupt controller entries. The parser reads every field byte by byte because the tables are packed. Only the local APIC address, the IOAPICs and the interrupt source overrides are kept.

**`arch/x86_64/pic.ign`.** The legacy 8259. The kernel remaps it to vectors `0x20` to `0x2F` and masks every line. The table in the header lists the four initialization words. It stays remapped so a spurious interrupt lands on a known vector.

**`apic/lapic.ign`.** The local APIC. Look at the register table and the LVT entry layout. `initialize` maps the page uncached, enables the APIC through the spurious vector register and sets LINT0 masked and LINT1 to NMI. Every processor sees its own APIC at the same address, so `initializeProcessor` only enables it. `sendIpi` and `sendIpiToOthers` write the interrupt command register: vector 49 stops a processor (`stopOthers`, before a panic, a reboot or a shutdown), vector 50 wakes an idle one. Doc 27.

**`apic/ioapic.ign`.** The IOAPIC and its redirection entries. The header shows the 64-bit entry bit by bit. `route` writes the high half before the low half, because the low write is the one that unmasks the pin.

**`pci/` and `virtio/`.** The first device found on a bus. `Pci::Devices::scan` reads each function's configuration through the ports 0xCF8/0xCFC, sizes its BARs with decoding off and walks its capability list; `mapBar` maps a BAR uncached from 0xFFFFA00000100000, since BARs can sit above 4 GiB where the direct map does not reach. `virtio/device.ign` finds the virtio structures through those capabilities and runs the start sequence of the virtio 1.1 specification (reset, features, one queue, DRIVER_OK); `virtio/block.ign` turns a read or a write into three descriptors (header, data, status byte), publishes them and sleeps until the device's interrupt wakes it, with a deadline of 30 s on the TSC (`Virtio::Block::TIMEOUT_TICKS`, the default of Linux's block layer) so a stuck device fails even while interrupts are off. A host whose `fsync` of the image waits for other writers answers a FLUSH late, and a request that timed out leaves the disk unusable for the rest of the boot, so the deadline has to be one a stalled host rarely reaches; it is a variable that the self-tests lower for their own timeout requests and restore. A timeout prints `virtio: blk BB:DD.F request timed out, disk unusable: flush sector 0 waited N ms`. A parked waiter belongs to no processor: the interrupt wakes it through `Sched::Scheduler::wake`, which sends a reschedule IPI to an idle processor, so a wake does not wait for the next tick (`Tests::VirtioBlock::runRemote` measures it); only a request that never completes waits out its timeout. The self-tests write only the disk whose serial reads `scratch`. Doc 31.

**`ext2/orphans.ign`.** The orphan list, which lets a truncation or a removal take more than one transaction (storage phase S8, task T3). `s_last_orphan` at offset 0xE8 of the ext superblock is the first inode of a list linked through the `i_dtime` of each inode, the later orphan first; an inode with no links is a removed file whose blocks and bit are not freed yet, one with links a file whose blocks past `i_size` are not (`e2fsck -fy` finishes the same list the same way, which the gate uses as its oracle). On a journaled mount `Ext2::Writer::truncateInSteps` and `destroyInSteps` (called by the VFS `truncate`, `Ext2::Writer::unlinkFile` and `removeDirectory`) free blocks in the loops of `freeFrom`, `freeEntries` and `Ext2::Extents::freeFrom` until the running transaction has no room for the next block (`Ext2::Journal::stepIsFull`); the step that stops zeroes the tail of the last block that stays, sets `i_size` (0 for a removal, whose link count is 0), `add`s the inode to the list in the same transaction and answers `Ext2::Writer::MORE`; `Fs::Vfs::finishOrphan` commits (the dirty file pages first, as every commit) and calls `resume`, which frees the next step of that inode (`cut` with the inode already listed), and so on until a step frees the last block, `unlink`s the inode from the list (the head moves on, or the inode that links to it takes its link) and, for a removal, ends it (`Ext2::Writer::finishDestroy`: `i_dtime`, the attribute block, the inode's bit). A step that frees nothing is `IO`, so the loop ends. An operation that fits in one transaction never touches the list. `truncate` and `destroyInode` themselves never answer `MORE`: the rollback of a failed change and the self-tests use them. The mount (`Fs::Mount::mountData`) asks `validate` before `Ext2::Writer::begin` writes anything: a head or a link below `s_first_ino` or past `s_inodes_count`, a list longer than the file system has inodes, an inode that does not read and one that is not allocated in its bitmap are `CORRUPT`, the list is left as it is and the mount is read-only (`REASON_ORPHAN_LIST`). After `begin`, `finish` finishes every inode from the head, committing between steps and at the end, and the mount logs `ext2: orphan list finished, T truncated, D removed, F not freed`; the list of a read-only mount is left alone. An inode that is not a regular file, a directory or a symlink with data blocks (`hasBlocks`: a device keeps its numbers in `i_block`, a fast symlink its target) frees no block, as `e2fsck -fy` does for each kind. An inode whose block map cannot be freed comes off the list all the same (its blocks stay allocated); an `IO` failure leaves it there for the next mount. `tests/orphans.ign` checks the bound, the refusals with the hold limit from 1 to 9, the stages of a truncation and a removal, two inodes on the list, several transactions through the VFS and the mount's pass on a clean, a stopped and a corrupt list; `make orphantest` and `make orphancrashtest` check it against `e2fsck -fy`.

**`dev/blocks.ign`, `ext2/` and `fs/mount.ign`.** The first file system on a disk. `Dev::Blocks` keeps 256 disk blocks of 4 KiB in frames, evicting the least recently used clean one; when every entry is dirty or referenced a miss first writes the dirty unreferenced blocks back in ascending order, and `get` fails with `FULL` only when every entry is referenced. `markDirty` marks a block, `sync` writes the dirty ones in ascending order and sends a FLUSH, and `discard` drops a block the file system freed. A journaled file system's disk is held (`hold`): the write-back of a full cache skips its dirty blocks, which only the checkpoint step of a commit writes, and a miss that finds as many dirty blocks as the transaction may hold is `FULL`. ext2's superblock, group descriptors, bitmaps, inode tables, directories and indirect blocks go through it; file data does not, it goes between a page cache frame and its block with one `Virtio::Block` request. `ext2/reader.ign` checks the superblock (revision 1, 4 KiB blocks, 128-byte inodes, `filetype` and the optional `extent`; anything it does not know, `64bit`, `flex_bg` and `meta_bg` included, refuses the mount with a named reason; a journal the kernel does not write, or a read-only-compatible feature but `sparse_super`, leaves it read-only; before any of that `mount` lets `Ext2::Journal` replay a pending journal, and after it a journal the kernel understands makes the mount journaled, below), finds an inode in its group and maps a file block through the direct, single and double indirect blocks, or through its extent tree when the inode has the extents flag (`ext2/extents.ign`, below); `ext2/directory.ign` walks directory records, refusing a record that runs past its block. `ext2/writer.ign` (`Ext2::Writer`) holds every change of the disk: `begin` marks the superblock not clean at the first write, the bitmap allocators move the free counts of the superblock and the group in the same call as the bit, `mapBlock` allocates a file block with the indirect blocks it needs, `truncate` frees them again and zeroes the tail of the new last block, and `syncAndMarkValid` is the last sync of a shutdown; on a journaled mount `sync` is the commit of the running transaction and a block freed in it is not allocated again before it commits. The header explains the one thing a reader of the code must know: the writer takes no lock, the caller holds the VFS lock. `ext2/entries.ign` adds the operations on directories in the same namespace: records added and removed, `createFile`, `makeDirectory`, `unlinkFile` and `removeDirectory`, whose order of writes (the inode before its record on create, the record before the inode on unlink) leaves lost space, never a record that names a freed inode. That order holds in memory and at a completed sync; without a journal the disk sees the blocks of a sync in ascending block order, and a full block cache writes back in ascending order outside any sync, so a crash in the middle of a sync can leave the image inconsistent; on a journaled mount no metadata block reaches the disk in place before its transaction is committed. Two features of images made by other tools are handled: a directory with an htree index (`dir_index`) loses its index flag the first time a record is added or removed, as in Linux's ext2 driver, and `destroyInode` drops one reference of the extended attribute block of an inode (`ext_attr`) and frees it with the last one (`removeDirectory`, and `unlinkFile` when the last link goes, check the block before they remove the record, so a corrupt one fails the call with the name still there); `make compattest` checks both with `e2fsck`. `Fs::Mount` mounts the disk whose serial is `data` at `/disk`, read-write when the reader left it so (a read-only mount logs a second line, `vfs: /disk is read-only, the file system REASON`): a node there is backed by an inode, a directory reads its records into child nodes on its first lookup, and a file page is read straight into its page cache frame. On a read-only mount every change under `/disk` is refused (`READ_ONLY`, `-EROFS`), in the order Linux uses. Docs 32 and 33.

**`ext2/journal.ign`.** The jbd2 journal of an ext4 image, replayed at mount and written by the kernel (storage phase S8, the first three tasks: replay, transactions, and operations larger than a transaction with the orphan list in `orphans.ign`; the crash tests at every point of a commit, `make commitcrashtest` and `make commitkilltest`, are the fourth). Read the header first: it draws the format (the journal superblock, descriptor, revoke and commit blocks, the 8-byte tag without checksums and the 16-byte UUID after a tag that lacks SAME_UUID, all big endian, unlike the rest of ext2), what is accepted and what is refused, and the passes. `Ext2::Reader::mount` calls `recoverAtMount` first. When the image has `has_journal` and either `RECOVER` (incompatible 0x4) is set or the journal superblock has a start block, it checks the ext superblock as the mount does with `RECOVER` ignored (so an image the kernel cannot read is refused with its own reason and nothing is replayed), finds the journal inode (`s_journal_inum`; an external journal, an inode that is not a regular file of at least 1024 blocks and a bad journal superblock are refused when the image needs recovery and left alone, read-only, when it does not), and runs `recover`: `walk` three times over the log, as `do_one_pass` of jbd2 does. The scan checks every descriptor and revoke block, finds the first sequence number without a commit block (a transaction that was not committed is not applied) and counts the revoke records; the revoke pass puts them in a hash table of block number to the highest sequence number that revoked it; the replay pass writes every tagged block of the committed transactions to its place in log order (the later copy wins), skipping a block a record covers (a record of sequence R covers the transactions up to R, not later ones) and putting the jbd2 magic back on a block whose tag has ESCAPE. The log wraps from the last block to `s_first`, and a log longer than the journal is `CORRUPT`. Nothing is written until the scan has ended without an error. A malformed descriptor or revoke block (a UUID or count that runs past its block, a block number past the file system) refuses the mount with the disk untouched when its transaction has a commit block; when it has none, a write torn by a power cut, the log ends there as a missing commit block ends it and the transactions before it are replayed (the scan counts the tags of a bad descriptor as jbd2 does, marks the sequence number suspect and decides at the commit block). Then FLUSH, the journal superblock gets `s_start` 0 and a sequence number two past the last replayed transaction (as jbd2 sets it), `RECOVER` is cleared, FLUSH. The journal's blocks and the replayed ones are read and written one 4 KiB request at a time through `Virtio::Block`, not through `Dev::Blocks`; the journal inode and its map are read through the cache, so a replay ends with `Dev::Blocks::forget` of the disk, before anything else reads a block. Features the kernel does not write or read (64-bit block numbers, checksums, asynchronous commit, fast commit) come with phase S9: a clean journal with them stays read-only, a pending one is refused. The mount then goes on as for a clean journal, and `Fs::Mount` logs `ext2: journal recovered, N transactions, B blocks written, R blocks revoked` before the usual lines. After the replay `Ext2::Reader::mount` calls `open`, which makes the mount writable and journaled when the journal is empty, internal, version 2 with no unknown feature and the image has no unknown read-only feature (otherwise it stays read-only with its reason): it keeps a copy of the journal inode, the next sequence number and two bitmaps of the file system's blocks (freed and allocated in the running transaction) in the slot of the disk, and holds the disk in the block cache. There is one running transaction, the metadata blocks dirty in the cache; `Ext2::Writer::sync` commits it (so `sync`, `fsync`, `fdatasync`, the sync before power and `begin` do) and the VFS commits when an operation leaves it with 128 dirty blocks or more, after writing every dirty file page of the disk (ordered mode). A commit does, in this order, so that Linux and `e2fsck` recover every state a power cut can leave: `RECOVER` set in the superblock on the disk and in the cached copy, the descriptor blocks and the logged blocks written from `s_first` (a block that starts with the magic is logged with its first four bytes zeroed and ESCAPE), the journal superblock gets `s_start` and the sequence number, FLUSH; the commit block, FLUSH; the blocks in place (`Dev::Blocks::sync`); the journal superblock gets `s_start` 0 and the next sequence number, FLUSH; `RECOVER` cleared. The first tag of a descriptor block is followed by the journal's UUID and the others are SAME_UUID; more than 508 dirty blocks would take more descriptor blocks. The log positions are resolved before anything is written, so a failure there leaves the disk as it was; a failure after the commit block (steps 2 to 4) aborts the journal, since it then holds a transaction the kernel can no longer account for, and the next mount replays it. No revoke records are written: a block freed in the running transaction is dropped from the cache (never logged) and is not allocated again before the transaction commits unless that transaction allocated it. `armStop` makes `commit` return after a step, which the self-tests and `make commitreplaytest` use, and `armStopAfter` lets some commits through first, which `make orphancrashtest` uses to stop in the middle of an operation that takes several transactions. A transaction does not outgrow its limit: `hasRoom(fs, bound)` is true while the dirty blocks plus `bound` stay under the limit of `Dev::Blocks::hold`, the VFS entries ask it before they start (`OPERATION_BLOCKS`, 64, for `create`, `mkdir`, `write` and a first store to a mapped page, `STEP_RESERVE`, 72, for `truncate` and `remove`, which free block after block) and commit first when it is false, so none meets `FULL` after it dirtied its first block (a limit lowered below the bound makes the operation `IO` before it changes anything; the largest operation of the self-tests dirties 7 blocks). `stepIsFull` is what the freeing loops of a truncation ask before each block: true when the transaction has no room left for `STEP_RESERVE` blocks (or the test hook `setStepBlocks` says so), only while a truncation that may be staged runs (`setStepping`).

**`ext2/extents.ign`.** The extent tree of an inode whose `i_flags` has 0x80000, on an image with the `extent` feature: the 60 bytes of `i_block` are the root of a tree of nodes (a 12-byte header with the magic 0xF30A, then 12-byte entries; 4 in the root, 340 in a block), where an index entry names the node below and a leaf entry is an extent, a run of file blocks and the disk block it starts at. Read the header first: it draws the format, the lookup, the corruption rules and the writing steps. The inode decides the format, not the mount, so one image can hold inodes of both kinds, and nothing outside `ext2/` knows which. The pieces, in the order to read them:

- **The lookup.** `Ext2::Extents::find` (`walk` without the file block limit) goes from the root to the leaf that covers a file block, reading one block through `Dev::Blocks` per level, and fills an `Ext2::ExtentPath`: the node block and the entry taken at each level, and at the leaf the covering extent or the position a new one would take. At an index node it takes the last entry whose key is at or below the file block. `map` is `find` for a caller that wants the disk block only, 0 for a hole and for an unwritten extent (length above 32768, which reads as zeros). `checkHeader`, `searchIndex` and `searchLeaf` check a node whole before any entry is trusted, and a tree that breaks a rule is `CORRUPT` (`EIO` for the caller), never a panic: the depth is bounded by 5 and each child must be one level lower, so a node that points at itself or at a cycle ends in a status after at most 5 reads.
- **The path and the work.** A change starts from the same walk, then `openPath` holds the cache entry of every node on the path in an `Ext2::ExtentWork`, which also keeps the blocks allocated up front for new nodes (`makeNode`); `drop` releases every reference together.
- **Insert.** `Ext2::Writer::mapBlock` of an extent inode is `mapNew`: it answers a mapped block as it is (an unwritten extent is `IO` and nothing changes), allocates a disk block next to its neighbours in the file (`Ext2::Writer::allocateNear`, which takes the goal block itself when it is free) and records it with `insert`. `place` joins the block to the extent before it, or after it, when the disk blocks are adjacent and the extent is written and shorter than 32768; otherwise it adds an extent of one block in order.
- **Split and growth.** A full leaf gives its second half to a new block and its parent a new entry (`split`); a full index node does the same; a full root moves into a block of its own and keeps one index entry, so the tree is a level deeper (`grow`), up to 5 levels. The blocks all of that needs are counted and allocated before any node changes, and `giveBack` frees them, the data block too, when one cannot be found, so a `NO_SPACE` leaves the tree, `i_blocks` and the free counts as they were. An index key is always the first key of its node, so a change of a first key goes up the path (`correctKeys`). `insert` takes `room`, the entries a new node gets: 340 for every caller but a self-test, which passes 4 to reach depth 5 on a small disk.
- **The cut.** `Ext2::Writer::truncate` of an extent inode is `freeFrom`: it works from the last extent down (`removeLast`), frees an extent whole or cuts it from its end, frees a node that loses its last entry and leaves it out of its parent (`removeNodes`), and then folds a root with one entry back into the root while the entries fit (`shrink`). The tree blocks count 8 sectors each in `i_blocks`, the root counts none.

The seam is narrow. `Ext2::Reader::blockOf` dispatches on the flag, so `readFileBlock`, the directory iterator, the VFS and the program loader read an extent file as any other. `Ext2::Writer::mapBlock` and `truncate` dispatch the same way (`destroyInode` goes through `truncate`), `newInode` takes the file system and gives an inode with the flag and an empty root when the feature is on (`Extents::start`), and `startBlock` makes the first block of a new inode, which `makeDirectory` uses. `Fs::Vfs::pageLimit` stops at `Ext2::Reader::FILE_BLOCK_LIMIT` for both formats. Doc 35.

**`fs/vfs.ign` on a disk.** Read the headers "Read-write disk" and "Eviction". A change of a disk node goes to `Ext2::Writer` and to the tree in the same call, so a failure leaves them agreeing. `write` works a page at a time: cache the page, `mapBlock` (the block is allocated now, so `ENOSPC` belongs to the `write`), copy the bytes, mark the page dirty in `Fs::Node.dirty`; nothing is written to the disk until a sync. Writes and `truncate` stop at 64 MiB (`TOO_LARGE`, `-EFBIG`), while a disk file larger than that is read to its end. A file that grows past its end (by `ftruncate`, or by a write that starts past it) first has the bytes of its old last block zeroed from the old size, in the cached page (marked dirty) or on the disk, because a block can hold other bytes past the end of its file. A file whose inode has more than one link is `READ_ONLY` for writes, and so is a writable `MAP_SHARED` mapping of it (`checkSharedWriter`, `READ_ONLY`, `-EROFS`), which also stops at 64 MiB (`TOO_LARGE`, `-EFBIG`). `syncNode` and `syncAll` write the dirty pages and then `Ext2::Writer::sync`; `syncAndMarkValid` is the sync before a reboot or shutdown, and `resumeDisk` marks the disk in use again if the machine stays up. The cache of disk pages is bounded: `makeRoom` runs before a page is filled and, at `diskPageLimit` (8192 pages), `evictDiskPages` drops pages in tree order, clean ones first and then dirty ones after a write-back; `allocateCacheFrame` does the same when no frame is free. A page is evictable only when its frame has one reference, so a mapped page stays, and a failed write-back keeps the page dirty. Eviction is safe without a pin because every use of a cache frame happens under the VFS lock. Read the header "Mapped stores" for the writable shared mappings: a store through a mapping tells the kernel nothing, so its pages are mapped read-only and the first store faults into `openForStore`, which checks that the page lies within the file, allocates the block of a hole (`mapBlock`, so a full disk is the fault's, and the write-back still allocates nothing) and marks the page dirty and open. `Fs::Node.dirty` keeps both marks in one byte per page (`DIRTY_MARK`, `OPEN_MARK`) and `openPages` counts the open ones. A sync writes an open page and keeps it dirty, because a mapping may store to it again with no fault and no walk from a node to its mappers exists to write-protect it again; when the last writable mapping goes (`removeSharedWriter`) `closeOpenPages` clears the open marks and the next sync cleans the pages. `writeBackPage` zeroes the bytes of the last page past the size first, and a growth zeroes the cached bytes it covers (`zeroCached`), so a store past the end never reaches the disk or shows in a longer file. `truncate` refuses with `BUSY` a cut that would cut a page with the open mark, wholly or in its tail (`cutsOpenPage`), since the writable page table entry of such a page cannot be found and a store through it after the cut would be lost; Linux allows the cut and gives a bus error at the next touch. Doc 34.

**`arch/x86_64/pit.ign`.** The 8254 timer as a stopwatch: channel 2, mode 0, polled through port `0x61`. Used once.

**`time/timer.ign`.** Measures the APIC timer against the PIT for 50 ms, derives the initial count for 100 Hz, and starts the timer in periodic mode. The interrupt handler only increments a counter. The header shows the calibration arithmetic with the numbers from a real run.

**`acpi/fadt.ign` and `power/mod.ign`.** Turning the machine off and resetting it. `Acpi::Fadt` reads the PM1 control ports, the SMI command port and the reset register from the FADT, and finds the S5 sleep type by looking for the AML encoding of `Name (_S5_, Package {...})` in the DSDT; the header draws the bytes. `Power` puts the chipset in ACPI mode when it is not, writes `SLP_TYP` and `SLP_EN`, and resets through the FADT register or the 8042. The native `POWER` call and Linux `reboot(2)` reach them; `make powertest` checks both. Both first call `Syscall::Core::syncForPower`, which takes the VFS lock, writes every dirty page and block and marks the superblock clean while the scheduler and interrupts still work, and keeps the lock held until `Power` has reset or powered off; a sync that fails is printed and the machine goes down anyway. `make run` boots without `-no-reboot`, so `reboot` boots again instead of ending QEMU.

## Part 7. Keyboard

Doc 06. `kmain` enables the keyboard last, but the path it uses runs through the IOAPIC route set up in part 6.

**`drivers/ps2.ign`.** The 8042 controller. The header gives the status bits and the configuration byte. `handleInterrupt` runs in the IRQ1 handler and moves bytes into the queue.

**`lib/scancode_queue.ign`.** A single-producer single-consumer ring buffer between the interrupt handler and the terminal. There is no lock. Each side writes only its own index, and every access is volatile.

**`drivers/keyboard.ign`.** The scancode set 1 decoder with a US layout. The header lists the make codes and draws the state machine. It handles Shift, Caps Lock, Ctrl (a letter with Ctrl decodes to its control code, Ctrl+D to 4), the `0xE0` prefix and the six-byte Pause sequence. `Drivers::Keyboard::initialize` brings the controller up and prints the keyboard line.

**`fs/tty.ign`.** Line input, like a Unix terminal in canonical mode: echo, Backspace, Enter, and Ctrl+D for the end of input. It is the clearest example of a wait queue that loses no wake-up: a reader checks the scancode queue and goes to sleep in one step under the tty spinlock, and the keyboard interrupt wakes the queue (`keysArrived`) after it pushed the byte, so a key that arrives in between still wakes the reader, on any processor. `readLine` serves the kernel terminal; `read` serves descriptor 0 of a program and keeps the rest of a line for the next read. It lives in `Fs` rather than `Drivers` because waiting needs the scheduler, which sits above the drivers.

## Part 8. Threads, scheduling and the shell

Doc 13.

**`arch/x86_64/context.ign` and `context_asm.S`.** The context switch. A thread that is not running is a saved stack pointer. The header of `context_asm.S` draws the stack of a thread that has never run, and the trampoline that starts it. A switch is an ordinary function call that pushes six registers, swaps `rsp` and pops six registers. It must run with interrupts off.

**`sched/thread.ign`.** The thread table: one slot per thread, its state and its stack, and the 512-byte x87 and SSE area of each slot. The header has the state diagram and the layout of a thread stack with its guard page.

**`sched/scheduler.ign`.** The run queue, sleeping and the timer-driven preemption. The header has the call chain from the timer interrupt to a switch. Look at how a dead thread's stack is freed by the next thread (`reapZombie`), because a thread cannot free the stack it is running on. Sleeping and waking are here and not in a file of their own, because `sleep` calls `switchToNext` and `switchToNext` calls the wake-up scan. `join` blocks a thread until another one is gone: the thread that frees the dead one (`reapZombie`) makes its waiters ready, so a waiter runs once, not once per tick. `switchToNext` also swaps the x87 and SSE state. With several processors there is still one run queue under one lock; each processor's running slot and zombie live in its per-CPU block, each has an idle thread of its own, and a mask of idle processors decides who gets a reschedule IPI when a thread becomes ready (`kickIdleProcessor`, `onReschedule`). Doc 27.

**`arch/x86_64/spinlock.ign` and `sched/sync.ign`.** The lock primitives, phase C1 of the concurrency proposal; no subsystem uses them yet. A spinlock takes its word with `xchg` and, while held, raises the per-CPU preemption counter (`gs:[24]`) so the timer tick defers any thread switch; `lockIrq` also turns interrupts off for data a handler touches. Every lock has a rank: a CPU takes spinlocks in rising rank order and releases them in reverse, and a violation panics, which turns a lock-order deadlock into a boot failure. `sync.ign` adds wait queues, where a thread queues itself and releases the spinlock with interrupts off so no wake-up is lost, and a mutex whose waiters sleep. Mutex ranks follow the thread, and a mutex cannot be taken while a spinlock is held. The scheduler panics when a thread yields or sleeps with a spinlock held. Phase C2 (doc 25) put every subsystem behind these locks: `lib/rank.ign` gives every lock its rank in one table, with the chains that decide the order. The run queue lock is held across a context switch and released by the thread switched in. Doc 24.

**`shell/terminal.ign`.** Where the boot thread ends up: it runs `/bin/sh` and waits for it, and when the shell ends it becomes the kernel terminal, a prompt, a line from `Drivers::Tty::readLine`, a command.

**`shell/commands.ign` and `shell/thread_commands.ign`.** The commands: `uptime`, `ps`, `threads` and `run PROGRAM [ARG...]`. `reboot` and `shutdown` are programs in `/bin`. Any other line that is not blank runs as a program, so `cat /etc/motd` is `run cat /etc/motd`.

## Part 9. User mode

Docs 14 and 15.

**`arch/x86_64/usermode.ign` and `usermode_asm.S`.** How the CPU enters and leaves ring 3. `ignis_enter_user` builds an `iretq` frame. `initialize` programs `IA32_STAR`, `IA32_LSTAR` and `IA32_FMASK`, and the header shows the bit fields. The `SYSCALL` entry stub in `usermode_asm.S` is the most delicate code in the tree: it switches stacks by hand through the per-CPU block, builds the same frame the interrupt stub builds, and refuses to execute `SYSRET` with a non-canonical return address.

**`arch/x86_64/cpu_local.ign` and `cpu_local_asm.S`.** The per-CPU block behind the GS base. The header has the table of the two GS MSRs in ring 0 and ring 3, and the list of every place that runs `swapgs`: the `SYSCALL` entry and exit, the interrupt stub when the saved CS is ring 3, and the first entry to ring 3. There is one 64-byte block per processor, with its index at `gs:[40]` and the running thread's slot and zombie at `gs:[48]` and `gs:[56]`, each read in one instruction so a thread that moves to another processor never reads a stale value. Doc 18, 27.

**`smp/start.ign`.** The other processors. Limine starts them before the kernel runs and parks each one on a word of its `MpInfo`; `startProcessors` gives each an index and writes its entry point there. Each one loads the kernel page tables first, then its own GDT slot, TSS and per-CPU block, the shared IDT, the FPU, SMEP/SMAP, the `SYSCALL` MSRs and its local APIC, reports itself online and waits. After the single-processor self-tests, `releaseProcessors` creates their idle threads and lets them start their APIC timers and join the scheduler. Only processor 0's tick advances time, and device interrupts stay on processor 0. Doc 27.

**`proc/process.ign`.** The process table. A process is a slot, its threads and the address space they share, which the process owns and which is destroyed after its last thread is reaped. The header draws the lifetime from `startElf` to `wait`, which returns once the last thread is gone. Ending a thread (`exit`) and ending the process (`exit_group`, a kill, a fault) are separate: the first status of a process-wide end wins, and every thread leaves at its next return from the kernel. Doc 29. Each process records its parent, and only the parent may wait for it; `releaseChildren` frees the children of a process that ends, or makes the running ones orphans that are freed when they end, so no slot stays taken. `waitAny` parks the caller (`Sched::Scheduler::park`) until a child ends and `wakeParent` wakes it. `kill` marks a process and wakes it from a sleep, a wait or a keyboard read (`Sched::Scheduler::interrupt`, `Drivers::Tty::cancel`); `checkKill`, at the end of every system call and every interrupt from ring 3, ends it with status 137, so a process never dies in the middle of kernel code. The table holds 64 processes; the descriptor and region tables of each grow on the heap.

**`syscall/dispatch.ign`, `operation.ign` and `linux/`.** Two-step dispatch: the call number maps to an operation through a per-process table, then the operation runs. `dispatch.ign` draws the flow, `operation.ign` has the ABI independent operations, `linux/table.ign` lists the calls, `linux/files.ign` (part 10) and `linux/nanosleep.ign` are the handlers, and `linux/errno.ign` turns the status codes of `Fs` into errno values. `native/` is the second ABI, chosen by the IgniOS ELF note that `Proc::Elf::findAbi` looks for: `native/table.ign` has its call numbers, `native/status.ign` its published status codes, `native/calls.ign` the handlers, which put the status in RAX and the value in RDX; its header has the argument rules (paths as pointer and length, `ROOT` for `/`, `CURRENT` for the current directory; `SPAWN` with its arguments packed as NUL-terminated strings, which the kernel counts before it trusts them; `WAIT`), the open flags, the 32-byte info record and the directory entry layout. `core.ign` moves bytes for both ABIs with the user pointers checked, so they cannot drift apart. Doc 21. Every user pointer goes through `Mm::AddressSpace::copyFromUser`, `copyToUser` or `copyStringFromUser`, and a bad one is `-EFAULT`.

**`proc/elf.ign`.** The ELF64 loader. The header maps the segments of `build/user/hello.elf` to user addresses and shows the header structures. It refuses a segment that is both writable and executable. It reads the file through the page cache and maps nothing (a path under `/disk` loads the same way, each page read from the disk when the process first touches it): each `PT_LOAD` becomes a lazy file region, staged until `launch` picks the process slot. Text and read-only data share the cache frames, data is copied on its first write, and the page that holds the end of a writable segment's file bytes is a private copy with a zeroed tail, which is how `.bss` reads zero. A read that fails inside the file is `ERR_IO`, not a short file: `statusOf` turns it into `Fs::Vfs::IO` and `Proc::Process::startElfStatus` reports it, so the native `SPAWN` says `IO` where every other refusal is `INVALID`. While a program runs, its file, on the disk too, can be neither written, truncated, removed, nor mapped shared and writable. Doc 28, 34.

**`mm/modules.ign` and `proc/programs.ign`.** `Mm::Modules` maps the Limine modules and finds one by its configuration string; the only one is the initramfs. `Proc::Programs::run` splits a command line into arguments, looks the program up in the file tree (`/bin/NAME` for a name without a slash) and starts it. `Proc::Process::buildStack` writes the Linux initial stack: argc, argv, an empty envp, the auxiliary vector and the strings, with the diagram in its comment.

**`proc/memory.ign` and `syscall/linux/memory.ign`.** `mmap` and `munmap`. `Proc::Memory` keeps a heap table of regions per process that grows from 32 to 1024 entries, hands out addresses downwards from `0x7F0000000000`, and turns the protection into page table bits (W for write, NX unless execute, nothing mapped for `PROT_NONE`). An anonymous region is lazy: `map` builds its page tables and reserves one frame per page, and `resolve` gives a page its zeroed frame on first access, from a page fault or a system call copy. A file region names its node and takes its pages from the page cache: a private one maps the cache frame read-only and copies a page into a reserved frame on its first write (copy on write), a shared one maps the cache frame itself, so its writes reach an in-memory file at once. A shared region of a disk file mapped writable is different (`resolveSharedDisk`): its pages are mapped without the writable bit, and the first store to each one calls `Fs::Vfs::openForStore`, then `Mm::AddressSpace::makeWritable` and `Sched::Shootdown::flush`, so the kernel knows which pages were written; a kernel copy into the mapping takes the same path. A fault wholly past the end of a disk file, shared or private, is `BUS_ERROR` (SIGBUS): a mapping never grows the file. A store to a hole of a full disk is `BUS_ERROR` too, and the pages of a program image's bss, which are not file pages, are not affected. In-memory files keep zero pages past their end. The ELF segments are file regions too, so every process of a program shares its text. `unmap` trims or splits regions, frees the touched pages, drops the references on cache frames and returns the rest of the reservation. The stack grows the same way, on demand, down to 8 MiB below its top (`growStack`). The Linux side checks the arguments (the header has the table), accepts exactly one of `MAP_PRIVATE` and `MAP_SHARED` (a writable shared mapping needs a descriptor open for writing, and after that is `-EROFS` for a disk file with more than one link, `-EFBIG` for a range past 64 MiB and `-EBUSY` for a running program's file), and refuses `MAP_SHARED | MAP_ANONYMOUS`, `MAP_FIXED` and write with execute. An `offset` plus `length` that overflows 64 bits is `-EOVERFLOW` for every file mapping (`Syscall::Core::rangeWraps`; the native status is `TOO_LARGE`), checked after the descriptor and before its access mode, as Linux does, except that a `length` more than the mapping area holds (`Proc::Memory::isMappable`) is `-ENOMEM` first when the range also wraps (the area is fixed; Linux's `-ENOMEM` depends on the free address space, so a `length` of exactly the area with a wrapping `offset` is `-EOVERFLOW` here); the header of `syscall/linux/memory.ign` lists where `mmap` still differs from Linux. There is no `msync`; the stores of a disk mapping reach the disk with `sync`, `fsync`, `fdatasync` and the sync of `reboot` and `shutdown`. `user/mmtest` checks all of it from ring 3. Doc 20, 26, 34.

**`proc/user.ign`.** The copies between the kernel and the running process's memory that every system call uses. Each one first resolves the pages of its range through the regions (`Proc::Memory::resolve`), exactly as a page fault from ring 3 would, so a `read` into a buffer the program never touched works; then it copies through `Mm::AddressSpace`. `resolveFault` is the same decision for the page fault handler, which the trap dispatcher asks before it kills a process. It tells a refused access (`FAULT_REFUSED`, which kills with 139) from a disk that failed (`FAULT_IO`, SIGBUS) and from a page that cannot exist (`FAULT_BUS`, SIGBUS); a copy reports both as a failed copy, `-EFAULT`. Doc 26.

**`proc/futex.ign`, `syscall/linux/thread.ign` and `sched/shootdown.ign`.** The thread calls. `clone` starts a thread of the caller's process that resumes at the same instruction with the caller's registers, RAX 0, its own stack, tid and FS base; `futex` keeps waiters in 32 buckets keyed by address space and address, and compares the word under the bucket lock so a wake that follows a store is never lost; a thread that ends clears its tid word and wakes one waiter, which is how a join works. Before a page of a space with several threads is freed or replaced, `Sched::Shootdown::flush` sends an IPI to every other processor that has that space loaded and waits until each one reloaded CR3. Doc 29.

**`user/lib/linux/thread.ign` and `user/threadtest/`.** A small thread library on those calls (spawn on a mapped stack with a TLS block, join on the cleared tid, a futex mutex) and the program that checks it from ring 3: an exact count under the mutex, threads on two processors at once, per-thread TLS, and an `exit_group`, a kill, a fault or a sibling's `munmap` ending or reaching every thread. The table in its header lists the checks and modes.

**`user/lib/common/alloc.ign`.** `std::alloc`, the heap of user programs: first-fit over 64 KiB arenas from `mmap`, an address-ordered free list that merges neighbours, and a mapping of its own for a block over 16 KiB, given back with `munmap`. It also defines the compiler's `@allocHandler` and `@freeHandler`, so closures that capture values work in a program that imports it. The header draws both block layouts.

**`user/lib/native/` and `user/nativetest/`.** The native flavour of the library, which `hello`, `cat`, `ls`, `touch` and `mkdir` use; `fstest` and `mmtest` stay on the Linux flavour so both ABIs keep a ring 3 test. `start.S` carries the IgniOS note (a section that `user/user.ld` places at the start of rodata and in a `PT_NOTE` segment) and ends the program with `Sys::exit`, the native `EXIT`. `sys.ign` returns a `Sys::Result` (status, value) from the raw calls and the same portable `i64` functions as the Linux flavour, so `io` and `args` build against both. `nativetest` checks the convention from ring 3, and `stress` runs four processes on the file tree and memory at once to exercise the locks.

**`user/`.** The user side. `lib/linux/start.S` is `_start`, the entry point of every program: it reads argc and argv from the initial stack, calls the program's `main`, because a compiled function cannot start on a stack that holds no return address, and passes what `main` returns to `Sys::exit` (`ignis_exit`). `lib/linux/sys.ign` wraps the `syscall` instruction and offers a portable layer (`Sys::FileInfo`, `info`, `infoAt`, `readEntry`) over the Linux structures, `lib/common/io.ign` prints, `lib/common/args.ign` reads argv, `lib/common/panic.ign` is the `@panicHandler` every program imports with `import _ from "std::panic"` (a freestanding program without one does not compile), and `hello/src/main.ign` is the first program. `user/user.ld` places programs at `0x400000`. `Sys::exit` in both flavours of the library takes a status up to 255, which is what the kernel keeps: a larger one prints a line and ends the program with 255, so a check number above 255 cannot be cut to 8 bits and read as another one. The start code applies the same limit to the value `main` returns.

## Part 10. Files

Doc 19.

**`initramfs/` and the `$(INITRAMFS)` rule of the `Makefile`.** The files the kernel boots with. The Makefile copies `initramfs/` and the user programs (in `/bin`) to `build/initramfs/` and packs that directory as a ustar archive with fixed owner, group and times, so the archive depends only on the files. `boot/limine.conf` loads it as the module `initramfs`.

**`fs/tar.ign`.** The ustar reader. The header has the block layout and the table of header fields. `next` reads one member and checks everything before it trusts it: the checksum, the magic, the octal numbers, that the data lies inside the archive, and the member type. Look at `normalize`, which turns `./a/./b//c/` into `a/b/c` and refuses a `..` component, so an archive cannot name a file outside its tree.

**`fs/initramfs.ign`.** Finds the module, walks every member once and refuses to boot if one is malformed. Later readers can then trust the archive. The data is never copied: it stays where Limine loaded it.

**`fs/vfs.ign`.** The file tree. Every file and directory is a `Fs::Node` on the heap, and a directory keeps its children in a linked list in creation order. The header has the path rules (`.`, `..`, repeated and trailing slashes, the `NAME_MAX` and `PATH_MAX` limits) and the table of status codes with the Linux error each one becomes. Files are limited to 64 MiB (`MAX_FILE_SIZE`, `-EFBIG` past it) for writing, checked before anything is allocated. Look at `seedEntry`, which builds the tree from the archive without copying file data, and at `reserve`, which copies a seeded file to the heap the first time it is written (copy on write), so the read-only archive is never touched. One mutex, the VFS lock, guards the whole tree, the node data, every descriptor table and every current directory; `Fs::Files` takes it inside each operation, and every function of the tree checks that the caller holds it (`requireLock`), so a forgotten lock fails the boot instead of racing. A program being loaded pins its file, which may then be neither removed nor written. Each file also has a page cache, a table of frames filled on the first fault of a mapping: a cached page of an in-memory file is the only copy of its bytes, and `read`, `write` and `truncate` go to the frame when there is one. A disk file lives in its page cache between reads and syncs (see "`fs/vfs.ign` on a disk" in part 6). `mappings`, `images` and `sharedWriters` count the regions that name a file, refusing removal, writes to a running program and the start of a program mapped shared and writable. Doc 28.

**`fs/files.ign`.** Descriptors and open files. The header draws a descriptor table: descriptors 0, 1 and 2 of a new process share one console open file, and an open file is freed with its last descriptor. The flags and status codes are this module's own, not Linux's, so another ABI can use the same functions. `Proc::Process::launch` calls `openStandard` and `finishCurrent` calls `closeAll`. `remove` deletes a file or an empty directory by path, and refuses one that a descriptor has open (`BUSY`): an open file holds a pointer to its node, so the node must outlive it. Each table also keeps the process's current directory, where relative paths start; a current directory counts as open too. `Fs::Vfs::pathOf` turns a node back into its absolute path for `getcwd`. Every use of an open file borrows it under the VFS lock and releases it after, so a sibling thread's `close` never frees an open file another thread is still reading, even one asleep on a pipe; `dropLocked` is the one place an open file is freed. `fs/pipe.ign` is the pipe: a 4 KiB ring, a count of read ends and of write ends, and the threads waiting on each side, which park as a futex waiter does. Doc 30.

**`syscall/linux/files.ign`.** The Linux side: `read`, `write`, `openat`, `close`, `lseek`, `fstat`, `newfstatat`, `getdents64`, `mkdirat`, `unlinkat`, `chdir` and `getcwd`. The header has the `openat` flag table and the byte layouts of `struct stat` and `struct linux_dirent64`. Each handler checks the user pointer first, copies paths with `Mm::AddressSpace::copyStringFromUser`, translates the Linux flags to `Fs::Files` flags, and turns the status it gets back into an errno with `errorFor` (`linux/errno.ign`). `AT_FDCWD` is the process's current directory, which `chdir` changes and `getcwd` reports.

**`user/fstest/`.** A ring 3 program that checks each call and each error the way a Linux program sees them, and exits with the number of the first check that failed. The table in its header lists the checks.

**`user/sh/`.** The shell, a native program: a loop that prints `> `, reads a line from descriptor 0, splits it into words, runs the built-ins `cd` and `exit`, and starts anything else with `SPAWN` and `WAIT`. It splits `|`, `<`, `>` and `>>` into operators, checks every program and opens every redirection before it starts anything, then starts each stage with `SPAWN_WITH` and the three descriptors it needs (a pipe between stages, a file at either end, its own console otherwise), closes its copies at once so the last reader sees end of file, and waits for every stage. The header lists the syntax, the error messages and the limits (no quotes, variables or background jobs). Doc 30.

**`user/cat/`, `user/ls/`, `user/touch/`, `user/mkdir/`, `user/rm/`, `user/rmdir/` and `user/pwd/`.** The commands, each one a short Ignis program on `std::sys`. Each header has a table of what it does in each case and the exact error line, in the format of GNU coreutils (`ls: cannot access '/nope': No such file or directory`). `cat` maps a regular file with `mmap` and writes it out, 64 KiB per call at most, and falls back to `read` for anything else; with no argument it copies the keyboard until Ctrl+D; `ls` lists with `Sys::readEntry`, which hides `.` and `..`; `touch` opens with `O_CREAT | O_RDONLY` and takes `-EISDIR` (an existing directory) as success, as GNU touch does. `Sys::errorText` in `user/lib/linux/sys.ign` is their `strerror`.

**`syscall/linux/sync.ign`, `user/sync/` and `user/disktest/`.** The calls that make the disk durable. `sync` (162) writes every dirty page and block, `fsync` (74) and `fdatasync` (75, the same call) write one file's dirty pages and then the metadata and a FLUSH, and `ftruncate` (77) cuts or extends a file open for writing; the header lists the errors and their order, which is Linux's: a negative length is `-EINVAL` before the descriptor is looked at, and a directory is `-EINVAL`, not `-EISDIR`. `sync` returns 0 even when the disk fails, as Linux's does, and prints a line on the console; `fsync` and the native `SYNC` (27) report `-EIO`. None of them marks the superblock clean: only the sync of `reboot` and `shutdown` does. They also write the pages stored to through a writable `MAP_SHARED` mapping, after `munmap` and after the process ended, and `ftruncate` is `-EBUSY` for a cut below a page such a mapping may still store to. `/bin/sync` is the native `SYNC` call and prints nothing unless it fails. `user/disktest/` is a ring 3 program with numbered checks on `/disk`: the reads and mappings on both mounts, the read-only suite (chosen by the file `/disk/dir/read-only` on the journal image), and on a read-write mount create, append, truncate, holes, the 64 MiB limit, the errno matrix, `sync`, a full disk and the space it gives back, and `persist`, whose role (write a tree, or find it and remove it) comes from the disk. On the image of `make extenttest` the directory `/disk/dir/extents` marks the format: the suite expects the `st_blocks` of an extent tree (no indirect blocks, so `big` 120 and `huge` 10240 where the indirect image gives 128 and 10264) and has checks 16-19 and 86-89, which read `frag`, `deep` and `unwritten` (sizes, `st_blocks`, `read` at chosen offsets, whole files in chunks, `MAP_PRIVATE` mappings, one of them across a leaf of `deep`) against the layout they were built with (data blocks that hold their file block number, holes and unwritten extents as zeros); there is no `/disk/dir/read-only` there, since the image mounts read-write. The table in its header lists the checks.

## Part 11. Boot self-tests

**`tests/`.** One file per check, run by `kmain` where the subsystem is ready. Each prints one line and panics on the first violation, so a boot that continues has passed it. The tests use only the public functions of the subsystems. `pmm.ign`, `vmm.ign`, `heap.ign`, `address_space.ign`, `timer.ign` and `context.ign` check the primitives, `initramfs.ign` feeds the ustar reader one malformed header per error code, `vfs.ign` walks the path rules and every status code of the file tree, `user.ign` also runs `/bin/fstest`, `/bin/mmtest` with its four forbidden accesses, and the programs `run` must refuse, `address_space.ign` including a 2 MiB user page. `protection.ign` checks that SMAP and SMEP fault. `scheduler.ign` runs round-robin order, sleeping, a full table, one address space per thread and preemption of threads that never yield. `locks.ign` checks the spinlock, the preemption counter, lock ranks, wait queues and the mutex, each against the bug it guards. `user.ign` and `arch/x86_64/user_test_asm.S` hold sixteen throwaway ring 3 programs. Seven behave (exit, registers, spin, a spin with RFLAGS.AC set, system calls, the x87 and SSE check that runs as two processes, and a 200 ms nap that `wait` must block on) and nine do something forbidden. The kernel must kill each of the nine with the right status. `cpu_local.ign` runs last and checks that every way in and out of ring 3 left the GS bases balanced. The disk tests run after the driver's own: `blocks.ign` checks the block cache (write-back when it is full, `FULL`, a failing disk, `sync`), `ext2.ign` the reader, `extents.ign` the extent trees it reads, `writer.ign` the writer on the seeded image and on a scratch disk laid out with four groups (allocators, block map, truncate, directory records, create, mkdir, unlink, rmdir) and leaves `/dir/kept` for the host gate (a `/dir/kept` of a previous boot is read back first, its text and pattern bytes checked, and then removed; on the extent image its parts that look at the indirect layout are left out and the inode, attribute and directory parts run on extent inodes), `extent_writer.ign` the extent trees written, `journal.ign` (`Tests::Journal`, after `Tests::ExtentWriter`) the jbd2 reader on blocks built in memory (big-endian fields, descriptor tags with and without their UUID, revoke counts and the table, sequence numbers across 2^32, the log wrap, every refusal of the journal superblock and its feature words) and, on the scratch disk, replays of small journals (a log that wraps with an escaped block, a revoke and an unfinished transaction; the later copy of a block; a revoke older than a later copy and sequence numbers that wrap; a revoke and a block of one transaction; malformed blocks that end the log when torn and are `CORRUPT`, with nothing written, when committed), `commit.ign` (`Tests::Commit`, after `Tests::Journal`) the transactions the kernel writes (the journal at scratch block 100, 40 blocks, with the commit stopped after step 1 and after step 2 and the log read back the way a replay reads it, escape, three descriptor blocks of 3 tags, blocks freed in the transaction, a held disk with every cache entry dirty, a transaction that does not fit) and, after the mount, on a journaled data disk through the VFS (the data block of a new file on the disk and the inode table and bitmap blocks only in the journal after step 1, in place after the commit, a create that has no room for a transaction is `IO` and writes nothing) and, for the image of `make commitreplaytest`, the changes that are stopped after step 2 and read back after the replay, `mount.ign` the VFS on `/disk` (dirty pages written only by a sync, a failing sync, truncate, links, descriptors), and `eviction.ign` the page cache limit (a lowered limit, mapped pages kept, no free frame, dirty pages written back, a failing disk, 400 MiB of `vast` at the default limit). `disk_program.ign` runs programs from `/disk` (the seeded `hello` and `fstest`, copies, two hand-made programs of six pages): each ends with the status of its twin in `/bin`, only the header page and the touched pages are read, the pages are evictable after the program ends, a program runs over a page cache limit of 3 pages, the rules of a running program's file hold on the disk, and a disk that fails at the start is `IO` and one that fails at a later fault is SIGBUS; `runImages` does the program image checks of `Tests::ProgramImage` on files of the disk. `disk_mapping.ign` has two parts: `runKernel` looks at what ring 3 cannot see (the page table bits, the dirty and open marks, the blocks of the inode, the bytes of the disk block read around the cache, a region split by a partial `munmap` counting a writer for each piece, the page that starts exactly at the end of a file, a store that found the disk full leaving its page read-only), and `run` makes processes of `mmtest shared MODE` store through writable shared mappings and checks what is left, in the cache and on the disk. The modes are `store`, `verify` and `persist` (stores in the direct, single and double indirect ranges, into holes and over written pages, then a sync, an fsync, an unmap or nothing), `refuse` (every refusal with its errno, `EOVERFLOW` and `ENOMEM` included), `past-end` (also the page that starts exactly at the end of a file), `past-truncate`, `cut-store` and `cut` (SIGBUS past the end and past a cut, the refused cut), `full`, `peer`, `loop` with `leave` (two writers of one file, one of which ends while the other keeps storing), `hold-map`, `threads` (the shootdown of the first store) and `churn` (processes and threads storing, writing, syncing and cutting on every processor). `mmtest rules busy|free` and `hold` check the rules of a running program's file. `seeded.ign` tells them whether the data disk is the image the Makefile builds, its twin made with extents (`isExtent`, true for `isSeeded` too, since the same files are there) or the converted image of `make mixedtest` (`isMixed`, not `isSeeded`), and each skips with a line saying why when it is not (the two new ones skip on a read-only mount too). `user.ign` runs `disktest`, then `disktest quick`, and `mmtest disk-touch` against a disk marked broken to see SIGBUS; on the image of `make compattest` (recognised by its UUID, not by a file) it runs `disktest compat` instead; no test writes any other disk (a read-write mount still updates the superblock's write time and mount count). `extents.ign` (`Tests::Extents`, after `Tests::Ext2`) checks the reader in three parts: roots built in memory (four extents with holes, the first and last block of each and the ones around them, an extent of 32768 blocks, an unwritten one, a disk block above 32 bits, the empty root, then every corruption of a root, one at a time, and that the flag alone picks the format); trees on the scratch disk (three leaves with every boundary, chains of depth 1 to 5 in which the walk reads exactly `depth` blocks, depth 6 refused with no read, a child of the wrong depth, a node that points at itself and cycles that end in a status after at most 5 reads, a child at 0, past the file system or unreadable, a full leaf of 340 entries and one of 341, and no cache reference left); and on the extent image every block of `/dir/extents/frag`, `deep` and `unwritten` against the layout, and the bytes of every data block. `extent_writer.ign` (`Tests::ExtentWriter`, after `Tests::Writer`) checks the writer against a model it keeps (a plain array of file block to disk block) and `checkTree`, a walk of the tree that does not use `Ext2::Extents`: the format of a new inode, joins, new extents in order, the 32768 limit, unwritten extents never extended, trees grown with nodes of 4 entries to depth 5 on the scratch disk and cut back in steps to an empty root with the free counts back at their start, `NO_SPACE` rolled back and `TOO_LARGE` on a full depth-5 path; on the extent image the inodes `makeDirectory` and `createFile` make, a file written in order (one extent), two files written alternately (a leaf at the 5th extent, a split at the 341st, a depth-2 tree at the 851st), scattered writes, every shape cut back, an unwritten extent that refuses a write, corrupt trees that make `mapBlock` and `truncate` fail with nothing changed and an indirect inode that keeps its map; a `/dir/ext` that a previous boot left (`make extenttwobootest`) is read back first, size, depth of the tree and every byte, and removed before the files are made again; on the image of `make mixedtest` an indirect file grown into the double indirect range and cut back, and files made next to it that have extents. `crash.ign` (`Tests::CommitCrash`, called by `Tests::Commit::runCrash`, on the image of `make commitreplaytest` only) is what `make commitcrashtest` and `make commitkilltest` boot: with a `/case` file (`STEP TAGS`) the first boot commits a marker, makes the changes of the crash image, stops their commit after the step and halts, and the second boot (the marker is there) checks that the changes are there after a stop after step 2 or later and not after step 1; with a second virtio disk of serial `kill` it runs for ever a workload in `/kill` (files made and written, cut, removed in steps of 3 blocks, directories, a commit every second round) for the host to kill, and without that disk, on an image that has `/kill`, it reads every file of the workload back. `commit.ign` also checks, with the request trace of `Virtio::Block` (`traceStart`, `traceCount`, `traceIsFlush`, `traceSector`), the writes and FLUSHes of a commit in the order of the journal header (FLUSH after the journal superblock, after the commit block, after the blocks in place and after the journal is marked empty) and the stop in the middle of the in-place writes. `virtio_block.ign` also measures the wake of a waiter parked on another processor, and `Virtio::Block` has test hooks next to `markBroken`: `markWritesBroken` (writes fail, reads work), `publishedCount` (the requests in the available ring, which the delayed-completion test waits on before it kicks) and the count and last sector of the completed writes, which `mount.ign` uses to see the order a sync writes in and `eviction.ign` to fail a write-back at the write.

## Part 12. Scripts

**`scripts/keytest.sh`, `scripts/shelltest.sh`, `scripts/powertest.sh` and `scripts/screenshot.sh`.** Boot QEMU headless, wait for the prompt on the serial log, and drive the QEMU monitor (`sendkey`, `screendump`). `keytest.sh` also checks the echo, and that each typed line ran as a program. `shelltest.sh` types one command at a time, waits for the next prompt, and compares what each command printed, line for line, with the session in the script; an entry can type more lines after its command, and Ctrl+D, for a program that reads the keyboard. `powertest.sh` runs QEMU without `-no-reboot`, types `disktest persist` and `reboot`, waits for the second boot, where `disktest persist` finds the tree and removes it, types `shutdown`, and requires QEMU to exit by itself. **`scripts/twoboottest.sh`** boots QEMU twice on one data disk image and runs the disk gate after each boot; with `DISK_FORMAT=extent` (`make extenttwobootest`, on the extent image) it also runs `extentgate.sh check` after each. **`scripts/diskgate.sh`** is that gate on the host: `e2fsck -fn` must return 0, `debugfs` must read back the trees the tests leave (`/dir/kept`, `/dir/left`, the seeded files byte for byte), and `clean` checks that the superblock says clean after a `reboot` or `shutdown`; with a checksum it checks that an image the kernel must not write is unchanged. **`scripts/compatgate.sh`** is the gate of `make compattest`: it builds an image with `dir_index` and `ext_attr` (a directory of 400 files indexed by `e2fsck -D`, files with extended attributes, some sharing a block by two or three), five short files whose last block holds stale bytes, boots it, and afterwards requires `e2fsck -fn` to return 0, the free counts to agree and the names and bytes to be what `disktest compat` left. It then boots a copy with another UUID and a file `/compat`, which no test may write: only `s_wtime` and `s_mnt_count` of its superblock may differ. **`scripts/extentgate.sh`** builds and checks the images of `make extenttest` and `make mixedtest`. `build` makes the seeded tree with `mke2fs -O extent` (the same inode numbers) and adds, with `debugfs`, `/dir/extents/frag` (more than 4 extents, a root that points at a leaf), `deep` (2000 extents of one block, depth 2) and `unwritten` (written, unwritten and hole blocks; `debugfs fallocate` makes the unwritten extents and the disk blocks under them hold 0xEE), without root or a loop device; `check` runs after the boot and requires the features `dumpe2fs` shows, the trees and block counts `debugfs` sees, every file byte for byte, and the files the kernel wrote (`/dir/ext/seq`, `twoa` and `twob`, the flag 0x80000 on every inode it made, and the extent counts and depths of their trees). `mixed-build` and `mixed-check` do the same for the image converted with `tune2fs -O extent`, where the inodes that were there must keep the flag 0 and the two the kernel made have 0x80000. `diskgate.sh` takes `DISK_FORMAT=extent` for the block counts and the listing of the extent image, and its `check-persist` for the listing and the extents flag of what the first boot of `extenttwobootest` made. **`scripts/journalgate.sh`** builds and checks the images of `make replaytest`, one per case, each with its own UUID, made without root or a loop device from the seeded tree plus a file `/dir/jfile`. `debugfs -w` (`journal_open`, `journal_write`, `journal_close`) leaves transactions in the journal without replaying them: five committed transactions and an uncommitted one with a later copy of a block, a revoke, a block revoked and logged again, and an escaped block; the same first transaction with `RECOVER` cleared and in a journal with extents; `RECOVER` with an empty log. A script writes the journal blocks where `debugfs` cannot (a log that starts at the last block, one that wraps in its data blocks with sequence numbers that wrap past 2^32, a revoke and a block of one transaction; torn transactions after a good one; two descriptors in one transaction, tags without SAME_UUID after the first, 40 revoke records; a replay of the inode table block the mount had cached, whose root inode the mount must then see changed) and every refusal (an external journal, a directory or a short inode 8, a journal superblock with no magic, another type, another block size, a bad `s_first`, `s_maxlen` or `s_start`, `CSUM_V3` or the checksum feature, a UUID or a revoke count that runs past its block, a block number past the disk); the host `e2fsck` replays the hand-written logs too. `boot` runs QEMU until the self-tests after the mount have run. `check` requires, after a replay, `e2fsck -fn` 0, no `needs_recovery`, a journal start of 0, an empty `logdump`, the logged blocks byte for byte (the revoked and unfinished ones as they were) and the image the same, block for block, as a copy of the image before the boot that `e2fsck -fy` replays, but for `s_wtime` and `s_lastcheck`, which only `e2fsck` sets; for an image the kernel refuses or has nothing to replay in, the same bytes as before and the refusal line. **`scripts/mkdiskroot.py`** writes the files that `mke2fs -d` copies into the data disk image, the programs `hello` and `fstest` among them (copies of the built ELF files named on its command line). The gate also compares those with the ELF files (`ELF_DIR`, `build/user` by default), the four files of `/dir/mapped` that `mmtest shared store` wrote through writable shared mappings (`/dir/mapkept` after the first boot of `twoboottest.sh`, which stores through a mapping and shuts down without a sync), and the copy of `hello` that the shell wrote (`check-copy` for `shelltest.sh`, after the plain `check` that every boot gets; `/dir/copied` for `twoboottest.sh`, whose second boot runs it). **`scripts/gen-font.py`** regenerates `drivers/font_8x16.ign` from the Spleen BDF file. **`flake.nix`** provides the toolchain.

---

## Virtual address space map

Paging is set up in `mm/vmm.ign`. The kernel uses one PML4 entry per region so the regions cannot collide. See doc 09.

```text
0x0000000000000000  ┌──────────────────────────────────────────┐
                    │ page 0: never mapped (null pointers)     │
0x0000000000400000  ├──────────────────────────────────────────┤
                    │ user program: text, rodata, data, bss    │  PML4 0..255
                    │ (from the ELF, one region per segment)   │  private to each
0x0000100000000000  ├──────────────────────────────────────────┤  process
                    │ mmap regions, handed out downwards from  │
                    │ 0x00007F0000000000 (Proc::Memory)        │
0x00007FFFFFFF7000  ├──────────────────────────────────────────┤
                    │ user stack: grows on demand, up to 8 MiB │
0x00007FFFFFFFF000  ├──────────────────────────────────────────┤
                    │ USER_LIMIT: this page is never mapped    │
0x0000800000000000  ├─ - - - - non-canonical hole - - - - - - -┤
0xFFFF800000000000  ├──────────────────────────────────────────┤  PML4 256
                    │ direct map: physical p at offset + p     │
0xFFFFA00000000000  ├──────────────────────────────────────────┤  PML4 320
                    │ local APIC page (uncached)               │
0xFFFFA00000010000  │ IOAPIC pages, one per chip (uncached)    │
0xFFFFB00000000000  ├──────────────────────────────────────────┤  PML4 352
                    │ thread kernel stacks, 20 KiB per slot    │
0xFFFFC00000000000  ├──────────────────────────────────────────┤  PML4 384
                    │ kernel heap (up to 256 MiB)              │
0xFFFFE00000000000  ├──────────────────────────────────────────┤  PML4 448
                    │ TEST_ADDRESS, used by self-tests         │
0xFFFFFFFF80000000  ├──────────────────────────────────────────┤  PML4 511,
                    │ kernel image: text, rodata, data, bss    │  PDPT 510
                    └──────────────────────────────────────────┘
```

| Region | Starts at | Set up by | Notes |
|---|---|---|---|
| User program | `0x400000` | `Proc::Elf::load` | Each `PT_LOAD` segment gets its own pages. Writable pages are never executable. |
| User stack | `0x7FFFFFFF7000` to `0x7FFFFFFFF000` | `Proc::Process::mapStack` | 8 zeroed pages, no-execute. The first stack pointer is the top minus 8. |
| Direct map | `0xFFFF800000000000` | `Mm::Vmm::mapDirectMap` | The offset is Limine's. Uses 2 MiB pages where it can. The kernel image is left out. The framebuffer is mapped write-combining. |
| APIC pages | `0xFFFFA00000000000` | `Apic::Lapic::initialize`, `Apic::Ioapic::initialize` | Uncached. |
| Thread stacks | `0xFFFFB00000000000` | `Sched::Thread::createThread` | 5 pages per slot, the lowest is an unmapped guard page. |
| Kernel heap | `0xFFFFC00000000000` | `Mm::Heap::grow` | 16 pages at a time, 256 MiB at most. |
| Test page | `0xFFFFE00000000000` | `Tests::Vmm::run` | Mapped and unmapped by the tests. |
| Kernel image | `0xFFFFFFFF80000000` | `Mm::Vmm::mapKernelImage` | Text is read and execute, rodata is read, data and bss are read and write. |

Physical memory is not drawn because it depends on the machine. `Mm::Pmm` takes it from the Limine memory map: only `usable` regions are handed out, frame 0 is never handed out, and the two bitmaps sit in the first usable region at or above 1 MiB that is large enough.

## Three paths worth tracing

Follow each one with the code open. They connect the parts above.

| Path | Steps |
|---|---|
| A key press | keyboard, 8042, IRQ1, IOAPIC pin 1, vector `0x21`, `interrupt_asm.S` thunk 33, `Trap::dispatch`, `Drivers::Ps2::handleInterrupt`, `Lib::ScancodeQueue::push`, `Apic::Lapic::endOfInterrupt`, `Fs::Tty::keysArrived` wakes the readers. The reader editing a line pops the byte and `Drivers::Keyboard::decode` turns it into a character. |
| A preemption | LAPIC timer, vector `0x30`, `Trap::dispatch`, `Time::Timer::handleTick`, `Apic::Lapic::endOfInterrupt`, `Sched::Scheduler::onTick`, `switchToNext`, `Arch::Context::switchTo`, `ignis_switch_context`. The other thread returns from its own `switchTo` and finishes its own interrupt. |
| A system call | `syscall` in ring 3, `ignis_syscall_entry` (`swapgs`, the kernel stack from `gs:[8]`), `Syscall::dispatch`, `Syscall::Linux::write`, `Mm::AddressSpace::copyFromUser`, `Drivers::Console::writeChar`, `swapgs`, `sysretq`. |

## The boot log, line by line

This is the serial log of `make run-headless` (`build/serial.log`) on the QEMU q35 machine with the `max` CPU model, OVMF and 256 MiB of RAM. Values such as addresses, tick counts and the number of switches vary between runs and machines, and the explanation says when a value is fixed by the code. "Serial only" marks lines that `kmain` writes to COM1 before the console exists or deliberately not to the screen. Every other line is on the screen too.

The log starts with firmware output (terminal escape sequences and `BdsDxe: loading Boot0002 ...`). It comes from OVMF before Limine runs and is not the kernel.

### Early boot (serial only)

```text
IgniOS booting
```
`Drivers::Serial::initialize` finished and `kmain` wrote the first line (`main.ign`). Limine has handed over control. The kernel runs in ring 0 on Limine's stack with interrupts off.

```text
gdt: cs=0x0000000000000008 tr=0x0000000000000028
```
`Trap::Setup::initializeGdt` read `CS` and the task register back from the CPU. `0x08` is the kernel code selector and `0x28` the TSS selector, which proves the far return and `ltr` in `Arch::Gdt::initialize` worked. Doc 03.

```text
idt: 50 gates loaded
```
`Arch::Idt::initialize` filled 49 gates (vectors 0 to 48) and the spurious vector 255. The text is a constant in `Trap::Setup::initializeIdt`, not a count. Doc 04.

```text
fpu: x87 and SSE enabled, control bits 0x0000000000000602, 512-byte FXSAVE area per thread, saved on every switch
```
`Trap::Setup::initializeFpu`. `0x602` combines CR0.MP (`0x2`) with CR4.OSFXSR (`0x200`) and CR4.OSXMMEXCPT (`0x400`); CR0.EM and CR0.TS are clear. The initial x87 and SSE state every thread starts from was saved right after. Doc 16.

### The screen comes up

```text
 IgniOS  an x86_64 kernel written in Ignis
```
`Drivers::Console::printBanner`, the first console line (`Drivers::Console::initialize` ran just before). Yellow on blue, then cyan on black.

```text
framebuffer: 1280x800, pitch 5120, bpp 32, 160x50 cells
```
`Drivers::Console::reportFramebuffer`. From the Limine framebuffer: 1280 by 800 pixels, 5120 bytes per row (1280 x 4, no padding here), 32 bits per pixel. The console grid is 1280 / 8 = 160 columns by 800 / 16 = 50 rows. Doc 07.

```text
memory map: 35 entries, hhdm offset 0xffff800000000000
```
`Mm::Pmm::reportMemoryMap`. The Limine memory map has 35 entries (the firmware's layout, which depends on the CPU model). `0xffff800000000000` is where physical address 0 appears in virtual memory (the direct map). Doc 08.

### Memory

```text
pmm: 53469 usable frames, 53465 free (208 MiB)
```
`Mm::Pmm::initialize` counted 53469 usable 4 KiB frames, and `Mm::Pmm::report` printed the line. Four are already taken: they hold the two bitmaps, used and managed (2 x 1024 words of 8 bytes = 16 KiB = 4 frames). The size in MiB is `free * 4 / 1024` with integer division. Doc 08.

```text
pmm: self-test ok, reservations included
```
`Tests::Pmm::run` allocated and freed 8 frames and checked alignment, uniqueness, the free count and reuse, and that `isAllocated` is false for the kernel image's first physical frame (from Limine, since the VMM is not up yet), which was never usable. Then it reserved every available frame: `allocateFrame` and a second reservation were refused while `allocateReserved` still got a frame, and giving the reservation back restored both.

```text
vmm: cr3 switched, cr3 0x0000000000001000, pml4 0x0000000000001000
```
`Mm::Vmm::initialize` built the kernel page tables and loaded CR3, and `Mm::Vmm::report` printed the line. The PML4 is at physical address `0x1000`, which is frame 1: the lowest free frame, since frame 0 is never handed out. Both numbers are the same because `Mm::Vmm::rootTable` is the CR3 value. Doc 09.

```text
vmm: self-test ok
```
`Tests::Vmm::run` mapped a frame at a test address, wrote through it, read it through the direct map, and unmapped it.

```text
modules: initramfs is /initramfs.tar, 204800 bytes at 0xffff80000a09c000
```
The Limine module from `boot/limine.conf`. `initramfs` is the `module_string`, `/initramfs.tar` the path. `Mm::Modules::initialize` mapped its pages read only. The address is in the direct map, so the file sits at physical `0xa09c000`. Doc 15.

```text
heap: self-test ok, 1092 KiB mapped, 0 bytes in use
```
`Tests::Heap::run` checked alignment, reuse, merging, growth (it allocates 1 MiB) and the compiler allocation handlers. 1092 KiB of heap pages stayed mapped and every block was freed. Doc 10.

```text
initramfs: 204800 bytes, 15 files with 191563 bytes of data, 3 directories
initramfs: self-test ok, 6 malformed headers refused, 2 valid ones read, etc/motd read back
```
`Fs::Initramfs::initialize` walked the archive: `etc/motd` and the fourteen programs in `bin` (`cat`, `fstest`, `hello`, `ls`, `mkdir`, `mmtest`, `nativetest`, `pwd`, `reboot`, `rm`, `rmdir`, `sh`, `shutdown`, `touch`) are the files, and `.`, `bin` and `etc` the directories. The size is a multiple of 10240 bytes because tar pads the archive to whole records. `Tests::Initramfs::run` then fed the reader one broken header per error code (checksum, magic, a non-octal number, a `..` path, a symbolic link, data past the end), a file and a directory with a prefix, and compared `etc/motd` with the text it should hold.

```text
vfs: 20 nodes, 191563 bytes in files, seeded from the initramfs
vfs: self-test ok, lookup, create, read, write, truncate, remove, copy on write and pins
```
`Fs::Vfs::initialize` built the tree: the root, `bin` with its fourteen programs, `etc` and `etc/motd` from the archive, then `dev` and the device node `dev/console`. The file bytes are the same 191563 as in the archive, because nothing was copied. `Tests::Vfs::run` checked every path rule, created, wrote, read, truncated and removed a test directory `/t` and checked that the heap returned to where it was, then wrote to `/etc/motd` to check that the write copied the file and left the archive alone.

```text
address space: self-test ok, private user half, shared kernel half, a frame shared by two spaces outlived the first, frames returned
memory: demand paging self-test ok, 64 MiB took 34 frames of page tables and 3 touched pages took 3 frames
```
`Tests::AddressSpace::run` created two spaces, checked that the lower half is private and the upper half shared (including a mapping made after the spaces existed), switched CR3 between them, mapped a 2 MiB user page in a third space, and destroyed them all without leaking frames. It also mapped one frame in two spaces with a reference for each: destroying the first left the frame and its contents, destroying the second freed it. Doc 14.

`Tests::Memory::run` then checked demand paging in a space of its own: a lazy 64 MiB mapping took only its page tables and reserved 16384 frames; touching 3 pages took exactly 3 frames from the reservation; no region, a fetch from a non-executable region, a write to a read-only page and `PROT_NONE` were refused; a mapping larger than the free memory was refused; and `munmap` and the end of a process gave every reservation back. Doc 26.

```text
vfs: page cache self-test ok, fill, read, write, extension, truncate, mappings and images
memory: file mapping self-test ok, cache frames shared, private writes copied, shared writes reach the file
proc: program image self-test ok, two sh spaces share text frames, a private write copies one page
```
`Tests::PageCache` filled cache pages from an archive file and a heap file and checked that `read`, `write` and `truncate` agree with the frames. `Tests::FileMapping` mapped a file privately and shared: a private read maps the cache frame, a private write copies only its page, a shared write is seen by `read`, and a mapped file cannot be removed. `Tests::ProgramImage` loaded `/bin/sh` into two spaces and found the same text frame in both page tables, wrote one data page of a test program and saw only that page copied, refused to start a program mapped shared and writable, and checked that a failed load gives every frame and reservation back. Doc 28.

```text
protection: smep on, smap on
protection: self-test ok, a ring 0 read of a user page faulted and worked inside stac/clac, a ring 0 call into a user page faulted
```
`Trap::Setup::initializeProtection` set CR4.SMEP and CR4.SMAP, which CPUID leaf 7 reports on this CPU model ("not supported" otherwise). `Tests::Protection::run` mapped one user page and probed it from ring 0: the read faulted with error `0x1`, the same read between `stac` and `clac` worked, and the call faulted with error `0x11` (instruction fetch). Doc 17.

```text
usermode: syscall enabled, star 0x0010000800000000, lstar 0xffffffff80012dff, fmask 0x0000000000044700
```
Serial only. `Trap::Setup::initializeUserMode` called `Arch::UserMode::initialize`, which pointed the GS base at the per-CPU block (doc 18), set `EFER.SCE` and wrote three MSRs. `star` is `(0x10 << 48) | (0x08 << 32)`: `SYSCALL` loads CS `0x08`, `SYSRET` loads CS `0x23` and SS `0x1B`. `lstar` is the address of the entry stub and changes with every build. `fmask` `0x44700` is the flags `SYSCALL` clears: TF, IF, DF, NT and AC. Doc 14.

### ACPI and interrupt controllers

```text
acpi: rsdp 0x000000000fe6b014, revision 2, oem BOCHS , xsdt 0x000000000fe6a0e8 with 6 tables, madt 0x000000000fe65000
```
`Acpi::report` (the `madt:` lines come from `Acpi::Madt::report`). The RSDP is at physical `0xfe6b014`, revision 2 (so the XSDT is used), the OEM id is `BOCHS ` (QEMU), the XSDT lists 6 tables and one of them is the MADT. Doc 12.

```text
madt: lapic 0x00000000fee00000, 1 of 1 processors enabled, 8259 present, 1 ioapic, 5 overrides
```
From the MADT. The local APIC is at the standard `0xFEE00000`. One processor, the dual 8259 flag is set, one IOAPIC, five interrupt source overrides.

```text
madt: ioapic id 0 at 0x00000000fec00000, gsi base 0
```
The IOAPIC, at the standard `0xFEC00000`, serving global system interrupts from 0.

```text
madt: override ISA IRQ 0 -> GSI 2, default polarity, default trigger
madt: override ISA IRQ 5 -> GSI 5, active high, level
madt: override ISA IRQ 9 -> GSI 9, active high, level
madt: override ISA IRQ 10 -> GSI 10, active high, level
madt: override ISA IRQ 11 -> GSI 11, active high, level
```
The interrupt source overrides. The legacy timer IRQ 0 is wired to GSI 2. IRQs 5, 9, 10 and 11 are level triggered. IRQ 1 (the keyboard) has no override, so it stays GSI 1 with ISA defaults. Doc 12.

```text
acpi: power off through PM1a port 0x0000000000000604 with S5 sleep type 0, reset through port 0x0000000000000cf9 value 15
```
`Acpi::Fadt::read` found the FADT and, in the DSDT, the `\_S5` package. Powering off writes sleep type 0 with `SLP_EN` to the PM1a control port `0x604` (`Power::powerOff`). Resetting writes `0x0F` to `0xCF9`, the reset control register of the q35 chipset that the FADT names (`Power::reset`). The `shutdown` and `reboot` programs use them.

```text
pci: 00:00.0 8086:29c0 class 06.00.00 rev 00 irq 255 pin -
pci: 00:01.0 1234:1111 class 03.00.00 rev 02 irq 255 pin -
pci:   bar 0 mem32 pref base 0x80000000 size 0x1000000
pci:   bar 2 mem32 base 0x81087000 size 0x1000
pci: 00:02.0 8086:10d3 class 02.00.00 rev 00 irq 11 pin A
pci:   bar 0 mem32 base 0x81060000 size 0x20000
pci:   bar 1 mem32 base 0x81040000 size 0x20000
pci:   bar 2 io base 0x6060 size 0x20
pci:   bar 3 mem32 base 0x81080000 size 0x4000
pci: 00:03.0 1af4:1042 class 01.00.00 rev 01 irq 11 pin A
pci:   bar 1 mem32 base 0x81086000 size 0x1000
pci:   bar 4 mem64 pref base 0x7000000000 size 0x4000
pci: 00:04.0 1af4:1042 class 01.00.00 rev 01 irq 10 pin A
pci:   bar 1 mem32 base 0x81085000 size 0x1000
pci:   bar 4 mem64 pref base 0x7000004000 size 0x4000
pci: 00:1f.0 8086:2918 class 06.01.00 rev 02 irq 255 pin -
pci: 00:1f.2 8086:2922 class 01.06.01 rev 02 irq 10 pin A
pci:   bar 4 io base 0x6040 size 0x20
pci:   bar 5 mem32 base 0x81084000 size 0x1000
pci: 00:1f.3 8086:2930 class 0c.05.00 rev 02 irq 10 pin A
pci:   bar 4 io base 0x6000 size 0x40
pci: 8 functions
pci: self-test ok, virtio-blk checked
```
`Pci::Devices::scan` read the configuration space of every function on every bus through the ports `0xCF8` and `0xCFC` (a bridge's secondary bus is followed), and `Pci::Devices::report` printed one line per function (the kernel terminal's `lspci` prints the same lines). The fields are bus:device.function, vendor:device, class.subclass.prog-if, the revision, the Interrupt Line register in decimal (255 when the firmware set none) and the interrupt pin (`-` for none). The eight functions of the q35 machine are the host bridge (`8086:29c0`), the standard VGA (`1234:1111`), the e1000e network card (`8086:10d3`), two virtio-blk disks (`1af4:1042`, class 01.00), and the ICH9 LPC bridge, SATA controller (the boot disk) and SMBus. The two virtio functions are the scratch disk at 00:03.0 and the data disk at 00:04.0 in the order QEMU gave the buses; their numbers and the addresses below can change with the command line. An indented line is one implemented BAR: `mem32` or `mem64`, `pref` when prefetchable, the base the firmware assigned and the size the scan measured by writing all ones with decoding off and reading the register back. `Tests::Pci::run` then checked the host bridge, that every BAR reads back what it held before the sizing, that decoding was off while it was sized, and that each virtio-blk function has revision 1 or above, a memory BAR and the vendor capabilities of the four configuration types the driver needs (common, notify, ISR, device). Without a disk (`make DISK=0`) the last line says `no virtio-blk device present`. Doc 31.

```text
lapic: base 0x00000000fee00000, id 0, version 0x0000000000050014, msr enabled 1, svr enabled 1, LINT0 masked, LINT1 NMI
```
`Apic::Lapic::initialize` ran after `Arch::Pic::initialize`, and `Apic::Lapic::report` printed the line. Version `0x14` with the last LVT entry number 5 in bits 23 to 16. Both enable bits are set: bit 11 of `IA32_APIC_BASE` and bit 8 of the spurious vector register. The last two words are what `initialize` wrote, not values read back. Doc 05.

```text
ioapic: id 0, version 0x0000000000000011, 24 redirection entries, gsi base 0
```
`Apic::Ioapic::initialize` mapped the chip and masked all 24 entries (the highest entry number is in the version register).

```text
ioapic: keyboard IRQ 1 -> GSI 1, vector 0x0000000000000021, entry 0x0000000000000021
```
`Apic::Ioapic::routeIsa(1, 0x21)`. IRQ 1 becomes GSI 1 and interrupts on vector `0x21`. The raw redirection entry is `0x21`, which means vector `0x21` with every other bit clear: unmasked, edge, active high, fixed delivery, physical destination, APIC id 0. Doc 12.

```text
pic: masked, imr 0x000000000000ffff
```
Both 8259 mask registers read back all ones, so the legacy controller delivers nothing. Doc 05.

### Timer and scheduler

```text
timer: calibrated on PIT channel 2: 62605844 Hz (divide 16), initial count 626058, 100 Hz periodic, vector 0x0000000000000030
```
`Time::Timer::initialize` measured the APIC timer over 50 ms of PIT time. It counts at about 62.5 MHz at the divide-by-16 setting. The initial count is that rate divided by 100, so the timer interrupts every 10 ms on vector `0x30`. The numbers differ between runs. Doc 12.

```text
timer: self-test ok, 10 ticks so far
```
`Tests::Timer::run` enabled interrupts and slept until 10 ticks (100 ms) had arrived.

```text
smp: 4 processors online, lapic ids 0 1 2 3
```
`Smp::startProcessors` released the three application processors QEMU emulates (`-smp 4`). Each ran its setup and parked; the self-tests below still run on processor 0 alone. Doc 27.

```text
context: self-test ok, stack switch, argument, alignment and registers checked
```
`Tests::Context::run` switched into a hand-built thread and back three times. Doc 13.

```text
scheduler: self-test ok, round-robin, sleep and slot reuse, 68 switches
```
`Tests::Scheduler::runCooperative`. The count is the number of context switches so far and varies a little.

```text
scheduler: address-space self-test ok, each thread ran in its own CR3 and every frame came back
```
`Tests::Scheduler::runAddressSpaces`: two threads read the same user address while yielding and each saw its own page.

```text
scheduler: preemption self-test ok, two threads that never yield shared the processor, 6 preemptions
locks: spinlock self-test ok, interrupts restored, 3 switches deferred while a lock was held, no lost update, rank order enforced
locks: mutex and wait queue self-test ok, a contender slept until the holder was done, three waiters woke together and a kill did not wake them
locks: scratch self-test ok, two threads kept their own system call scratch across switches
locks: wake token self-test ok, a wake before a park and a kill before a 10000 s sleep were not lost
locks: vfs self-test ok, a file operation waited while another thread held the VFS lock, and a stale read cancel did not reach a new process
keyboard: PS/2, scancode set 1, US layout, IRQ1 through the IOAPIC
smp: reschedule self-test ok, 8 threads ran on other processors, 8 reschedule IPIs, 5 of them switched an idle processor
smp: spinlock stress ok, 4 workers ran at once on 4 processors, 80000 increments, none lost
smp: mutex stress ok, 4 workers counted on 4 processors, 12000 increments, none lost
```
`Sched::Scheduler::enablePreemption` was called, then `Tests::Scheduler::runPreemptive`. The timer took the processor away from spinning threads at least twice (the number varies).
`Tests::Locks::run` then checked the lock primitives. It held a spinlock across more than a time slice while a helper thread wanted the processor: no switch happened, three ticks deferred theirs, and a switch followed the release. Three workers incremented a counter under a spinlock, each read-to-write section longer than a time slice, and the total came out right. A mutex contender slept until its holder, sleeping with the mutex, was done; three threads queued on a wait queue ignored a kill-style interrupt and all woke on `wakeAll`. Then the checks of phase C2: two threads filled their system call scratch areas, yielded and found their own bytes; a wake sent before a park and a kill sent before a 10 000 s sleep each ended the wait at once; and a file operation started while another thread held the VFS lock waited for it. Doc 24.
`Drivers::Keyboard::initialize` configured the 8042 by polling, before the other processors join: IRQ1 lands on processor 0, and the setup relies on the thread that polls being the one there. Then `Smp::releaseProcessors` let the others join the scheduler, and `Tests::Smp::run` checked them: a thread spawned while processor 0 spun with preemption deferred ran on another processor, woken by a reschedule IPI (how many IPIs found the processor still idle varies); one worker per processor added to a shared counter under a spinlock, running at the same time, and under a mutex, and no update was lost. Doc 27.

### The disks

These lines come between `locks: vfs self-test` and `keyboard:` of the log above, except the last one, which comes after the processors' tests. A machine without a disk (`make DISK=0`) says `skipped, no scratch disk` or `no data disk` instead of each one.

```text
virtio: blk 00:03.0 capacity 2048 sectors, serial "scratch", features version_1 flush, interrupt gsi 11 vector 0x34
virtio: blk 00:04.0 capacity 131072 sectors, serial "data", features version_1 flush, interrupt gsi 10 vector 0x34
virtio: block self-test ok, 64 sectors written and read back
virtio: block interrupt self-test ok, 16 interrupts for 16 requests, 16 woke a parked waiter, 0 extra reads
virtio: block polling self-test ok
virtio: block delayed completion self-test ok
virtio: block broken disk self-test ok
```
`Virtio::Block::start` started the two functions the scan found. The disk is told by its serial, which the device answers to `GET_ID`: `scratch` (1 MiB, 2048 sectors) is the only disk a self-test writes, and `data` (64 MiB, 131072 sectors) is the ext2 image. The driver negotiated `VERSION_1` and `FLUSH`, and routed the Interrupt Line of each function (GSI 11 and 10 here, which depends on the machine) through the IOAPIC to vector `0x34` on processor 0; a disk with no usable line would say `polling`. `Tests::VirtioBlock::run` wrote 64 sectors of a pattern to the scratch disk, eight sectors a request, read them back and compared. It checked that the 16 requests raised exactly 16 interrupts, that at least one found its waiter parked (QEMU may finish a request before the waiter looks, so the number varies and the test reads again, up to 256 times, until one does), that the handler of vector `0x34` was entered as often as the disk interrupted, and that the requests took less than 1 s in all (they run with the deadline lowered to 1 s, so a wake-up that never comes ends a wait at its deadline and fails the check, not after 30 s). With interrupts off it forced polling and repeated the requests, then checked that a wait for a completion nobody submitted ends in `TIMEOUT` on the time stamp counter, since the tick counter does not move there (the test lowers the 30 s deadline to 1 s for these two waits and puts it back). A read whose notify write a hook holds back (`Virtio::Block::holdNotify`) until a thread writes it 100 ms after the request is in the available ring (the thread waits for `publishedCount` to grow) must succeed under a lowered deadline of 500 ms. The last line marks the disk broken (`Virtio::Block::markBroken`) while a reader waits for it: the reader gets `NOT_READY`, and the disk reads again when it is marked usable. Doc 31.

```text
blocks: self-test ok, 16 blocks read back, 300 data blocks through 256 entries, ext2 magic on the data disk
ext2: self-test ok, 11 root entries, hello.txt, dir/sub/note.txt, big and huge through the double indirect block, 4 superblocks refused or read-only
writer: self-test ok, allocators, a file through the double indirect range and back to 0, NO_SPACE, 4 groups, directory records, create, mkdir, unlink, rmdir, /dir/kept left
```
`Tests::Blocks::run` checked the block cache on the scratch disk: 16 blocks written straight and read back through the cache, a second `get` is a hit that returns the same entry, one more block than the 256 entries is `FULL` while every entry is referenced, a block past the end is `OUT_OF_RANGE`, a broken disk caches nothing, and reading 300 data blocks keeps the cache at its 256 entries and evicts the least recently used one first. Then it dirtied all 256 entries and asked for a data block: the cache wrote the 256 back in ascending order and answered, a failing disk made that `get` fail with the blocks still dirty, and `sync` wrote them. Block 0 of the data disk carries the ext2 magic at byte 1080. `Tests::Ext2::run` read the seeded image (`scripts/mkdiskroot.py` and `mke2fs -d` make it): eleven names in the root (the files, `dir`, and the programs `hello` and `fstest`), `hello.txt` and `dir/sub/note.txt` byte for byte, `big` and `huge` through the single and double indirect blocks, the refusal of a missing name, of inodes outside the table and of a block past the double indirect range, and `checkSuperblock` on four in-memory copies of the superblock (a bad magic, the extents feature, which mounts read-write, a journal and an unknown read-only feature, each refused or mounted read-only with its named reason; and `64bit`, `flex_bg`, `meta_bg` and an unknown incompatible feature, refused with their reasons even when the extents feature is on). `Tests::Writer::run` then wrote the image: the block and inode allocators with their counts and bitmap bits, a file mapped through the direct, single and double indirect ranges and truncated back to 0 in steps, the refusal with `NO_SPACE` that changes nothing, the same allocators across four groups laid out on the scratch disk, and the directory operations (records added and removed, create, mkdir, unlink, rmdir, the refusals). It leaves the subtree `/dir/kept` on purpose, for the host gate to read with `debugfs`, and ends with the superblock marked valid. Docs 32 and 33.

```text
vfs: mounted ext2 at /disk, 16384 blocks, read-write
vfs: sync could not write everything to the disk
mount: self-test ok, /disk/dir/sub/note.txt and hello.txt read through the page cache, 2 pages cached, no block reference held, create, write, truncate, sync, links and remove agree with the disk
```
`Fs::Mount::mountData` mounted the disk whose serial is `data` at `/disk`: 16384 blocks of 4 KiB, read-write because the image has no journal, or a journal the kernel writes, and no read-only feature the reader does not know (otherwise `read-only`, and a second line `vfs: /disk is read-only, the file system` with the reason; before them, an image whose journal held transactions logs `ext2: journal recovered, N transactions, B blocks written, R blocks revoked`, and a data disk that is refused logs `vfs: nothing mounted at /disk, the data disk` with the reason), and it wrote the superblock state "not valid" to the disk at once. The second line is not a fault. `Tests::Mount::run` marks the disk broken and calls Linux's `sync`, which has no way to report a failure and returns 0, so it prints this line on the console and keeps the page dirty. The test then went through `/disk` with the VFS lock held: a file read through the page cache, the node and the disk record agreeing after `create`, a written page dirty and allocated but not on the disk until a sync, a failing sync that is `IO` and keeps the mark, the order a sync writes in (the data pages, then the dirty metadata blocks in ascending order, the superblock last for the sync of a shutdown), `truncate` zeroing the tail of the last page, a file that grows past its end reading zeros where its block held other bytes, a file with two names refusing writes, and the free counts returning to their start. Doc 33.

```text
eviction: vast read four times, 25600 pages each, the fewest free frames were 42602, cache limit 8192 pages
eviction: self-test ok, a lowered limit held while 5 MiB and then 400 MiB were read, mapped pages kept, an allocation failure evicts, dirty pages written back under pressure, a failing disk and a disk that fails writes keep them, 86383 pages evicted, no frame leaked
```
`Tests::Eviction::run` lowered the limit of disk pages in the page cache (`Fs::Vfs::setDiskPageLimit`) and read `huge` (5 MiB) four times with room for 32 pages: the cached count never passed the limit and every byte read back right. Pages a private mapping holds stayed, with the same frames and reference counts, and went when it was unmapped. With no free frame a read evicted and worked. Forty pages written to a new file with room for 8 reached the disk by write-back before any sync, and a partial overwrite of an evicted page merged. With the cache full of dirty pages and a disk that fails (all requests, and then only writes) a fill that needs a write-back is `IO` and loses no page, mark or byte, and after the disk works again a sync writes every page. The first line is the last check: `vast`, a sparse 100 MiB file, read whole four times at the default limit of 8192 pages (32 MiB) kept the free frames above a floor; the number of free frames at the lowest point and the number of pages evicted change from run to run. Doc 33.

```text
disk program: self-test ok, two spaces of /disk/fstest share their text frames, a load reads the header page only and a touch one page, a private write copies one page, the program's file is busy while it runs and free after, a failed load gives everything back
disk mapping: self-test ok, a page is not writable before its first store, a store marks it dirty and open and allocates a hole's block, a sync keeps it dirty while a writer exists and the last writer's end opens none, a cut below an open page is refused and a cut that touches none keeps what is below it, a region split by an unmap counts a writer for each piece, a mapped page stays and an unmapped dirty one is written first, the tail past the end stays zero
```
`Tests::DiskProgram::runImages` and `Tests::DiskMapping::runKernel`, which `kmain` runs right after `Tests::Eviction` (the loader's `elf:` lines of the programs they load are left out), with the VFS lock held and on address spaces of their own. The first checks that a program on `/disk` is loaded through the page cache the way one in the initramfs is: two spaces of `/disk/fstest` share the frames of its text, a load caches the header page only and a touch one more, a private write copies one page, the file is busy while the program runs and free after, and a program that fails to load gives every frame, reservation and mark back. The second looks at what ring 3 cannot see of a writable `MAP_SHARED` mapping of a disk file: a page is mapped read-only and the first store makes it writable, dirty and open (allocating the block of a hole), a sync writes an open page and keeps it dirty while a writer exists, the last writer's end closes the marks, a cut below an open page is `BUSY` and changes nothing, a region split by a partial `munmap` is a writer for each piece, a mapped page is never evicted and an unmapped dirty one is written first, and the bytes of the last page past the end of the file stay zero on the disk; a page that starts exactly at the end of a file is a bus error. Both skip when the data disk is not the seeded image or mounts read-only (with `DISK=0` nothing is mounted and the second says so). Doc 33.

```text
virtio: remote wake self-test ok, 16 waiters parked on another processor woke after a median of 6930 cycles, third quartile 7193, worst 29741, a tick is 27124320
```
`Tests::VirtioBlock::runRemote`, after the other processors joined (with one processor, `skipped, one processor`). The interrupt goes to processor 0, which the boot thread keeps busy, and a worker on another processor reads a sector until 16 reads parked it there. For each one the test took the time stamp counter at the interrupt and when the read returned. A parked waiter belongs to no processor, so the wake puts it on the run queue and sends a reschedule IPI to an idle processor: the median must be under half a tick, where waiting for the next tick would take a whole one (27124320 cycles here). The cycle counts change with the host's load. Doc 31.

### User mode self-tests

Each program here is one of the throwaway ring 3 programs of `user_test_asm.S`, run by `Tests::User::run`. The kernel numbers processes from 1.

```text
process 1 exited with status 42
user: ring 3 entered by iretq, exit(42) through SYSCALL gave status 42
```
Program 0 called `exit(42)`. `Proc::Process::finishCurrent` printed the first line, `Tests::User::run` the second after `wait` returned 42.

```text
process 2 exited with status 0
user: SYSCALL returned -ENOSYS by SYSRET with every other register intact
```
Program 1 loaded patterns into 12 registers, called an unknown system call, and checked `-38` and that nothing else changed.

```text
process 3 exited with status 7
user: 8 timer ticks passed while it ran in ring 3 and every one returned by iretq
```
Program 2 counted down 2^27 in ring 3. The number of ticks varies (a few). Each timer interrupt entered the kernel on `TSS.RSP0` and came back by `iretq`.

```text
process 4 exited with status 0
user: 18 interrupts from ring 3 with RFLAGS.AC set ran their handlers with AC clear
```
`Tests::User::runAccessFlag` ran program 15. It set RFLAGS.AC with `popfq` and counted down 2^27 so timer interrupts arrived while AC was set. `Trap::dispatch` starts with `clac` and counts, for each entry, whether the saved RFLAGS from ring 3 had AC set and whether AC is still set after the `clac`. The first count must be at least one, the second must stay 0, and the program exits with 0 only if `iretq` gave it AC back. The number varies. Without the `clac`, a user program could run every interrupt handler with SMAP off. Doc 17.

```text
hello from a ring 3 test program
hello from a ring 3 test program
process 5 exited with status 0
user: write, getpid, sched_yield, nanosleep, -ENOSYS, -EFAULT, -EBADF and -EINVAL behave as on Linux
```
Program 3 wrote its message twice, once to descriptor 1 and once to descriptor 2 (both go to the console), and checked every system call and error value. Doc 15.

```text
process 7 exited with status 0
process 6 exited with status 0
process 9 exited with status 0
process 10 exited with status 0
process 8 exited with status 0
user: 5 processes kept their own xmm0-xmm15, MXCSR and x87 control word across 50 yields and 12 preemptions
```
`Tests::User::runFpu` started program 13 once more than there are processors, so at least two copies shared one. Each copy loaded a pattern made from its pid into the sixteen XMM registers, the MXCSR rounding bits and the x87 control word, yielded 50 times and checked everything after each yield, then spun 2^29 times so the timer had to preempt it, and checked again. The number of preemptions varies, and the test requires at least one. Doc 16.

```text
process 11 exited with status 42
process 12 exited with status 5
user: wait blocked until the process was gone, 6 switches for a 200 ms process, none for one that had already ended
```
`Tests::User::runWait`. Program 0 and then program 14 were started. Program 14 slept 200 ms (20 ticks) with `nanosleep` and exited with 5. Waiting for it cost a handful of switches, where waking once per tick would cost about 40. Program 0 was ahead in the run queue, so it had already ended and been cleaned up by then, and the wait for it returned 42 without blocking. Doc 13.

```text
process 13 faulted: #PF Page Fault at rip 0x0000000000400000, error 0x0000000000000006, address 0x0000000000000000
process 13 killed, status 139
```
Program 4 wrote to address 0. Error code `0x6` is write (bit 1) and user (bit 2) with the page not present (bit 0 clear). Status 139 is 128 + 11, SIGSEGV. `Trap::Exception::killUserProcess` printed the first line. Doc 04.

```text
process 14 faulted: #GP General Protection Fault at rip 0x0000000000400000, error 0x0000000000000000
process 14 killed, status 139
process 15 faulted: #GP General Protection Fault at rip 0x0000000000400000, error 0x0000000000000000
process 15 killed, status 139
```
Programs 5 and 6 ran `hlt` and `cli` at their first byte. Both are privileged, so ring 3 gets a general protection fault.

```text
process 16 faulted: #UD Invalid Opcode at rip 0x0000000000400000
process 16 killed, status 132
```
Program 7 ran `ud2`. #UD has no error code, so none is printed. 132 is 128 + 4, SIGILL.

```text
process 17 faulted: #PF Page Fault at rip 0x000000000040000a, error 0x0000000000000005, address 0xffff800000000000
process 17 killed, status 139
```
Program 8 read kernel memory. The address is mapped, but without the user bit. Error `0x5` is user (bit 2) and protection violation (bit 0). `rip` is `0x40000a` because the load follows a 10-byte `mov`.

```text
process 18 faulted: #GP General Protection Fault at rip 0x0000000000400006, error 0x0000000000000000
process 18 killed, status 139
```
Program 9 executed `out dx, al` to port `0x3F8`. The TSS has no I/O permission bitmap, so ring 3 may not touch any port.

```text
process 19 faulted: #PF Page Fault at rip 0x0000000000400007, error 0x0000000000000007, address 0x0000000000400007
process 19 killed, status 139
```
Program 10 wrote to its own code page. Error `0x7` is write, user and protection violation. The page is read and execute, so the write fails.

```text
process 20 faulted: #PF Page Fault at rip 0x00007fffffffeff8, error 0x0000000000000015, address 0x00007fffffffeff8
process 20 killed, status 139
```
Program 11 jumped to its stack. The stack pointer starts at the stack top minus 8, `0x7FFFFFFFEFF8`. Error `0x15` is instruction fetch (bit 4), user (bit 2) and protection violation (bit 0): the stack is no-execute.

```text
process 21 faulted: #DE Divide Error at rip 0x0000000000400009
process 21 killed, status 136
```
Program 12 divided by zero. 136 is 128 + 8, SIGFPE.

```text
user: isolation ok, a null write, hlt, cli, ud2, a kernel read, port I/O, a write to code, a jump to the stack and a divide by zero each killed only their process
```
`Tests::User::runIsolation` checked that all nine statuses were right and that the PMM free count did not change.

### The ELF program

```text
elf: PT_LOAD 0x0000000000400000 file 2354 mem 2354 r-x
elf: PT_LOAD 0x0000000000401000 file 211 mem 211 r--
elf: PT_LOAD 0x0000000000402000 file 8 mem 16 rw-
elf: 3 segments, 3 pages, entry 0x0000000000400000, stack pointer 0x00007fffffffef90, argc 3, abi native
```
`Tests::User::runHello` ran the line `hello one two`, so `Proc::Programs::run` looked up `/bin/hello` in the file tree and `Proc::Process::startElf` loaded it. One line per segment: address, bytes copied from the file, bytes in memory, permissions. The data segment has 8 file bytes and 16 memory bytes, so the last 8 are zero (`.bss`). The last line is the summary. The entry is `_start` of `user/lib/native/start.S`, linked first; its IgniOS note made the loader pick the native ABI (`abi native`). The stack pointer is the address of argc: the 14 bytes of `hello\0one\0two\0` rounded up to 16 below the top, then 12 words (argc, three argv entries, two zeros, three auxiliary pairs), rounded down to 16. Doc 15.

```text
argv: hello one two
hello from user mode, pid 19
data 42, bss 0 then 1
i64 minimum = -9223372036854775808
write(1, 0x1, 5) = -13
write(7, ...) = -10
syscall 9999 = -14
sleep(0.05 s) = 0
yield() = 0
goodbye from user mode
process 22 exited with status 0
user: /bin/hello from the initramfs ran with 3 arguments and exited with status 0
```
The output of `user/hello/src/main.ign`. The first line is argv as `main` received it from `_start`; `make run-headless` checks it. It is process 19, after the 18 test processes. `data 42` shows `.data` was loaded (41 plus 1), `bss 0 then 1` shows `.bss` was zeroed. The i64 minimum line shows that `Io::printNumber` negates in `u64`, where -2^63 has a magnitude; `make run-headless` fails if it is wrong. The three negative results are native status codes, negated by the portable `Sys` functions: `BAD_ADDRESS` (13), `BAD_DESCRIPTOR` (10) and `NOT_SUPPORTED` (14). A Linux program would see `-EFAULT`, `-EBADF` and `-ENOSYS` (-14, -9, -38) from the same mistakes.

```text
run: /bin/nope: no such file or directory
run: /etc: not a regular file
elf: the file is smaller than an ELF header
run: no program given
elf: too many arguments
user: run refused a missing program, a directory, a file that is not ELF, an empty line and 33 arguments
```
`Tests::User::runRefused` asked `run` for a program that does not exist, a directory, `/etc/motd` (a text file the ELF loader refuses), a line of spaces and 33 arguments, one more than `MAX_ARGUMENTS`. None started a process, and the PMM free count and the heap were the same afterwards.

```text
elf: PT_LOAD 0x0000000000400000 file 9010 mem 9010 r-x
elf: PT_LOAD 0x0000000000403000 file 403 mem 403 r--
elf: PT_LOAD 0x0000000000404000 file 0 mem 4753 rw-
elf: 3 segments, 6 pages, entry 0x0000000000400000, stack pointer 0x00007fffffffefa0, argc 1, abi linux
fstest: openat, read, write, lseek, close, fstat, newfstatat, getdents64 and mkdirat behave as on Linux
process 24 exited with status 0
user: fstest passed, and removing /fstest gave back every byte it used
```
`Tests::User::runFiles` ran `/bin/fstest` (`user/fstest/src/main.ign`). Its data segment has no file bytes and 4753 bytes of memory: it is all `.bss`, the buffers of the checks. The program went through every file system call from ring 3: `openat` of `/etc/motd` gave descriptor 3, the first one after the console's 0, 1 and 2; reads, seeks, `fstat`; every `openat` error; `mkdirat` of `/fstest`; creating, appending and truncating `/fstest/a`; a path relative to a directory descriptor; `getdents64` (`.`, `..`, `a`, `b`); the limit of 256 descriptors (the table grows from 16); and the console as a character device. Its exit status would have named the first check that failed. A status is 8 bits wide, so `Sys::exit` (`user/lib/linux/sys.ign`, and the native one) ends with 255 and prints a line for a number above 255 instead of letting the kernel cut it to another check's number. The test then removed `/fstest` with `Fs::Vfs::remove` and checked that the heap and the PMM were back where they were before the program started. Doc 15.

```text
Welcome to IgniOS.
mmtest: anonymous and file mappings, protection, munmap, their errors and std::alloc behave as expected
process 25 exited with status 0
process 26 faulted: #PF Page Fault at rip 0x0000000000400375, error 0x0000000000000006, address 0x00007efffffff000
process 26 killed, status 139
process 27 faulted: #PF Page Fault at rip 0x000000000040051f, error 0x0000000000000004, address 0x00007efffffff000
process 27 killed, status 139
process 28 faulted: #PF Page Fault at rip 0x00007efffffff000, error 0x0000000000000015, address 0x00007efffffff000
process 28 killed, status 139
process 29 faulted: #PF Page Fault at rip 0x00000000004005ac, error 0x0000000000000004, address 0x00007efffffff000
process 29 killed, status 139
process 30 faulted: #PF Page Fault at rip 0x00000000004025ff, error 0x0000000000000006, address 0x00007fffff7fe110
process 30 killed, status 139
panic: alloc: free of a pointer that is not a live block at alloc.ign:112
process 31 exited with status 101
user: mmtest passed, writing read-only, using unmapped, executing non-exec, touching PROT_NONE memory and overflowing the 8 MiB stack were killed, a double free was caught, no frame leaked
```
`Tests::User::runMemory` ran `/bin/mmtest` (the loader's `elf:` lines left out). The first line is `/etc/motd`, which the program read into a mapping and wrote from it, to show that system calls take mapped memory as a buffer. The checks also mapped `/etc/motd` and a page of `/bin/hello` privately, and ran `std::alloc` through 200 blocks, a large block and a closure. Then the program ran four more times with an argument, each one doing something the page tables must stop, and each one was killed. Every first mapping of a process is the page below `0x7F0000000000`, `0x7EFFFFFFF000`. The error codes say why: `0x7` is a write to a present read-only user page, `0x4` a user read of a page that is not present (unmapped, or `PROT_NONE`, which maps nothing), `0x15` an instruction fetch from a no-execute page; `rip` equal to the address is the jump into the mapping. The last run freed a `std::alloc` block twice; the allocator panicked, and the shared handler of `std::panic` printed the message with its file and line on standard error and exited with 101. The PMM free count was the same afterwards. Doc 20. The program also read a file into two pages of a fresh mapping it never touched, and recursed 7 MiB deep with a page of locals per call, close to the 8 MiB limit; a fifth kill line is the `overflow` mode, whose recursion ran off the bottom of the 8 MiB stack (address `0x7fffff7fe...`, just below `STACK_BOTTOM`). The write to a read-only mapping now faults with error 6 (page not present) instead of 7: the page was never touched, so the resolver is asked first and refuses the write.

```text
disktest: reads, listings, mappings, and creating, writing, appending, truncating, syncing and removing files and directories under /disk behave as expected
disktest: reads, listings, mappings, and creating, writing, appending, truncating, syncing and removing files and directories under /disk behave as expected
user: disktest passed, files and directories created, written, appended, truncated, synced and removed under /disk, a full disk and its space back, every errno, 100 MiB of a sparse file read past the 64 MiB limit, a second run took no frame or heap byte
user: a page fault that failed on the disk ended the process with SIGBUS (135), read-only and private-write, an access outside every region with SIGSEGV (139), a read into such a page was -EFAULT, the same touch worked with the disk back
user: programs on /disk ran as those of /bin do: hello and fstest from the image, a copy before and after its pages were written, programs of 6 pages that read 2 and 3 of them, fstest over a page cache limit of 3 pages, the rules of a running program's file (-EBUSY for write, O_TRUNC, ftruncate and unlink, a second spawn allowed), a disk that failed at the start (EIO) and at a later fault (SIGBUS), and every failure of a file that is not a program
user: writable shared mappings of disk files reach the disk: stores in the direct, single and double indirect ranges, into holes and over written pages, through read and write, synced, fsynced, unmapped, or left mapped at exit, and read back after the cache was emptied; every refusal, SIGBUS past the end, past a cut and on a full disk, two processes on one file, one of two writers leaving while the other stores, a held mapping, the shootdown of the first store, and processes storing, writing, syncing and cutting on every processor
```
`Tests::User::runDisk` ran `/bin/disktest` (`user/disktest/src/main.ign`, the loader's lines left out) twice. The first run is the whole suite on `/disk`, which the kernel mounted read-write: the reads, listings and mappings of the seeded files, then create, write, append, truncate, holes, the 64 MiB limit, the errno matrix, `sync`, a disk filled until `write` is `ENOSPC` and the space returned by `unlink`, and a tree left for the host gate. The second run (`disktest quick`, without the full disk) finds the first run's files, replaces them, and must take back exactly the frames, heap bytes and reservations it used; between the two the kernel puts the stale bytes past the end of `hello.txt` back, since a growth or a cut zeroes them on the disk. Both runs end with `sync`, so no page is dirty after. On the journal image of `make journaltest` the same program runs its read-only suite and the line says `-EROFS for every change under /disk` in place of the list of what was written; with a data disk that is not the seeded image the line says it skipped (or, for the image of `make compattest`, that `disktest compat` ran). `Tests::User::runDiskFault` then ran `mmtest disk-touch` on a page of `vast` that nothing had cached: read-only and as a private copy it works with the disk up, and with the disk marked broken the page fault finds no page and the process ends with 135 (128 + SIGBUS) where an access outside every region is still 139; a `read` into such a page is `-EFAULT` and kills nothing. The two lines after it are `Tests::DiskProgram::run` and `Tests::DiskMapping::run`, which run once the scheduler does. The first runs programs from `/disk` as `/bin` programs run (arguments, the statuses, a copy before and after its pages were written, a page cache limit of 3 pages, the rules of a running program's file, a disk that fails at the start and at a later fault, and every file that is not a program). The second makes processes of `mmtest shared MODE` store through writable shared mappings of disk files and checks the cache and the disk after: every range of blocks, holes, every way a mapping ends, every refusal, the bus errors, two processes on one file, one of two writers leaving while the other goes on storing (the other's last store must reach the disk), a held mapping, the shootdown of the first store, and processes and threads on every processor. Doc 33.

```text
elf: 3 segments, 6 pages, entry 0x0000000000400000, stack pointer 0x00007fffffffefa0, argc 1, abi native
nativetest: hello through the native ABI
/
process 33 exited with status 0
...
process 107 killed, status 137
process 108 killed, status 137
process 109 killed, status 137
process 110 killed, status 137
process 111 killed, status 137
nativetest: every native call, its arguments and its status codes behave as specified
process 32 exited with status 0
elf: the IgniOS ABI note names an unknown version
elf: a note runs past the end of the file
user: nativetest passed, a note of version 2 and a note past the end of the file were refused
...
stress: 4 workers, 25 rounds each, every file read back and every shared record whole
process 120 exited with status 0
user: stress passed, 4 processes at once, 5 timer ticks landed inside system calls
```
`Tests::User::runNative` ran `/bin/nativetest`. Its ELF carries the IgniOS note, so the loader printed `abi native` (every other program says `abi linux`) and the process used the native call table. The program checked that a call returns its status in RAX and its value in RDX, that an error leaves RDX at 0 even when RDX went in with another value, and that call 9999 and Linux's `getpid` number 39 are both `NOT_SUPPORTED`; then every native call with its errors, in a directory `/nt` that the test removed afterwards (the table in `user/nativetest/src/main.ign` lists the checks). The lines left out (`...`) are its own children: `/bin/pwd` and `/bin/rmdir` runs for the spawn checks, 63 `pwd` children that fill the 64-slot process table, and helpers for the parent checks (an orphan and a child that ends before its parent are both freed). The five `killed, status 137` lines are the kill checks: a child sleeping 10 s, one spinning in ring 3, one waiting for the keyboard, one waiting for its own child, and one that killed itself. Each ended right away with 128 + 9. Then the test handed the loader two copies of the same file with the note broken, one claiming version 2 and one with a description larger than the file; both were refused before anything was mapped, and no memory leaked. Doc 21.

`Tests::User::runStress` then ran `/bin/stress` (its loader lines and its four workers' `exited` lines left out). Four processes at once wrote, read back and removed their own files, made and removed directories, mapped memory, and appended 512-byte records to one shared file, whose exact size and whole records the coordinator checked. System calls run with interrupts on, so the timer preempted some of them halfway; the test counts the ticks that landed inside a system call (the number varies) and runs the program again until there is at least one. Nothing leaked. Doc 24.

```text
cpu local: self-test ok, after ring 3 the kernel GS base is the per-CPU block and the user one is 0
```
`Tests::CpuLocal::run`, after every way in and out of ring 3 has run many times: `IA32_GS_BASE` still names the per-CPU block, a `gs:[0]` load returns the block's own address, and `IA32_KERNEL_GS_BASE`, the user's base while the kernel runs, is 0. A missing or extra `swapgs` anywhere would break this. Doc 18.

### The terminal

```text
elf: 3 segments, 3 pages, entry 0x0000000000400000, stack pointer 0x00007fffffffefa0, argc 1, abi native
> 
```
`Shell::Terminal::run` started `/bin/sh` (the loader's line, the PT_LOAD lines left out), and the shell printed its prompt. It now sleeps on the wait queue of `Fs::Tty` until a key arrives. Everything after this line in a real run is what you type. `make keytest` types a fixed sequence here and checks the echo, and `make shelltest` types a session. A session looks like this (the loader's `elf:` lines left out):

```text
> mkdir /tmp
process 22 exited with status 0
> cd /tmp
> touch a
process 23 exited with status 0
> ls
a
process 24 exited with status 0
> cat /nope
cat: /nope: No such file or directory
process 25 exited with status 1
> nope
sh: nope: command not found
```
`sh` splits each line into words, runs `cd` and `exit` itself and starts anything else from `/bin` (or from a path) with `SPAWN`, then `WAIT`s for it; the kernel prints the `process N exited` lines. Ctrl+D or `exit` ends the shell, and the kernel terminal takes over the keyboard with its own commands (`uptime`, `ps`, `threads`, `run`). The tree lives in memory: `/tmp` is gone after a reboot.
