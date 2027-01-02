;
; b2r.asm - the emulator executable: build the machine --system names and run its PROM
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  Usage:  b2r --system NAME [--num-cpus N] [--cpu-mhz N] [--mem MIB] [options]
;
;      --system NAME   the machine (required): IP7, IP13, IP15, IP17, IP19, IP25, or a model, 4D/220
;                      to 4D/480, Crimson or Onyx (the IP19).  These four are sys/machine.asm's: what
;                      each takes and its default is there (docs/system.md)
;      --num-cpus N    CPUs: 1, 2, 4 or 8 on the Power Series (a model's own count), 1 on the
;                      IP17, 1 or 2 to 24 in steps of 2 on the IP19 and the IP25
;      --cpu-mhz N     the board's clock (the IP17's: 150, or 100 for its R4000SC; the IP19's: 100,
;                      150, 200 or 250; the IP25's 195)
;      --mem N         RAM in MiB (16 to 256 in steps of 16; the IP17 64 to 256 in steps of 64; the
;                      Onyx 64 to 512, and in steps of 256 to 16 GiB); default 128
;      --host-cpu v3   this computer's CPU taken for one without AVX-512 (docs/host-cpu.md; for tests)
;      -p FILE   the CPU board's boot PROM image (default roms\ip15prom.070-040x-008.bin, the IP17's
;                ip17prom.070-081x-005.bin, IP19 ip19prom.070-1122-011.bin, IP25 ip25prom.070-1466-001.bin)
;      -i FILE   the IO3 board's diagnostic PROM (default roms\io3bprom.070-035x-010.bin); the
;                Onyx: what the IO4's flash holds, SGI's file io4prom.bin (default roms\io4prom.bin)
;      -c N      stop after N million cycles of CPU 0 (default: run until Ctrl-C)
;      -s HEX    the IO board switch register (PON 81, SYMMON 82, NODIAG 84, MPDEBUG 88)
;      -t        trace every device access, and inter-CPU interrupts and lock traffic (stderr)
;      -v        trace LED register writes (the PROM's progress codes)
;      -q        don't log accesses to unknown hardware
;      -I        emulate idle CPUs too (by default a CPU found spinning in a pure polling loop
;                isn't run until memory it may read changes or an interrupt comes: sys/idle.asm;
;                on the Onyx it goes round its loop once a turn: sys/ip19.asm)
;      -U        trace DUART register writes, receive holding register reads and the characters
;                the host console offers the console port
;      -S        trace SCSI commands: each select-and-transfer's CDB, transfer count, data
;                phase length and result
;      -P N      print every CPU's PC every N million cycles (finding hangs), and since the last
;                sample: the host time, each CPU's speed in emulated MIPS (instructions retired
;                per host microsecond: idle loops count too, unless sys/idle.asm skips them: -I)
;                and the idle statistics, and the performance counters since the last sample
;                (gfx/pstat.asm: "pstat" lines; at exit they come anyway, as totals)
;      -r        with -P: print the registers too
;      -B HEX    stop (and report) when a CPU's PC is in [HEX, HEX + 16) at the end of a round
;      -C N      -B watches only CPU N
;      -Q N      run quanta of N cycles instead of QUANTUM (small values make -B precise)
;      -A N      -Q and -B only take effect once CPU 0 has run N million cycles (until then:
;                QUANTUM, no break checks), so a precise break late in a run costs nothing early
;      -X HEX    with -E: stop (and report) when an exception with EPC = HEX is logged
;      -E        log every exception (armed by -A like -B): a CPU whose fetch pc has just become
;                one of the first 16 bytes of the general or UTLB vector (0x80000080 / 0x80000000)
;                gets a line (once per entry) with EPC, Cause,
;                BadVAddr, Status, sp, k1, ra.  Exact with -Q 1 (else short handlers can be missed)
;      -D C,ID,FILE  a SCSI disk on controller C (0/1), target ID (0-7): FILE, read/write
;      -o        (before the -D options) the disks are copy-on-write: FILE is opened read-only and
;                mapped with FILE_MAP_COPY, so the guest's writes stay in this process's memory and
;                the file is never written.  For measured runs from the same disks every time
;                (tools/spec95/specrun.sh, 2026-11-16): a fresh 14 GB copy per run made Defender
;                and the backup service read it all while the run was being timed.  A -D before it
;                is written in place, so with no -D after it the run is refused (exit code 2): the
;                disk that was meant is before it (2026-12-15: two master images spoiled that way)
;      -R C,ID[,PATH]  a SCSI CD-ROM drive: empty, or with PATH in it: a CD image (e.g. -R
;                0,4,imgs\812-0119-006_IRIX_5.3_Nov1994.img) or a folder, which becomes a CD that
;                IRIX can read (host/iso9660.asm).  While the machine runs, discs go in and out by
;                the menu of the window's title bar, or by tools/drive.py's insert and eject
;                (host/media.asm, docs/files.md "CDs")
;      --share FOLDER  let IRIX use FOLDER, a Windows folder: /host/NAME in IRIX, NAME being its
;                last part (host/share.asm, docs/files.md "Shared folders").  Up to 32 of them, one option each.  The
;                window's menu "Shared folders" shares more as the machine runs, and stops it.
;                IRIX's disk has to be set up for it once (tools/guest/setup, docs/files.md "Copies")
;      --share-ro FOLDER  the same, but IRIX can only read it
;      -G FILE   a RealityEngine in MP Bus slot 12 (sys/mpg.asm), its GE8 EEPROM read from FILE
;                (usr/gfx/ucode/RE/GE8prom.u); its display is a 1280x1024 window (gfx/).  On the
;                Onyx a RealityEngine2 behind the IO4 (sys/fcg.asm, docs/ip19.md), its GE10
;                EEPROM from FILE (usr/gfx/ucode/RE/GE10prom.u of IRIX 6.5)
;      --pipes N  with -G: N RealityEngine pipes, 1 (the default) or 2: a SkyWriter's; the Onyx
;                up to 3.  The second's board is in slot 13 (the Onyx's on the IO4's adapter 3;
;                its third's on a second IO4: sys/io4.asm), with the same GE8 EEPROM; IRIX finds
;                them all, and X has a screen on each.  What -W, -F, -g and -K write, each pipe has
;                in a file of its own: pipe 0's as the option names it, pipe n's with _pn before
;                the extension (gfx/pipes.asm pipe_path).  Two are refused in a build of more than
;                PIPES_CPUS CPUs, which IRIX can't run two pipes on (docs/re-pipes.md "The
;                machine"), but on the Onyx; three on any other machine
;      --layout WORD,...  with --pipes 2 or 3: where the displays are on the host's screen
;                (gfx/screen.asm).  How they lie: side (side by side, pipe 0's on the left: the
;                default), stack (one above the other, pipe 0's on top) or +X+Y (each pipe's top
;                left corner from the one before's; -X, -Y: left of it, above it); swap: the other
;                way about.  And in which windows: one (all in one: the default), docked (a window
;                each, moving together; Shift while dragging takes one away) or apart (a window
;                each)
;      -g FILE   with -G: record every MPG access to FILE (build/repipe.exe replays it); the pipe
;                then stays on the CPUs' thread (-u), so both sides are in one order
;      -W FILE   with -G: write the RealityEngine's screen (after gamma) to FILE as a BMP at exit;
;                also the name screenshots are made from (gfx_tick)
;      -F FILE   with -G: write its frame buffer, every plane, to FILE at exit (gfx/vk.asm
;                vk_dump_fb's format, as gfxview -F: tools/re/fbcmp.py against rerast's dump)
;      -K PREFIX with -G: the name captures are made from, PREFIX_NNN.rcap (tools/drive.py "capture
;                N", "capture stop", "state N"; gfx/capture.asm, docs/re-renderer.md "Captures"; gfx_tick).  A
;                capture is the JIT's state: -K implies --jit
;      -L FILE   with -G: a timeline of the pipe to FILE at exit (gfx/pstat.asm: the guest's swaps,
;                the presents, the retraces and, with -H, FIFO checkpoints; tools/perf/timeline.py)
;      -V        with -G: log each Triangle Bus register the raster stage doesn't know, once
;      -e        end the run (as -c does) when the console input reaches end of file, so a
;                driver (tools/drive.py "stop") can stop it with -W and the trace still written
;      -n FILE   the IO board's NVRAM image, loaded at start and saved at exit (default
;                nvram.bin, the Onyx's nvram_ip19.bin or nvram_ip25.bin; created if missing): 2 KiB, or 4 KiB
;      -Y N      ignored, with a note in the log: since 2026-11-29 the SmartWatch always runs in
;                1999 (Ty; sys/ds1216.asm "The year"; the Onyx's clock has the host's own year).
;                Until then it ran N years behind the host, 28 by default
;      -h YYYYMMDDhhmm  start the SmartWatch at that UTC time instead of the host's, taken into 1999
;                as the host's is: with the devices on cycle time (no -G and no --ether, or -f),
;                every run's guest sees the same clock (clock_start)
;      -f        with -G or --ether: the devices keep cycle time, as without both (sys/sys.inc), and
;                guest time is held to host time only for 2 seconds after window input (pace):
;                repeatable timing, with the guest's clock running ahead of the wall when it idles.
;                With -G the pipe runs on the CPUs' thread (as -u) unless -H is given
;                (docs/timing.md)
;      -l        with -G or --ether: no waker.  By default, while the devices are on host time (not
;                -f), a host thread wakes every WAKE_US on a high-resolution timer and does nothing
;                else, and the emulator's own waits end sooner (wake_start)
;      -J        with -G: IRIX 6.2's depth copies into texture memory are skipped: the CP and the
;                GEs skip the copy's rows, and the raster stage is told the copy whole
;                (gfx/i860jit.asm tc_hook, docs/irix-fixes.md).  Off by default (Ty,
;                2026-11-27): only IRIX 6.2's cp.u and the master's 1998 ge.u have the code it acts on
;      -w HEX    log every write that reaches the bus for this physical word (a watchpoint).  RAM
;                is seen only with -a, on the POWER Series' boards: otherwise the core writes RAM
;                itself
;      -j FILE   with -G: record the GEs' translations, and write those still live to FILE at exit
;                (tools/re/geaot.py makes them a profiling image: docs/re-ge.md "Speed"); implies --jit
;      -k FILE   with -G, in a build with a profiling image: its blocks' execution counts to FILE
;                at exit; implies --jit
;      -z FILE   the fast core's sampling profiler (host/r4kprof.asm), on every board (with -a unused):
;                the CPU thread sampled at about 4 kHz, FILE written at exit for tools/r4kprof.py
;      -a        the accurate core throughout (r3k/r3k.asm, cycle-exact): no switch to the fast
;                core, and with -G the pipe on the CPUs' thread (-u) unless -H is given, so a
;                run is deterministic - the debugging path.  (-B, -E, -Q and -X work on the fast
;                core too: they look at the CPUs between rounds)
;      -O        the default (-a turns it off): the fast core (docs/fast-core.md) once the kernel
;                runs.  The PROM runs on the accurate core (its power-on diagnostics test the
;                caches, parity and the L2), and when CPU 0 clears Status.BEV every CPU settles,
;                the L2s are written back and emptied, and from then on the CPUs run it
;                (r3k_fx_run) - no pipeline, caches, L2 or idle
;                skipping, one cycle per instruction plus the bus's latencies.  (The cycle-exact
;                translator, once -J, was deleted on 2026-11-10; -J is now the texture-copy skip)
;      -T N      the page JIT (r4k/r4kjit.asm, on every board): a block is translated at the Nth time
;                execution comes to its first pc (R4KJIT_BYTES of executable memory, and more with
;                more CPUs).  Default JIT_HOT (8); -T 0 turns it off
;      -N        with -G: a batch run's window - it shows without taking the focus, under the
;                other windows, and never activates (gfx/screen.asm g_vk_quiet; drive.py's mouse and
;                screenshot messages are posted to it, so they still work).  It closes unasked, too
;                (host/control.asm closing)
;      -H        the default with -G (-u, -a or -f turn it off): the RealityEngine's pipe (CP, GEs,
;                raster, Vulkan) on a host thread of its own, behind a ring of FIFO stores
;                (docs/re-threads.md).  Not deterministic; -g turns it off
;      -u        with -G: the pipe on the CPUs' thread, not a thread of its own
;      -1        with -H: the GEs on the pipe thread, one after another, not on threads of their
;                own (by default each GE has a host thread: gfx/gework.asm)
;      -2        the default with -G (--vk-inline turns it off): Vulkan on a host thread of its
;                own (gfx/vkthread.asm, docs/re-threads.md): every draw, present, host read and
;                dump goes there.  First run live 2026-11-10; the default since 2026-11-29 (Ty)
;      --no-display  with -G: no Vulkan, and the window is never shown (gfx/vkthread.asm vt_none):
;                the pipe and the raster stage run and what they draw is dropped.  For tests of a
;                machine with its RealityEngine: drive.py's mouse and keys work, -g's trace has the
;                picture, and -f lets the guest run ahead of the clock (docs/ip19.md)
;      --vk-inline  with -G: no Vulkan thread: each Vulkan call runs on the thread that makes it
;                (the pipe's, or the CPUs' with -u), as before 2026-11-29
;      --hle     the default with -G since 2026-11-29 (Ty; --jit turns it off): venice HLE
;                (gfx/hle.asm, docs/re-hle.md) for a cp.u / ge.u pair it knows (IRIX 5.3, 5.3 +
;                patch 918, 6.2 + patch 2739: gfx/hle.asm ucode_vers): each FIFO command is carried
;                out directly, on Vulkan, instead of by the guest's microcode.  Other images (the
;                PROM's and the kernel's textport, the diagnostics', other releases') run on the JIT
;      --jit     with -G: venice JIT for every image: the guest's own cp.u and ge.u, translated
;                (gfx/cp.asm, gfx/i860jit.asm), as before 2026-11-29; -j, -k and -K imply it
;      --vof FILE[,FILE]...  with -G: the DG2 EEPROM (a FILE a pipe, pipe 0's first; the pipes
;                after the last FILE take that one: one FILE for all; an empty one, as pipe 0's in
;                ",FILE", for none) holds SGI's video format FILE
;                (usr/gfx/ucode/RE/dg2/vof/<name>.u, IRIX 5.1.1's or later) instead of the GE8
;                EEPROM's backup VOF (1280x1024_60), and the window, the scan-out, the cursor's
;                offsets and the retrace are that format's (sys/mpg.asm mpg_init, gfx/vof.asm
;                vof_fits).  Only progressive formats the RM count (--rms) shows (IRIX 6.2's, on
;                one RM): small pixels 1025x768_60, 1200x900_72, 1280x960_76, 850x850_60 and the
;                1280x1024s; medium 640x640_60, 720x544_60, 800x600_60, 960x620_60, 960x680_50
;                and _60; large 640x480_60, 640x496_60, 640x512_60 and 745x224_60 (medium and
;                large since 2026-12-07); on two RMs or four 1600x1200_50 and _60 and
;                1920x1080_60 as well (2026-12-09); not the interlaced, stereo, pixel-replicated
;                or sequential-RGB ones; another is refused with a note
;      --size WxH[,WxH]...  with -G: IRIX's desktop W pixels wide and H high (a size a pipe, as
;                --vof's FILEs: one for all), 640x480 at least and as large as the RM count (--rms)
;                shows (one 1.31 million pixels, two 2.62, four up to 2560x2048; 1280x1024 without
;                it): the DG2 EEPROM holds a format of that size (sys/mpg.asm dg2_fill, gfx/vof.asm
;                vof_make; since 2026-12-27).  --vof's file isn't looked at then.  While IRIX runs, a
;                window's menu "Desktop size" changes it (host/sizeui.asm)
;      --rms N[,N]...  with -G: N RM4 boards (an N a pipe, as --vof's FILEs: one for all), 1
;                (the default), 2 or 4 (2026-12-09): the XMAPs report N
;                (sys/mpg.asm), so the kernel gives a format larger pixels (1280 x 1024: medium
;                on two, large on four, with multisampling), and a tile and a fill's block are
;                80 N pixels wide (gfx/vof.asm recfg_rms; docs/re-raster.md "Tiles, pixel sizes
;                and the RM count")
;      --rmtype T[,T]...  with -G: the RM boards' type (a T a pipe, as --vof's FILEs: one for
;                all), 4 (RM4, the default) or 5 (RM5, RealityEngine2's: 16 MB of texture memory, 4 MB
;                on an RM4), every board of a pipe the same (2026-12-12): gfxinit reads the type
;                by JTAG (sys/mpg.asm .jt_rm), so gfxinfo says "RM5", OpenGL's renderer string
;                ends /8 instead of /2 and texture memory is 4 times as large (gfx/vof.asm
;                recfg_rmt; docs/re-raster.md "Texture memory and the RM type")
;      --home FOLDER  the machine is one of the interface's (ui/, docs/interface.md), and that is its
;                folder: it has no window of its own, but one that the interface shows as a part of its
;                (host/page.asm).  For the interface; a person has no use for it
;      --e2prom FILE  the R4000s' boot-mode stream, instead of roms\ip17e2prom.070-1200-001.bin or, on the
;                Onyx, roms\ip19e2prom.070-1121-002.bin
;      --mouse-log FILE  host mode's timeline (sys/mouse.asm "the timeline": the mouse's raw
;                motion, the blocks, IRIX's pointer, the guest's swaps, with the TSC) written to
;                FILE at exit, for tools/mouselog.py (2026-11-30, for SGIQuake's mouse look)
;      --ether ADAPTER  the IO3 board's Ethernet (sys/lance.asm) on a host adapter's network
;                through Npcap (npcap.com; host/net.asm, docs/ioboard.md "On the host's
;                network"): ADAPTER is its Windows name ("Ethernet", Get-NetAdapter's Name), its
;                description or its {GUID}, or auto, the first Ethernet adapter that is up and has
;                a default gateway.  The guest is a machine of that network with its own station
;                address.  Without --ether nothing reaches a wire (2026-12-14).  With it the devices
;                are on host time, as with the window, unless -f (dev_start)
;      --aso     the Audio/Serial Option on the Onyx's IO4 (sys/aso.asm, docs/aso.md): an Indigo2's
;                sound and six serial ports.  The IO4's PROM finds a new board once: it asks for
;                "update" in its command monitor (docs/ip19.md)
;      --sound auto|exclusive|mute|none|FILE.wav  where its sound goes (host/sound.asm): the
;                computer's default output; there in Windows' exclusive mode, with less delay and
;                no other program's sound; there with silence for the samples; nowhere; a file.
;                Not given: auto with a window that isn't a batch run's (-N, --no-display), else
;                none.  With an output of the computer's the devices run on host time unless -f
;      --aso-port N,WHERE  one of its ports, N = 72 to 77 as IRIX names them (/dev/ttyd72...), to
;                COMn, a serial port of the computer's; pipe:NAME, the named pipe \\.\pipe\NAME; or
;                loop, a plug that joins its lines (host/serial.asm)
;      --mac XX:XX:XX:XX:XX:XX  the station address in the Ethernet ID PROM, instead of
;                08:00:69:BB:00:01, BB the board's number (sys/lance.asm).  Two emulators on one
;                network need different addresses; IRIX wants the first byte 08
;      -b        with -G: the RealityEngine's video format at the Windows desktop's refresh rate
;                (the window's monitor, at most 250 Hz: gfx_rates) instead of its own (60 Hz, or
;                --vof's), so GL programs swap as often as the monitor shows a frame, and IRIX
;                says that rate to a program that asks (since 2026-12-23).  IRIX counts retraces
;                as frames: a program that moves a fixed step a frame runs that much faster (one
;                that moves by the clock, like ideas, just gets smoother)
;      -m        with -G: IRIX's cursor moved only at the retrace, as on the hardware.  By default
;                it is drawn where the kernel has it at each present (sys/irixcur.asm), so it
;                moves at the desktop's refresh rate
;      -M        a host thread per CPU (sys/mt.asm, docs/cpu-threads.md) once IRIX has them all, with
;                -f once the fast core runs, on the Onyx once IRIX's clock runs (sys/ip19.asm
;                "Threads"); this thread then keeps the devices and the host side.  With -G it turns
;                -H on.
;                Not deterministic; not with -a, -g, -B or -E, on the Onyx not with -f.  The
;                default with several CPUs, with -G or --ether and none of those, -f, -u or -z
;                (2026-12-18, Ty).  With a RealityEngine, IRIX 5.3
;                needs venice.o's DEACT race fixed under it (docs/irix-fixes.md "The deactivation in 5.3"): the
;                emulator does that as the kernel starts (sys/irixfix.asm), unless -x
;                With -H or -M the process is held to one logical processor of each core of the
;                host's largest L3; the Onyx's threads to one of every core, or to all while more CPUs
;                run than there are cores (sys/mt.asm "placement").  Not if its affinity was set from
;                outside
;      --one-thread  all CPUs on one host thread, in turns (not -M)
;      --regions off    the JIT without its second tier (docs/r4k.md "The second tier"): to see
;                whether a fault is there
;      --regions check  the interpreter does again what each region of the second tier has done, and
;                the two are compared; the report at the end has what differs.  All CPUs on one thread
;      -y        exact block timing: the page JIT's blocks never run past the check limit (r4k.inc
;                r4k_ctx_t.jit_soft), as in the tests.  By default a block may finish up to its length
;                past it: the run's end and the R4000 timer are then late by at most a block, and each
;                round no longer ends on the interpreter
;      -x        no IRIX fixes: kernels run as loaded.  By default IRIX's own bugs with a known fix
;                (and one slow search, on the Onyx) are fixed in guest memory as a kernel starts
;                (sys/irixfix.asm, docs/irix-fixes.md), on the fast core and the R4000 machines; the
;                disks are never changed.  -x also leaves IRIX's TLB refills
;                to its own handler, which the fast core otherwise does itself (docs/irix-tlb.md)
;      -d        no kept translations: a TLBWR empties what the entry it replaces gave the data translation
;                cache, as the hardware would (r4k_t.tlb_keep and tlb_late, docs/r4k.md "Kept
;                translations"; on by default with IRIX's native refills, off with -x)
;
;  stdout is the guest console (CPU 0's DUART1 channel A), stdin feeds it.  stderr is the log.
;
;  The machine: g_ncpus CPUs of the board --system chose (sys/machine.asm sys_select, first thing
;  in main), RAM at pa 0, the PROM in every CPU's local PROM window, one IO3 board in slot F, and
;  with -G a RealityEngine in slot 12; on the Onyx the IP19 or IP25 boards, MC3s and an IO4, with the
;  RealityEngine2 on the IO4.  The R3000 boards' CPUs, the IP17's R4000 and the Onyx's have their
;  own build_cpu, report_cpu and round (.accurate, .accurate4, .onyx), chosen by g_family.  CPUs run
;  one after the other in quanta of QUANTUM cycles (an idle CPU's clock just moves on: sys/idle.asm);
;  after every round the device step looks at what is due on the device clock (dev_due: the retrace,
;  the polls of the window's mouse and keys, every ms) and the time-driven devices are caught up
;  (node_tick, io_tick, mpg_service: SCSI and the GE's hold on CPU 0's cycles).  Every IO_CYCLES of
;  CPU 0 the host side runs: the console polled, the output flushed, gfx_tick (the window's messages,
;  presents), pace.  docs/timing.md has the rules.
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "sys.inc"
%include "pstat.inc"
%include "mem.inc"
%include "pipe.inc"                               ; (gfx/: a RealityEngine pipe's state, through rbp)
%include "screen.inc"                             ; (gfx/: SHOW_NEW, SHOW_SWAP)
%include "r4k.inc"                                ; (the IP17's core)
%include "hostcpu.inc"
%include "cold.inc"                               ; (sys/: shorter instructions)
%include "logf.inc"                               ; (sys/: LOG)
%include "wtext.inc"                              ; (sys/: WSTR)
%include "version.inc"

R4KJIT_BYTES   equ (256 << 20) + R4K_JIT_OWN      ; (2026-11-16) -T: the page JIT's blocks, their
                                                  ; stubs apart (r4kjit.asm) and the cells; SPEC's
                                                  ; load made 107 MiB of them; and its own tables
R4K_ARENA      equ 64 << 20                       ; ... and the decoded pages (some 20 KiB each)
; (2026-12-18) The Onyx's CPUs share both, and when one part is full everything in it goes.  With 24
; CPUs each running a program of its own (24 copies of SPEC's gcc) it was full ten times a second,
; and the CPUs spent their time making the same blocks again, one at a time: 28 s for what takes
; one of them 1.7 s.  So each CPU past the first adds its part: these are about the proportions in
; which gcc fills them (1 byte of pages to 0.95 of blocks' code, 0.65 of stubs).
R4K_ARENA_CPU  equ 8 << 20
R4KJIT_CPU     equ 16 << 20
JIT_HOT        equ 8                              ; -T's default
FAST_ROUNDS    equ 256                            ; -O: the rounds CPU 0 must look ready for before the
                                                  ; switch to the fast core

default rel
bits 64

extern GetStdHandle, WriteFile, ReadFile, ExitProcess, GetCommandLineA
extern CreateFileA, CloseHandle, GetFileSizeEx
extern mem_start                                  ; (sys/mem.asm)
extern os_read_file, os_vfree                     ; (sys/osutil.asm)
extern GetFileType, GetConsoleMode, SetConsoleMode, SetConsoleCtrlHandler
extern GetNumberOfConsoleInputEvents, ReadConsoleInputA, PeekNamedPipe
extern QueryPerformanceCounter, QueryPerformanceFrequency

extern r3k_run, r3k_reset, r3k_flush_caches, r3k_clear_tlb
extern l2_flush, g_fx_ctx
extern fxi_skip, fxi_after, fxi_report, g_vk_quiet
extern g_host_cursor                              ; gfx/screen.asm: 0 with --raw-mouse
extern g_mlog, g_mlog_cap, g_mlog_n               ; sys/mouse.asm: --mouse-log's records
extern g_ioprom, g_ioprom_size, g_switch
extern g_ge8prom, g_ge8prom_size, g_mpg_trace, mpg_init, mpg_finish, mpg_service
extern g_fcg                                      ; (gfx/pipe.asm: the pipes are the Onyx's)
PIPE_EXTERN g_vof_body, g_vof_size                ; --vof, --size (sys/mpg.asm, gfx/vof.asm)
extern vof_body, vof_fits, vof_room
extern recfg_rms, recfg_rmt                       ; --rms, --rmtype (gfx/vof.asm)
extern pipe_path                                  ; (gfx/pipes.asm)
PIPE_EXTERN g_pipe_no
extern g_tcopy                                    ; (gfx/i860jit.asm: -J)
extern g_hle, hle_finish                          ; (gfx/hle.asm: venice HLE, the default; --jit)
extern mpg_vsync, mpg_vsync_due, g_fl_wait
extern pipe_start, pipe_stop, g_pipe_frame, g_pipe_svc, g_pipe_msgs, pipe_workers
PIPE_EXTERN g_pipe_threaded
extern vt_start, vt_stop, g_vk_none              ; (gfx/vkthread.asm)
extern g_vk_told, g_vk_bad, dlg_gone             ; (gfx/vk.asm, host/dialog.asm)
extern g_gl_ok                                   ; (gfx/vk.asm: venice HLE's GL pipeline exists)
extern pipe_busy, pipe_awake, pipe_publish, g_pipe_pub
extern mt_start, mt_stop, mt_lock, mt_unlock, mt_time, mt_place, mt_looks, mt_nap, mt_waits, g_time, g_limit
extern mt_places, mt_tight, mt_ready, mt_over, mt_back
extern screen_init, scr_layout, scr_pump, scr_due, scr_refresh, scr_rate, g_vk_hmove
                                                  ; (gfx/screen.asm: the windows)
extern vk_present, vk_dump_bmp, vk_dump_fb, vk_finish, g_raster_verbose, vk_tick_note
PIPE_EXTERN g_vk_dirty                            ; (gfx/vk.asm)
extern g_pipe_wait, mpg_vsync_hz
extern irixcur_tick, irixcur_report, g_cur_off  ; (sys/irixcur.asm: IRIX's cursor at the host's rate)
extern mouse_report                               ; (sys/mouse.asm: what the host's cursor did)
extern media_attach, media_start, media_tick      ; (host/media.asm: -R, the CD-ROM drives' discs)
extern log_why                                    ; (... Windows' words for an error)
extern ctl_tick                                   ; (host/control.asm: what its thread asks)
extern ctl_init, ctl_start                        ; (host/control.asm: the window's menu, requests)
extern copy_tick                                  ; (host/copy.asm: files into IRIX and out of it)
extern drop_tick                                  ; (host/drop.asm: ... dropped on the window)
extern ui_asked, ui_main, ui_fault_log, ui_fault_said     ; (ui/main.asm: B2R's interface)
extern vk_there, MessageBoxW                      ; (gfx/vkload.asm)
extern page_start, page_key, page_picture, page_last, g_home, g_home_pic
extern g_scr_home                                 ; (host/page.asm, gfx/screen.asm: --home)
extern share_opt                                  ; (host/shareui.asm: --share, --share-ro)
extern share_tick                                 ; (host/share.asm: the folders that IRIX uses)
extern nfs_start, nfs_report                      ; (host/nfs.asm: their server)
extern g_aso, asoser_plug                         ; (sys/aso.asm, sys/asoser.asm: --aso)
extern snd_open, snd_close, g_snd_out             ; (host/sound.asm: --sound)
extern ser_open                                   ; (host/serial.asm: --aso-port)
%if BOARD_LANCE
extern lance_set_mac, lance_attach, net_report    ; (sys/lance.asm, host/net.asm: --mac, --ether)
extern g_net_on                                   ; (host/net.asm: 1 once --ether's wire is open)
%endif
extern g_ge_rec, ge_aot_dump, ge_aot_report
PIPE_EXTERN g_swaps, g_draw_n                     ; (gfx/raster.asm: the guest's swaps; entries pending)
extern g_vk_input, cap_start, cap_stop, cap_state, mpg_trace_pos
PIPE_EXTERN g_vk_shot, g_vk_cap                   ; (gfx/vk.asm)
extern Sleep
extern g_ps, pstat_init, pstat_report, pstat_finish, pstat_tl_open ; (gfx/pstat.asm)
extern log_hex64, node_log_finish, g_watch
extern mouse_poll, kbd_poll
extern g_skip_hold                                ; (sys/idle.asm: skip_hold's answer)
extern link_pending                               ; (host/link.asm)
extern rtc_init, io_tick, g_nvram
extern GetSystemTime, CreateFileMappingA, MapViewOfFile
extern CreateWaitableTimerExW, SetWaitableTimer, WaitForSingleObject, WaitForMultipleObjects, mpg_pending, scsi_pending, g_idle_active
extern CreateThread, CreateEventA, SetEvent       ; wake_start, dev_start, nap_end
extern AddVectoredExceptionHandler, SetUnhandledExceptionFilter, GetModuleHandleA, AllocConsole
extern GetLastError, RtlNtStatusToDosError
extern sdev_attach
extern irixfix_attach, irixfix_tick, g_kfix_off, g_kfix_flush

; the IP17 (docs/ip17.md): the R4000 core (r4k/) and the board (sys/ip17.asm), which a run has
; when g_family is FAMILY_IP17; the R3000's subsystems are then never called
extern ip17_config, g_r4k_ctx
extern r4k_run, r4k_reset, r4k_attach, r4k_written, r4k_flush, r4k_sync, r4k_ctx_init, r4k_rom, r4k_jit
extern r4k_cache_mode, r4k_cache_mem
extern ip17_count, ip17_after, ip17_posts
extern g_e2prom, g_e2prom_size
extern prof_start, prof_finish                   ; (host/r4kprof.asm: -z)
extern irix_refill, irix_refill_lite              ; (sys/irixr4k.asm)
extern ip17_irixfix_tick, ip19_irixfix_tick       ; (sys/irixfix.asm, their halves)
extern ip19_irixfix_kernel
; the Onyx (docs/ip19.md, docs/ip25.md): the same core, as an R4400 or an R10000, with
; sys/ip19.asm's and sys/io4.asm's boards, when g_family is FAMILY_IP19 or FAMILY_IP25
extern ip25_config                                ; (sys/ip25.asm)
extern ip19_setup, ip19_earom, ip19_scache_log, ip19_prom_fix, ip19_run, ip19_due
extern ip19_reset_due, ip19_reset, ip19_os
extern ip19_mt_start, ip19_mt_stop, ip19_mt_watch, ip19_mt_hold, ip19_mt_release, rtc_host
extern mt_pipe_msgs, mt_kick
extern ip19_mt_napping, mt19_napped
extern ip19_mt_poll, ip19_mt_pass, ip19_mt_due, ip19_mt_away, ip19_mt_back
extern io4_flash_load, io4_reset, io4_tick_all, io4_due, g_io4_nvram
extern s1_pending, sc_reset, g_sc_switches
extern sys_select, sys_opt, sys_banner            ; (sys/machine.asm: --system and the rest)
extern cpu_start, cpu_tier, cpu_name              ; (sys/hostcpu.asm)
extern wtext_start                                ; (sys/wtext.asm)
extern ko_hot, ko_vfy                             ; (r4k/r4kopt.asm: --regions)
extern irix65_refill, irix65_refill_lite, g_refill_why, g_refill_other ; (sys/irixr4k.asm)
extern irix65_r10k_refill, irix65_r10k_refill_lite ; (sys/irixr10k.asm)
extern lance_board_mac                            ; (sys/lance.asm)

global main, dev_update, dev_now, host_iotimer, os_up, qpc_freq, cpu_hold

QUANTUM      equ 4000
; (2026-12-25) That is what the CPUs that take turns on one host thread run, so that none waits long for a lock
; another has.  A machine's only CPU, and one with a host thread of its own, runs QUANTUM_US of its
; clock, if that is more: 16,000 cycles at 250 MHz, some 3.5 us of the host's time now.  Ending a run and
; starting the next cost a tenth of it at 4000.
QUANTUM_US   equ 64
MLOG_CAP     equ 1 << 20      ; --mouse-log: records kept (32 bytes each; minutes of a busy mouse)
PIPES_CPUS   equ 4            ; --pipes 2: the most CPUs it goes with, a SkyWriter's (but for the
                              ; Onyx, which takes any count).  IRIX knows a CPU's
                              ; interrupt to another by the sender's MP Bus ID, and gives the second
                              ; pipe ids 4 to 8: with 8 CPUs, 5.3's driver takes CPU 4's and 6's for
                              ; the pipe's ("FIFO overflowed!") and the kernel panics (2026-12-10)
PIPE_PUB     equ 1024         ; -H: the CPU side's FIFO stores queued before they go to the pipe
                              ; thread (gfx/pipe.asm "Batches"); the run loop publishes the rest
                              ; after each round of runs
; The run loop's periodic work is counted in CPU 0's cycles or on the device clock, not in rounds,
; so that the quantum (-Q, QUANTUM) changes only how long each CPU runs before the next takes over,
; never how often the host side, the retrace or the device clock come round.  (Counted in rounds, a
; 4000-cycle quantum made the host side come every 25.6 ms of guest time, and in cycle time the
; retrace followed it: 39 Hz instead of 60.)  The retrace and the polls are looked at every round
; (dev_due); only the host's own work waits for the host side.  IO_CYCLES is 6.4 ms at 40 MHz: 256
; rounds of the old 1000-cycle quantum.
IO_CYCLES    equ 256000
; -M (docs/cpu-threads.md): the system thread's step comes every SYS_WAIT (100 ns units: 0.25 ms),
; and its host side at least every 2^-SYS_HOST_SHIFT s of host time (2 ms) as well as every
; IO_CYCLES of g_time (the CPUs' clocks race ahead of the host's when the devices are on host time)
SYS_WAIT       equ 2500
SYS_GAP        equ 12000           ; TSC ticks, some 3 us: .sys_again's 2
SYS_HOST_SHIFT equ 9
; While every CPU is idle the system thread naps SYS_NAP instead: a CPU that wakes in a nap ends it
; (mt_kick), so does the next vertical retrace (sys_until), and an idle CPU's timer comes at most a
; nap late, which IRIX's resetcounter takes off the next tick on the Onyx (6.5.5: the overage is
; subtracted); the Power Series' 8254s run on by themselves
SYS_NAP        equ 10000
CMD_MAX        equ 32768                          ; the command line's longest is Windows' own
MT_DEFAULT     equ 2                              ; opt_mt: neither -M nor --one-thread was given

section .data
s_prom_ip17:  db "roms\ip17prom.070-081x-005.bin", 0   ; the boot PROMs: the IP17's, and the
s_prom_ps:    db "roms\ip15prom.070-040x-008.bin", 0   ; IP15's for the IP7, IP13 and IP15
s_prom_ip19:  db "roms\ip19prom.070-1122-011.bin", 0   ; the IP19's
s_prom_ip25:  db "roms\ip25prom.070-1466-001.bin", 0   ; the IP25's
s_e2prom_def: db "roms\ip17e2prom.070-1200-001.bin", 0
s_e2prom_19:  db "roms\ip19e2prom.070-1121-002.bin", 0  ; the IP19's ("EAROM")
s_r4kq:       db "  full %: pages ", 0
s_r4kr:       db " code ", 0
s_r4ks:       db " stubs ", 0
s_r4kt:       db " cells ", 0
section .bss
exc_logged:   resd 1
exc_xstop:    resd 1                              ; -X matched: main stops after the round
exc_last:     resd 1
exc_last_pc:  resq 1
exc_last_va:  resq 1
section .data
align 8, db 0
sys_due:      dq -1                               ; -M on the Onyx: the device clock of the next thing its
                                                  ; IO4 has due (io4_due); all ones: nothing (sys_until)
s_ioprom_def: db "roms\io3bprom.070-035x-010.bin", 0
s_io4prom_def: db "roms\io4prom.bin", 0           ; the Onyx's: SGI's file for the IO4's flash
s_nvram_def:  db "nvram.bin", 0
s_nvram_19:   db "nvram_ip19.bin", 0              ; (the IO4's 4096 bytes: a file of its own)
s_nvram_25:   db "nvram_ip25.bin", 0              ; (and by CPU board: its PROM keeps the boards in it)
s_v3:         db ": the code without AVX-512", 0
s_v4:         db ": the code with AVX-512", 0
s_nocow:      db "b2r: -o protects only the -D disks after it, and there is none: put -o before -D", 0
s_ge8kind:    db "b2r: -G takes GE8prom.u, not the Onyx's RealityEngine2's: ", 0
s_ge10kind:   db "b2r: the Onyx's RealityEngine2 takes GE10prom.u (-G), not this image: ", 0
WSTR w_b2r, "Back2Reality"
WSTR w_novkdll, "B2R draws with Vulkan, and this PC has none. It is part of the graphics driver: ", \
                "the newest one from the maker of the graphics card has it."
align 8
gfx_rate:     dq 60           ; other drawing's presents a second at most, and
gfx_swap_rate: dq 80          ;   swaps' (gfx_frame; gfx_rates sets both)
gfx_hz:       dd 60           ; the Windows desktop's refresh rate, at most GFX_HZ_MAX (gfx_rates)
s_mt_no:      db "b2r: -M ignored: it needs the fast core (not -a), and not -g, -B or -E", 0
s_mt_free:    db "b2r: -M ignored: the Onyx's threads need the host's time (not -f)", 0
s_mt_ip17:    db "b2r: -M ignored: the Crimson has one CPU", 0
s_mt:         db "b2r: -M: a host thread per CPU from cycle ", 0
s_lhle:       db "hle", 0                         ; --hle
s_lvkin:      db "vk-inline", 0                   ; --vk-inline
s_lregions:   db "regions", 0
s_off:        db "off", 0
s_check:      db "check", 0
s_lone:       db "one-thread", 0                  ; --one-thread
s_lhome:      db "home", 0                        ; --home FOLDER
s_le2prom:    db "e2prom", 0                      ; --e2prom FILE
s_ljit:       db "jit", 0                         ; --jit
s_lraw:       db "raw-mouse", 0                   ; --raw-mouse
s_lnodisp:    db "no-display", 0                  ; --no-display
s_lmlog:      db "mouse-log", 0                   ; --mouse-log FILE
s_lvof:       db "vof", 0                         ; --vof FILE
s_lsize:      db "size", 0                        ; --size WxH
s_lrms:       db "rms", 0                         ; --rms N
s_lrmt:       db "rmtype", 0                      ; --rmtype T
s_lpipes:     db "pipes", 0                       ; --pipes N
s_llayout:    db "layout", 0                      ; --layout WORD,...
s_lether:     db "ether", 0                       ; --ether ADAPTER
s_lmac:       db "mac", 0                         ; --mac XX:XX:XX:XX:XX:XX
s_laso:       db "aso", 0                         ; --aso
s_lsound:     db "sound", 0                       ; --sound WHERE
s_lasoport:   db "aso-port", 0                    ; --aso-port N,WHERE
s_snone:      db "none", 0
s_sauto:      db "auto", 0
s_lshare:     db "share", 0                       ; --share FOLDER
s_lsharero:   db "share-ro", 0                    ; --share-ro FOLDER
s_novof:      db "b2r: --vof: cannot read ", 0
s_vofform:    db "b2r: --vof: not a video format file of IRIX 5.1.1 or later (dg2/vof/*.u): ", 0
s_voffit:     db "b2r: --vof: a format the display doesn't model (the RM count's, progressive): ", 0
s_pipecpus:   db "b2r: --pipes 2: only with up to 4 CPUs, as on a SkyWriter (--system 4D/440, or IP17): IRIX's second pipe takes the interrupt ids of CPUs 4 to 7", 0
s_pipes3:     db "b2r: --pipes 3: only on the Onyx (--system Onyx), whose third pipe is on a second IO4 (sys/io4.asm)", 0
s_asoonly:    db "b2r: --aso, --sound, --aso-port: the Audio/Serial Option is a board of the Onyx's (--system Onyx --aso)", 0
s_usage:      db "usage: b2r --system IP7|IP13|IP15|IP17|IP19|IP25|4D/2x0|4D/3x0|4D/4x0|Crimson|Onyx [--num-cpus n] [--cpu-mhz n] [--mem MiB] [-p prom] [-i ioprom] [-c Mcycles] [-s hexswitch] [-t] [-v] [-q] [-U] [-S] [-I] [-P Mcycles [-r]] [-w hexpa] [-B hexpc [-C cpu]] [-Q n] [-A Mcycles] [-E [-X hexepc]] [-n nvram] [-h YYYYMMDDhhmm] [-o] [-D c,id,disk] [-R c,id[,cdimage|folder]] [--share folder] [--share-ro folder] [-G ge8prom [-g mpgtrace] [-W screen.bmp] [-F fb.bin] [-K capture] [-L timeline] [-V] [-f] [-l] [-J] [-N] [-H [-1] | -u] [-2 | --vk-inline] [-b] [-m] [--hle | --jit] [--no-display] [--raw-mouse] [--mouse-log file] [--home folder] [--e2prom file] [--vof format.u[,format.u[,format.u]]] [--size WxH[,WxH[,WxH]]] [--rms 1|2|4[,1|2|4[,1|2|4]]] [--rmtype 4|5[,4|5[,4|5]]] [--pipes 1|2|3] [--layout side|stack|+X+Y[,swap][,one|docked|apart]]] [-a | [-O] [-T n] [--regions off|check] [-M | --one-thread]] [-z profile] [--host-cpu v3] [-e] [--ether adapter|auto [-f] [-l]] [--mac xx:xx:xx:xx:xx:xx] [--aso [--sound auto|exclusive|mute|none|file.wav] [--aso-port 72..77,COMn|pipe:name|loop]]", 0
s_sample:     db "pc sample:", 0

section .bss
alignb 64
cpus:         resq MAX_CPUS
nodes:        resq MAX_CPUS
hin:          resq 1
in_type:      resd 1                              ; stdin: GetFileType's, 2 only for a real console
in_pending:   resd 1                              ; -1: none, else a character waiting for the UART
in_eof:       resd 1
opt_prom:     resq 1
opt_ioprom:   resq 1
opt_ge8prom:  resq 1          ; -G: GE8 EEPROM image = a RealityEngine in MP Bus slot 12
opt_vof:      resq PIPES_MAX  ; --vof: a pipe's video format file for the DG2 EEPROM
opt_size:     resd PIPES_MAX  ; --size: a pipe's desktop, w | h << 16 (0: not said)
opt_rms:      resd PIPES_MAX  ; --rms: a pipe's RM boards (0: not said)
opt_rmt:      resd PIPES_MAX  ; --rmtype: their type, 4 or 5 (0: not said, RM4)
opt_pipes:    resd 1          ; --pipes: RealityEngine pipes (0: not said, one)
              alignb 8
opt_wbmp:     resq 1          ; -W: the RealityEngine screen to a BMP at exit
opt_gedump:   resq 1          ; -j: the GEs' translations to a file at exit
opt_gecount:  resq 1          ; -k: the profiling image's counts to a file at exit
opt_fb:       resq 1          ; -F: its frame buffer, every plane, at exit
opt_mlog:     resq 1          ; --mouse-log: the timeline's file (mlog_write)
opt_ether:    resq 1          ; --ether: the host adapter of the LANCE's wire (host/net.asm)
opt_sound:    resq 1          ; --sound: where the Audio/Serial Option's goes (host/sound.asm)
opt_e2prom:   resq 1          ; --e2prom: the R4000s' boot-mode stream (0: the board's own, in roms\)
opt_mac:      resb 8          ; --mac: the ID PROM's station address, wire order
opt_mac_set:  resd 1          ;   (1: given)
              resd 1
mlog_tsc0:    resq 1          ;   the TSC and QPC when it was asked for (the TSC's rate, at exit)
mlog_qpc0:    resq 1
mlog_hdr:     resb 64         ;   the file's header (mlog_write)
opt_kpfx:     resq 1          ; -K: the name captures are made from (capreq)
opt_prof:     resq 1          ; -z: the sampling profile's file (host/r4kprof.asm)
opt_exact:    resd 1          ; -y: exact block timing (IP17: r4k_ctx_t.jit_soft stays 0)
opt_cow:      resd 1          ; -o: the -D disks after it are copy-on-write; bit 1: there was one
                              ; (attach_image)
opt_nokeep:   resd 1          ; -d: no kept translations (r4k_t.tlb_keep)
ram_large:    resd 1          ; 1: guest RAM is on 2 MiB pages (sys/mem.asm)
opt_clock:    resq 1          ; -h: the SmartWatch's start, YYYYMMDDhhmm UTC (0: the host's clock)
opt_tl:       resq 1          ; -L: the pipe's timeline, written at exit (gfx/pstat.asm)
ml_t0:        resq 1          ; (pstat: the run loop's stages start here, core_lap and the rest;
ml_t1:        resq 1          ; -M: the host side's start, 0 when it didn't run)
opt_eofstop:  resd 1          ; -e: stop at the console input's end of file
              resd 1
gfx_on:       resd 1          ; the RealityEngine window is up
              resd 1
opt_free:     resd 1          ; -f: the devices on cycle time (sys/sys.inc), pace holds the guest back after input
opt_vblank:   resd 1          ; -b: the video format at the desktop's refresh rate
dev_timer:    resq 1          ; dev_wait's timer (0: none, Sleep)
nap_ev:       resq 1          ; ... and what else ends its nap (nap_end)
napping:      resd 1          ; 1: dev_wait is about to nap, or naps
              resd 1
wake_timer:   resq 1          ; the waker's timer (wake_start)
opt_nowake:   resd 1          ; -l: no waker
wake_pause:   resd 1          ; 1: the waker waits (the Onyx's system thread is one: .mt19_go)
sys_waits:    resq 2          ; the system thread's wait with -M: its timer, mt_kick
              resd 1
pace_on:      resd 1          ; pace: guest time held to host time (-f: input was recent)
              resd 1
pace_in:      resq 1          ; host time of the last window input
pace_q:       resq 1          ; the anchor: host time
pace_c:       resq 1          ; and CPU 0's cycle then
opt_nvram:    resq 1
systime:      resw 8
opt_cycles:   resq 1
opt_sample:   resq 1
opt_regs:     resd 1
opt_break:    resd 1
opt_bcpu:     resd 1                              ; -C: the CPU number + 1 (0: any)
opt_quantum:  resd 1          ; a turn on the one thread, in cycles (-Q; 0, not given: host_clock)
mt_quantum:   resd 1          ; a run on a CPU's own thread
              resd 1
opt_arm:      resq 1                              ; -A: cycles before -Q / -B apply
opt_exc:      resd 1                              ; -E
opt_xepc:     resd 1                              ; -X: stop at an exception with this EPC
opt_acc:      resd 1                              ; -a: the accurate core throughout
opt_fast:     resd 1                              ; -O (default): the fast core once the kernel runs
opt_jit_at:   resd 1                              ; -T: the page JIT's threshold (0: off)
opt_hthread:  resd 1                              ; -H: the pipe on its own host thread (1 the
                                                  ; default, 2 given, 0 -u / -a)
opt_mt:       resd 1                              ; 1: a host thread per CPU (-M), 0: none
                                                  ; (--one-thread), MT_DEFAULT: by the machine
opt_gw1:      resd 1                              ; -1: the GEs on the pipe thread
opt_vt:       resd 1                              ; -2 (the default; --vk-inline 0): Vulkan on a thread of its own
next_ioq:     resq 1                              ; -M: host time of the next host side at the latest
sys_again:    resd 1                              ; -M: no wait before the next pass (.mt_go)
skip_guard:   resd 1                              ; the pipe has its own thread (skip_hold)
fast_wait:    resd 1                              ; -O: rounds CPU 0 has looked ready (FAST_ROUNDS)
onyx_phase:   resd 1                              ; onyx_mode's: 0 the PROM, 1 the JIT runs and an
                                                  ; R10000's cache arrays are there, 2 they are gone,
                                                  ; 3 the kernel's code has been mended: nothing left to do
alignb 8
exc_lastpc:   resd MAX_CPUS                       ; -E: each CPU's fetch pc last round
next_sample:  resq 1
mt19_ahead:   resq 1                              ; -M on the Onyx: what CPU 0's cycles were ahead of the
                                                  ; device clock by when the threads started
next_io:      resq 1                              ; CPU 0's cycle of the next host side (IO_CYCLES)
next_dev:     resq 1                              ; and of the next device step (DEV_CYCLES)
next_poll:    resq 1                              ; the device clock of the next poll of the mouse and
                                                  ; the keyboard (dev_due: a ms)
dev_steps:    resd 1
              alignb 8
dev_gap:      resq 1                              ; dev_update: the host counter's ticks between two steps of
dev_next:     resq 1                              ; a catch-up (0: none), and when the next may come
dev_step:     resq 1                              ; the host's steps in the run's cycles (host_clock):
poll_ticks:   resq 1                              ; DEV_STEP, POLL_TICKS, DEV_WAIT's, PACE_SLACK
dev_wait_cyc: resq 1
pace_slack:   resq 1
smp_qpc:      resq 1                              ; -P: host time of the last sample (0: t0)
smp_ret:      resq MAX_CPUS                       ; -P: each CPU's instret at the last sample
cmdline_ptr:  array CMD_MAX
qpc_freq:     resq 1
t0:           resq 1
t1:           resq 1
inrec:        resb 32
scratch:      resq 4
each_n:       resd 1                              ; (mpg_waits, busy_others: EACH_PIPE's result)
alignb 8
each_at:      resq 1

; a pipe's: its presents (gfx_frame), the names of its screenshots and captures (shot, capreq)
PIPE_STATE host
gfx_last:     resq 1          ; host time of the last present
gfx_last_swap: resq 1         ; ... and of the last one at a guest swap
gfx_hm_until: resq 1          ; host time the host's mouse's presents stop
gfx_swaps:    resd 1          ; g_swaps at the last present
gfx_hm_seen:  resd 1          ; g_vk_hmove at the last look
gfx_hm_on:    resd 1          ; 1: the host's mouse moving lately: a present every refresh
shot_path:    resb 280        ; -W's name with _nnn before the extension
cap_path:     resb 280        ; -K's with _nnn.rcap
PIPE_STATE_END

; ── small host helpers ──────────────────────────────────────────────────────────────────────────

; rax = buffer (0 on failure), rdx = size  ←  load_file(rcx = path): for the run (a ROM), in a
; region of the emulator's memory named as the file
load_file:
  push rbx
  push rsi
  push rdi
  sub rsp, 64
  mov rsi, rcx
  mov edx, 0x80000000                             ; GENERIC_READ
  mov r8d, 1                                      ; FILE_SHARE_READ
  xor r9d, r9d
  mov qword [rsp + 32], 3                         ; OPEN_EXISTING
  mov qword [rsp + 40], 0x80
  mov qword [rsp + 48], 0
  call CreateFileA
  cmp rax, -1
  je .fail
  mov rbx, rax
  mov rcx, rbx
  lea rdx, [rsp + 56]
  call GetFileSizeEx
  mov rdi, [rsp + 56]
  lea rcx, [rdi + 4096]
  xor edx, edx
  mov r8, rsi
  call mem_get
  mov rsi, rax
  mov rcx, rbx
  mov rdx, rsi
  mov r8d, edi
  lea r9, [rsp + 56]
  mov qword [rsp + 32], 0
  call ReadFile
  mov rcx, rbx
  call CloseHandle
  mov rax, rsi
  mov rdx, rdi
  jmp .done
.fail:
  xor eax, eax
  xor edx, edx
.done:
  BACK 64, rbx, rsi, rdi

; rax = parse_num(rcx = string, edx = base 10 / 16): digits up to the first non-digit, so a hex
; value takes no 0x prefix (it would parse as 0)
parse_num:
  xor eax, eax
.loop:
  movzx r8d, byte [rcx]
  lea r9d, [r8 - '0']
  cmp r9d, 10
  jb .digit
  or r8d, 0x20                                    ; letters, either case
  lea r9d, [r8 - 'a' + 10]
  cmp r9d, 10
  jb .done
  cmp r9d, 16
  jae .done
.digit:
  cmp r9d, edx
  jae .done
  imul rax, rdx
  add rax, r9
  inc rcx
  jmp .loop
.done:
  ret

; parse_args(): fill the opt_* fields and the other modules' variables some options set directly
; (g_trace, g_switch, ...); -D / -R attach their images here.  Arguments are split at spaces and
; tabs; a token may be quoted.  rax = 0 on success, 1 on a usage error, 2 for two pipes with too
; many CPUs, 3 for an -o with no -D after it, 4 for three pipes on a machine that isn't an Onyx
parse_args:
  push rbx
  push rsi
  push rdi
  push r12
  sub rsp, 40
  mov dword [opt_fast], 1                         ; the defaults: the fast core, its page JIT,
  mov dword [opt_jit_at], JIT_HOT                 ; and with -G the pipe and Vulkan on threads of
  mov dword [opt_mt], MT_DEFAULT                  ; (a host thread per CPU: decided below)
  mov dword [opt_hthread], 1                      ; their own (-2 since 2026-11-29, Ty), and
  mov dword [opt_vt], 1                           ; venice HLE for the pairs it knows (--hle, since
  mov dword [g_hle], 1                            ; 2026-11-29, Ty; gfx/hle.asm)
  lea rax, [s_prom_ps]                            ; the board's boot PROM
  lea rdx, [s_prom_ip17]
  cmp dword [g_family], FAMILY_IP17
  cmove rax, rdx
  lea rcx, [s_ioprom_def]
  lea rdx, [s_nvram_def]
  cmp dword [g_family], FAMILY_IP19
  jb .names
  lea rax, [s_prom_ip19]
  lea rcx, [s_io4prom_def]
  lea rdx, [s_nvram_19]
  je .names
  lea rax, [s_prom_ip25]
  lea rdx, [s_nvram_25]
.names:
  mov [opt_prom], rax
  mov [opt_ioprom], rcx
  mov [opt_nvram], rdx
  call GetCommandLineA
  mov rsi, rax
  mov rdi, [cmdline_ptr]
  ; copy, turning separators into NULs and dropping quotes
  xor ecx, ecx                                    ; in quotes?
.copy:
  mov al, [rsi]
  inc rsi
  test al, al
  jz .copied
  cmp al, '"'
  jne .nq
  xor ecx, 1
  jmp .copy
.nq:
  test ecx, ecx
  jnz .store
  cmp al, ' '
  je .sep
  cmp al, 9
  jne .store
.sep:
  xor eax, eax
.store:
  mov [rdi], al
  inc rdi
  mov rax, [cmdline_ptr]
  lea rax, [rax + CMD_MAX - 96]
  cmp rdi, rax
  jb .copy
.copied:
  mov byte [rdi], 0
  mov byte [rdi + 1], 0
  mov r12, rdi                                    ; end
  mov rsi, [cmdline_ptr]
  call .next_token                                ; skip the program name
  and dword [g_tcopy], 0                          ; texture copies run as SGI's microcode has them
.args:                                            ; unless -J
  call .next_token
  test rax, rax
  jz .ok
  mov rbx, rax
  cmp byte [rbx], '-'
  jne .usage
  cmp byte [rbx + 1], '-'                         ; a long option (every letter is taken)
  je .long
  movzx eax, byte [rbx + 1]
  cmp eax, 't'
  je .t
  cmp eax, 'v'
  je .v
  cmp eax, 'q'
  je .q
  cmp eax, 'I'
  je .I
  cmp eax, 'S'
  je .S
  cmp eax, 'U'
  je .U
  cmp eax, 'r'
  je .R
  cmp eax, 'E'
  je .E
  cmp eax, 'V'
  je .V
  cmp eax, 'e'
  je .e
  cmp eax, 'f'
  je .f
  cmp eax, 'O'
  je .O
  cmp eax, 'N'
  je .N
  cmp eax, 'H'
  je .H
  cmp eax, 'M'
  je .M
  cmp eax, 'a'
  je .a
  cmp eax, 'u'
  je .u
  cmp eax, '1'
  je .one
  cmp eax, '2'
  je .two
  cmp eax, 'x'
  je .x
  cmp eax, 'd'
  je .d
  cmp eax, 'y'
  je .y
  cmp eax, 'b'
  je .b
  cmp eax, 'm'
  je .m
  cmp eax, 'o'
  je .o
  cmp eax, 'J'
  je .J
  cmp eax, 'l'
  je .l
  ; options with a value
  push rax
  push rax
  call .next_token
  mov rbx, rax
  pop rax
  pop rax
  test rbx, rbx
  jz .usage
  cmp eax, 'p'
  je .p
  cmp eax, 'i'
  je .i
  cmp eax, 'c'
  je .c
  cmp eax, 's'
  je .s
  cmp eax, 'P'
  je .P
  cmp eax, 'w'
  je .w
  cmp eax, 'B'
  je .B
  cmp eax, 'C'
  je .C
  cmp eax, 'Q'
  je .Q
  cmp eax, 'A'
  je .A
  cmp eax, 'X'
  je .X
  cmp eax, 'n'
  je .nv
  cmp eax, 'D'
  je .disk
  cmp eax, 'R'
  je .cdrom
  cmp eax, 'Y'
  je .Y
  cmp eax, 'h'
  je .h
  cmp eax, 'G'
  je .G
  cmp eax, 'g'
  je .g
  cmp eax, 'W'
  je .W
  cmp eax, 'F'
  je .F
  cmp eax, 'j'
  je .j
  cmp eax, 'k'
  je .k
  cmp eax, 'K'
  je .K
  cmp eax, 'L'
  je .L
  cmp eax, 'T'
  je .T
  cmp eax, 'z'
  je .z
  jmp .usage
.z:
  mov [opt_prof], rbx
  jmp .args
.T:
  mov rcx, rbx
  mov edx, 10
  call parse_num
  mov [opt_jit_at], eax
  jmp .args
.K:
  mov [opt_kpfx], rbx
  jmp .args
.L:
  mov [opt_tl], rbx
  jmp .args
.j:
  mov [opt_gedump], rbx
  mov dword [g_ge_rec], 1
  jmp .args
.k:
  mov [opt_gecount], rbx
  jmp .args
.W:
  mov [opt_wbmp], rbx
  jmp .args
.F:
  mov [opt_fb], rbx
  jmp .args
.G:
  mov [opt_ge8prom], rbx
  jmp .args
.g:
  mov [g_mpg_trace], rbx
  jmp .args
.nv:
  mov [opt_nvram], rbx
  jmp .args
.disk:
  mov rcx, rbx
  call attach_image
  test eax, eax
  jnz .usage
  jmp .args
.cdrom:
  mov rcx, rbx
  call media_attach
  test eax, eax
  jnz .usage
  jmp .args
.Y:                                               ; -Y N: its value dropped, so command lines
  ; that still pass it run (the SmartWatch always runs in 1999: sys/ds1216.asm)
  LOG "b2r: -Y ignored: the SmartWatch always runs in 1999 (sys/ds1216.asm)", NL
  jmp .args
.h:
  mov rcx, rbx
  mov edx, 10
  call parse_num
  mov [opt_clock], rax
  jmp .args
.Q:
  mov rcx, rbx
  mov edx, 10
  call parse_num
  mov [opt_quantum], eax
  jmp .args
.E:
  mov dword [opt_exc], 1
  jmp .args
.V:
  mov dword [g_raster_verbose], 1
  jmp .args
.e:
  mov dword [opt_eofstop], 1
  jmp .args
.f:
  mov dword [opt_free], 1
  jmp .args
.O:
  mov dword [opt_fast], 1
  jmp .args
.N:
  mov dword [g_vk_quiet], 1
  jmp .args
.H:
  mov dword [opt_hthread], 2
  jmp .args
.u:
  and dword [opt_hthread], 0
  jmp .args
.a:
  mov dword [opt_acc], 1
  jmp .args
.one:
  mov dword [opt_gw1], 1
  jmp .args
.two:
  mov dword [opt_vt], 1
  jmp .args
.M:
  mov dword [opt_mt], 1
  jmp .args
.x:
  mov dword [g_kfix_off], 1
  jmp .args
.d:
  mov dword [opt_nokeep], 1
  jmp .args
.y:
  mov dword [opt_exact], 1
  jmp .args
.b:
  mov dword [opt_vblank], 1
  jmp .args
.m:
  mov dword [g_cur_off], 1
  jmp .args
.o:
  or dword [opt_cow], 1
  jmp .args
.l:
  mov dword [opt_nowake], 1
  jmp .args
.J:
  mov dword [g_tcopy], 1                          ; texture copies skipped (gfx/i860jit.asm tc_hook:
  jmp .args                                       ; IRIX 6.2's only; opt-in, Ty 2026-11-27)
.long:                                            ; long options, every letter being taken:
  mov rcx, rbx                                    ; (--system, --num-cpus and the other three:
  call sys_opt                                    ; sys_select's, done; with its value apart,
  cmp eax, 1                                      ; the next token is skipped too)
  jb .long2
  ja .args
  call .next_token
  jmp .args
.long2:
  lea rcx, [rbx + 2]                              ;   --hle        venice HLE (the default)
  lea rdx, [s_lhle]                               ;   --jit        venice JIT for every image
  call .lsame                                     ;   --vk-inline  no Vulkan thread (not -2)
  je .hle                                         ;   --raw-mouse  captured, raw mouse motion and
  lea rcx, [rbx + 2]                              ;                the guest's cursor drawn here,
  lea rdx, [s_ljit]                               ;                not the host's cursor
  call .lsame                                     ; (rsi and r12 are .next_token's)
  je .jit
  lea rcx, [rbx + 2]
  lea rdx, [s_lraw]
  call .lsame
  je .raw
  lea rcx, [rbx + 2]
  lea rdx, [s_lnodisp]
  call .lsame
  je .nodisp
  lea rcx, [rbx + 2]
  lea rdx, [s_lmlog]
  call .lsame
  je .mlog
  lea rcx, [rbx + 2]
  lea rdx, [s_lvof]
  call .lsame
  je .vof
  lea rcx, [rbx + 2]
  lea rdx, [s_lsize]
  call .lsame
  je .size
  lea rcx, [rbx + 2]
  lea rdx, [s_lrms]
  call .lsame
  je .rms
  lea rcx, [rbx + 2]
  lea rdx, [s_lrmt]
  call .lsame
  je .rmt
  lea rcx, [rbx + 2]
  lea rdx, [s_lpipes]
  call .lsame
  je .pipes
  lea rcx, [rbx + 2]
  lea rdx, [s_llayout]
  call .lsame
  je .layout
  lea rcx, [rbx + 2]
  lea rdx, [s_lether]
  call .lsame
  je .ether
  lea rcx, [rbx + 2]
  lea rdx, [s_laso]
  call .lsame
  je .aso
  lea rcx, [rbx + 2]
  lea rdx, [s_lsound]
  call .lsame
  je .sound
  lea rcx, [rbx + 2]
  lea rdx, [s_lasoport]
  call .lsame
  je .asoport
  lea rcx, [rbx + 2]
  lea rdx, [s_lshare]
  call .lsame
  je .share
  lea rcx, [rbx + 2]
  lea rdx, [s_lsharero]
  call .lsame
  je .sharero
  lea rcx, [rbx + 2]
  lea rdx, [s_lmac]
  call .lsame
  je .mac
  lea rcx, [rbx + 2]
  lea rdx, [s_lone]
  call .lsame
  je .onethread
  lea rcx, [rbx + 2]
  lea rdx, [s_lhome]
  call .lsame
  je .home
  lea rcx, [rbx + 2]
  lea rdx, [s_le2prom]
  call .lsame
  je .e2prom
  lea rcx, [rbx + 2]
  lea rdx, [s_lregions]
  call .lsame
  je .regions
  lea rcx, [rbx + 2]
  lea rdx, [s_lvkin]
  call .lsame
  jne .usage
  and dword [opt_vt], 0
  jmp .args
.home:                                            ; --home FOLDER (page_start reads it)
  call .next_token
  test rax, rax
  jz .usage
  mov [g_home], rax
  mov dword [g_scr_home], 1
  jmp .args
.e2prom:                                          ; --e2prom FILE
  call .next_token
  test rax, rax
  jz .usage
  mov [opt_e2prom], rax
  jmp .args
.onethread:
  and dword [opt_mt], 0
  jmp .args
.regions:                                         ; --regions off|check: the JIT's second tier: none, or
  call .next_token                                ; the interpreter does again what each region has done
  test rax, rax                                   ; and the two are compared (r4k/r4kopt.asm ko_vfy: the
  jz .usage                                       ; first 4,096 runs of each, then one in 64), with the
  mov rbx, rax                                    ; CPUs on one thread
  mov rcx, rax
  lea rdx, [s_off]
  call .lsame
  je .no_regions
  mov rcx, rbx
  lea rdx, [s_check]
  call .lsame
  jne .usage
  mov dword [ko_vfy], 0x3f01
  jmp .onethread
.no_regions:
  xor eax, eax
  mov [ko_hot], eax
  jmp .args
.hle:
  mov dword [g_hle], 1
  jmp .args
.jit:
  and dword [g_hle], 0
  jmp .args
.raw:
  and dword [g_host_cursor], 0
  jmp .args
.share:                                           ; --share, --share-ro FOLDER: it is shared, or the
  xor ebx, ebx                                    ; run ends there
  jmp .share_f
.sharero:
  mov ebx, 1
.share_f:
  call .next_token
  test rax, rax
  jz .usage
  mov rcx, rax
  mov edx, ebx
  call share_opt
  jmp .args
.vof:                                             ; --vof FILE[,FILE]...: a pipe's each, pipe 0's
  call .next_token                                ; first, the last one the rest's too (one FILE:
  test rax, rax                                   ; every pipe's), read once the GE8 image is
  jz .usage                                       ; (pipe_conf)
  xor r10d, r10d                                  ; (the pipe)
.vof_n:
  cmp r10d, PIPES_MAX
  jae .usage
  lea rdx, [opt_vof]
  mov r11d, r10d
.vof_fill:                                        ; (this pipe's, and the rest's until they have
  mov [rdx + r11*8], rax                          ; their own)
  inc r11d
  cmp r11d, PIPES_MAX
  jb .vof_fill
  inc r10d
.vof_c:
  mov cl, [rax]
  inc rax
  test cl, cl
  jz .args
  cmp cl, ','
  jne .vof_c
  mov byte [rax - 1], 0
  jmp .vof_n
.size:                                            ; --size WxH[,WxH]...: the pipes' desktops, as
  call .next_token                                ; --vof's FILEs (one: every pipe's)
  test rax, rax
  jz .usage
  mov rcx, rax
  xor r10d, r10d                                  ; (the pipe)
.size_n:
  cmp r10d, PIPES_MAX
  jae .usage
  mov edx, 10
  call parse_num
  cmp rax, 0xffff
  ja .usage
  mov r11d, eax
  mov al, [rcx]
  or al, 0x20                                     ; (X too)
  cmp al, 'x'
  jne .usage
  inc rcx
  mov edx, 10
  call parse_num
  cmp rax, 0xffff
  ja .usage
  shl eax, 16
  or eax, r11d
  jz .usage
  lea rdx, [opt_size]
  call .each_pipe
  cmp byte [rcx], ','
  jne .size_end
  inc rcx
  jmp .size_n
.size_end:
  cmp byte [rcx], 0
  jne .usage
  jmp .args
.nodisp:                                          ; --no-display: a window never shown, no Vulkan
  mov dword [g_vk_none], 1
  jmp .args
.rms:                                             ; --rms N[,N]...: the pipes' RM counts, 1, 2
  call .next_token                                ; or 4, as --vof's FILEs (one N: every pipe's)
  test rax, rax
  jz .usage
  mov rcx, rax
  xor r10d, r10d                                  ; (the pipe)
.rms_n:
  cmp r10d, PIPES_MAX
  jae .usage
  mov edx, 10
  call parse_num
  call .rm_count
  jne .usage
  lea rdx, [opt_rms]
  call .each_pipe
  cmp byte [rcx], ','
  jne .rms_end
  inc rcx
  jmp .rms_n
.rms_end:
  cmp byte [rcx], 0
  jne .usage
  jmp .args
.rmt:                                             ; --rmtype T[,T]...: the pipes' RM types, 4 or
  call .next_token                                ; 5, as --vof's FILEs (one T: every pipe's)
  test rax, rax
  jz .usage
  mov rcx, rax
  xor r10d, r10d                                  ; (the pipe)
.rmt_n:
  cmp r10d, PIPES_MAX
  jae .usage
  mov edx, 10
  call parse_num
  call .rm_type
  jne .usage
  lea rdx, [opt_rmt]
  call .each_pipe
  cmp byte [rcx], ','
  jne .rmt_end
  inc rcx
  jmp .rmt_n
.rmt_end:
  cmp byte [rcx], 0
  jne .usage
  jmp .args
.each_pipe:                                       ; eax into the u32s at rdx from pipe r10d on
  mov r11d, r10d                                  ; (the rest's until they have their own), and
.each_fill:                                       ; r10d the next pipe
  mov [rdx + r11*4], eax
  inc r11d
  cmp r11d, PIPES_MAX
  jb .each_fill
  inc r10d
  ret
.rm_type:                                         ; ZF = rax is an RM type: 4 or 5
  cmp rax, 4
  je .lret
  cmp rax, 5
  ret
.rm_count:                                        ; ZF = rax is a RealityEngine's RM count
  cmp rax, 1
  je .lret
  cmp rax, 2
  je .lret
  cmp rax, 4
  ret
.pipes:                                           ; --pipes N: 1 to 3 RealityEngine pipes
  call .next_token
  test rax, rax
  jz .usage
  mov rcx, rax
  mov edx, 10
  call parse_num
  lea ecx, [rax - 1]
  cmp ecx, PIPES_MAX
  jae .usage
  mov [opt_pipes], eax
  cmp eax, 1
  jbe .args
  cmp dword [g_family], FAMILY_IP19               ; (the Onyx's interrupts are vectors on the Ebus:
  jae .args                                       ; any count; its third pipe on a second IO4)
  cmp eax, 2
  ja .pipes3
  cmp dword [g_ncpus], PIPES_CPUS
  ja .pipes_cpus
  jmp .args
.layout:                                          ; --layout WORD,...: where the displays are
  call .next_token
  test rax, rax
  jz .usage
  mov rcx, rax
  call scr_layout
  test eax, eax
  jz .usage
  jmp .args
.ether:                                           ; --ether ADAPTER: the LANCE's wire (main
  call .next_token                                ; attaches it: lance_attach)
  test rax, rax
  jz .usage
  mov [opt_ether], rax
  jmp .args
.aso:                                             ; --aso: in the lower of the IO4's mezzanine
  cmp dword [g_family], FAMILY_IP19               ; places, its adapter 5 (sys/io4.asm)
  jb .aso_only
  mov dword [g_aso], 5
  jmp .args
.sound:                                           ; --sound WHERE (main opens it: snd_open)
  call .next_token
  test rax, rax
  jz .usage
  mov [opt_sound], rax
  jmp .args
.asoport:                                         ; --aso-port N,WHERE
  call .next_token
  test rax, rax
  jz .usage
  mov rbx, rax
  mov rcx, rax
  call ser_open
  test eax, eax
  jnz .args
  LOG "b2r: --aso-port: not a port from 72 to 77, or it can't be opened: ", STR rbx, NL, FLUSH
  mov ecx, 2
  call ExitProcess
.mac:                                             ; --mac XX:XX:XX:XX:XX:XX (or with '-'): six
  call .next_token                                ; bytes of 1 or 2 hex digits
  test rax, rax
  jz .usage
  mov rcx, rax
  xor edi, edi
.mac_b:
  mov rbx, rcx                                    ; (this byte's start)
  mov edx, 16
  call parse_num
  cmp rcx, rbx
  je .usage                                       ; no digits
  lea r8, [rbx + 2]
  cmp rcx, r8
  ja .usage                                       ; more than 2
  lea r8, [opt_mac]
  mov [r8 + rdi], al
  inc edi
  cmp edi, 6
  je .mac_end
  mov al, [rcx]
  cmp al, ':'
  je .mac_sep
  cmp al, '-'
  jne .usage
.mac_sep:
  inc rcx
  jmp .mac_b
.mac_end:
  cmp byte [rcx], 0
  jne .usage
  mov dword [opt_mac_set], 1
  jmp .args
.mlog:                                            ; --mouse-log FILE: the records' room (32 MiB:
  call .next_token                                ; MLOG_CAP of 32 bytes), the TSC and QPC now
  test rax, rax
  jz .usage
  mov [opt_mlog], rax
  MEM_GET MLOG_CAP * 32, 0, "mouse log"
  mov [g_mlog], rax
  mov qword [g_mlog_cap], MLOG_CAP
  rdtsc
  shl rdx, 32
  or rax, rdx
  mov [mlog_tsc0], rax
  lea rcx, [mlog_qpc0]
  call QueryPerformanceCounter
  jmp .args
.lsame:                                           ; ZF = the strings at rcx and rdx are the same
  mov al, [rcx]                                   ; (clobbers al, rcx, rdx)
  cmp al, [rdx]
  jne .lret
  inc rcx
  inc rdx
  test al, al
  jnz .lsame
.lret:
  ret
.X:
  mov rcx, rbx
  mov edx, 16
  call parse_num
  mov [opt_xepc], eax
  jmp .args
.A:
  mov rcx, rbx
  mov edx, 10
  call parse_num
  imul rax, rax, 1000000
  mov [opt_arm], rax
  jmp .args
.C:
  mov rcx, rbx
  mov edx, 10
  call parse_num
  inc eax
  mov [opt_bcpu], eax
  jmp .args
.B:
  mov rcx, rbx
  mov edx, 16
  call parse_num
  mov [opt_break], eax
  jmp .args
.w:
  mov rcx, rbx
  mov edx, 16
  call parse_num
  and eax, ~3
  mov [g_watch], eax
  jmp .args
.t:
  or dword [g_trace], TRACE_DEV | TRACE_SBCC
  jmp .args
.v:
  or dword [g_trace], TRACE_LED
  jmp .args
.q:
  and dword [g_trace], ~TRACE_UNKNOWN
  jmp .args
.I:
  mov dword [g_idle_off], 1
  jmp .args
.S:
  or dword [g_trace], TRACE_SCSI
  jmp .args
.U:
  or dword [g_trace], TRACE_DUART
  jmp .args
.R:                                               ; -r (-R is .cdrom)
  mov dword [opt_regs], 1
  jmp .args
.p:
  mov [opt_prom], rbx
  jmp .args
.i:
  mov [opt_ioprom], rbx
  jmp .args
.c:
  mov rcx, rbx
  mov edx, 10
  call parse_num
  imul rax, rax, 1000000
  mov [opt_cycles], rax
  jmp .args
.P:
  mov rcx, rbx
  mov edx, 10
  call parse_num
  imul rax, rax, 1000000
  mov [opt_sample], rax
  mov [next_sample], rax
  jmp .args
.s:
  mov rcx, rbx
  mov edx, 16
  call parse_num
  mov [g_switch], eax
  mov [g_sc_switches], eax                        ; (the Onyx's: the system controller's)
  jmp .args
.usage:
  mov eax, 1
  jmp .ret
.pipes_cpus:
  mov eax, 2
  jmp .ret
.pipes3:
  mov eax, 4
  jmp .ret
.aso_only:
  mov eax, 5
  jmp .ret
.nocow:
  mov eax, 3
  jmp .ret
.ok:
  cmp dword [opt_cow], 1                          ; -o, and no disk for it: one before it would be
  je .nocow                                       ; written in place
  cmp dword [g_aso], 0                            ; --sound, --aso-port: without the board they are
  jge .ok_aso                                     ; for
  xor eax, eax
%assign i 0
%rep 6
  or eax, [asoser_plug + i*4]
  %assign i i+1
%endrep
  or rax, [opt_sound]
  jnz .aso_only
.ok_aso:
  cmp dword [g_hle], 0                            ; -j, -k and -K study the JIT (the GEs'
  je .ok1                                         ; translations, a capture of its state): no HLE
  mov rax, [opt_gedump]
  or rax, [opt_gecount]
  or rax, [opt_kpfx]
  jz .ok1
  and dword [g_hle], 0
  LOG "b2r: -j, -k or -K: venice JIT for every image (--jit)", NL
.ok1:
  cmp dword [opt_acc], 0                          ; -a: the accurate core throughout, and the
  je .ok_f                                        ; pipe on the CPUs' thread unless -H was given
  and dword [opt_fast], 0
  cmp dword [opt_hthread], 2
  je .ok_f
  and dword [opt_hthread], 0
.ok_f:
  ; -f: the pipe on the CPUs' thread too, unless -H was given (-M gives it its thread again).
  ; On cycle time the pipe then runs at the guest's own stores, a run repeats, and the host's
  ; scheduler stays out of guest time (docs/timing.md, R3; since 2026-12-13).  With -H given the
  ; idle CPUs don't skip past its work in flight (skip_hold).
  cmp dword [opt_free], 0
  je .ok2
  cmp dword [opt_hthread], 2
  je .ok2
  and dword [opt_hthread], 0
.ok2:
  xor eax, eax
.ret:
  BACK 40, rbx, rsi, rdi, r12
; rax = the next token (0 at the end); rsi = cursor, r12 = end
.next_token:
.skip:
  cmp rsi, r12
  jae .none
  cmp byte [rsi], 0
  jne .tok
  inc rsi
  jmp .skip
.tok:
  mov rax, rsi
.over:
  cmp byte [rsi], 0
  je .tend
  inc rsi
  jmp .over
.tend:
  ret
.none:
  xor eax, eax
  ret

; ── the console ─────────────────────────────────────────────────────────────────────────────────

; con_there(): a console for a machine that would have none, nor anything else to say its lines to: one started
; by a double click on a shortcut, say.  (Windows makes none by itself: host/b2r.manifest)
con_there:
  sub rsp, 40
  mov ecx, -11                                    ; STD_OUTPUT_HANDLE
  call GetStdHandle
  inc rax                                         ; (none: 0, or -1)
  cmp rax, 1
  ja .out
  call AllocConsole
.out:
  add rsp, 40
  ret

; BOOL ctrl_handler(DWORD): Ctrl-C / Ctrl-Break stop the run (on the console's own thread)
ctrl_handler:
  mov dword [g_quit], 1
  mov eax, 1
  ret

; input_init(): note what kind of file stdin is (poll_input reads each its own way), put a console
; into raw keys, and catch Ctrl-C
input_init:
  sub rsp, 56
  mov dword [in_pending], -1
  mov ecx, -10                                    ; STD_INPUT_HANDLE
  call GetStdHandle
  mov [hin], rax
  mov rcx, rax
  call GetFileType
  mov [in_type], eax
  cmp eax, 2                                      ; FILE_TYPE_CHAR: a console?
  jne .done
  mov rcx, [hin]
  lea rdx, [rsp + 40]
  call GetConsoleMode
  test eax, eax
  jz .notcon
  mov rcx, [hin]
  mov edx, 1                                      ; ENABLE_PROCESSED_INPUT only: raw keys, ^C
  call SetConsoleMode
  jmp .done
.notcon:
  mov dword [in_type], 1                          ; a character device that isn't a console
.done:
  lea rcx, [ctrl_handler]
  mov edx, 1
  call SetConsoleCtrlHandler
  add rsp, 56
  ret

; gfx_tick(): the RealityEngine window: its messages (closing it ends the run), and a present
; of the frame buffer: at once when the guest has swapped since the last one (an IMP write
; that flips a BUFFER bit, raster.asm g_swaps), unless a swap's present went out under 1 /
; gfx_swap_rate s ago (3/4 of a refresh); else, when something was drawn (X's drawing,
; single-buffered programs) or IRIX's cursor has moved (sys/irixcur.asm), once a refresh
; (1 / gfx_rate s) has passed since any present (gfx_rates).  Also once a refresh, with nothing new,
; while the host's mouse moves with the window in front (its raw input, g_vk_hmove, which Windows
; sends only then) and a quarter of a second after: the monitor refreshes when the window presents
; (Ty's test, 2026-11-29: with IRIX idle after Ctrl+Alt, Windows' cursor moved at 60 or 120 Hz,
; smoothly with a demo running; the same with windowed G-SYNC off, so G-SYNC by another path or
; Windows' dynamic refresh rate, not known which), and Windows' cursor moves only when it does.  Not more often: with the window in
; front, the swapchain may be one that shows every present for a refresh, in turn, mailbox
; or not (2026-11-13: presents held to about one a refresh, the acquire waiting; vk.asm
; win_show), so presents faster than the monitor only queue up, each a refresh later on the
; screen.  A swap's limit, 3/4 of a refresh, only matters for a program swapping about every
; refresh (-b): a present held back waits for the pipe thread's next look (up to half a refresh,
; g_pipe_wait), and then the next swap is held back too, so its presents settle about half a
; refresh after its swaps, one a refresh, evenly (run nb1v, 2026-11-13: 2.1 ms from swap to
; present at 240 Hz, 95.4% of frames one refresh each).  With a quarter of a refresh instead
; (nb3v) every swap went out at once, but its back-buffer drawing got presents of its own just
; before them, 353 presents a second for 240 frames, 90.6% even; with a swapchain that shows
; every present in turn, each of those puts the frame after it a refresh later.  At 60 Hz the
; limit never holds a swap (nb2v).  A fixed 1/60 s for drawing won't do: once a guest frame the host loop
; is in the GEs for 10-17 ms, so ideas' presents came 14-18 or 22-34 ms apart, out of step with
; its swaps, half of them a frame skipped (vk_finish's pacing statistics, runs 38 and 39: the
; stutter Ty saw); and on a monitor faster than 60 Hz X's drawing and the cursor waited for it.
; Only a swap's present holds the next swap back: when any present did, a present of
; ideas drawing its back buffer (nothing new on the screen, 23 a second) held 39% of its swaps
; back, up to 8 ms (2026-11-12, docs/re-renderer.md "Pacing").  A
; screenshot message (WM_APP + n, tools/drive.py's "shot n") writes the screen as -W's file
; name with _nnn before the extension; a capture request (WM_APP + 1000 + code) goes to capreq.
; Both here because this is a safe point: between the GEs' blocks and the raster stage's words.
; With -H (docs/re-threads.md) that is the pipe thread between batches: gfx_tick keeps only the
; window's close, and the pipe thread runs gfx_frame, the rest, holding the pipe lock.  Each pipe
; presents, and takes its screenshots and captures, by itself; a window that shows both pipes'
; displays has rules of its own for when it is presented (gfx/screen.asm: scr_gate, scr_due).
gfx_tick:
  cmp dword [gfx_on], 0
  je .out
  sub rsp, 40
  call scr_pump
  test eax, eax
  jz .open
  mov dword [g_quit], 1
.open:
  EACH_PIPE .frame
  add rsp, 40
.out:
  ret
.frame:                                           ; (EACH_PIPE) the pipe's frame, unless its own
  cmp dword [g_pipe_threaded], 0                  ; thread runs it
  jne .out

; gfx_frame(): gfx_tick's present, screenshots and capture requests for one pipe (the CPUs' thread,
; or with -H the pipe thread's g_pipe_frame)
gfx_frame:
  sub rsp, 40
  call vk_tick_note                               ; (vk_finish's pacing statistics)
  mov eax, [g_vk_shot]
  test eax, eax
  jz .noshot
  and dword [g_vk_shot], 0
  call shot
.noshot:
  cmp dword [g_home_pic], 0                       ; (the interface's library is to show it)
  je .nohome
  call page_picture
.nohome:
  mov eax, [g_vk_cap]
  test eax, eax
  jz .nocapreq
  and dword [g_vk_cap], 0
  call capreq
.nocapreq:
  call irixcur_tick                               ; IRIX's cursor where the kernel has it now
  mov eax, [g_swaps]                              ; (sys/irixcur.asm; a move sets g_vk_dirty)
  cmp eax, [gfx_swaps]
  jne .swapped
  cmp dword [g_draw_n], 0
  jne .changed
  cmp dword [g_vk_dirty], 0
  jne .changed
  mov eax, [g_vk_hmove]                           ; nothing new: the host's mouse moving with the
  cmp eax, [gfx_hm_seen]                          ; window in front keeps a present a refresh
  jne .hmoved                                     ; (gfx_tick's header)
  cmp dword [gfx_hm_on], 0
  je .done
  lea rcx, [rsp + 32]
  call QueryPerformanceCounter
  mov rax, [rsp + 32]
  cmp rax, [gfx_hm_until]
  jb .due
  and dword [gfx_hm_on], 0                        ; (still a quarter of a second: no more)
  jmp .done
.hmoved:
  mov [gfx_hm_seen], eax
  mov dword [gfx_hm_on], 1
  lea rcx, [rsp + 32]
  call QueryPerformanceCounter
  mov rax, [qpc_freq]
  shr rax, 2
  add rax, [rsp + 32]
  mov [gfx_hm_until], rax
  jmp .due
.changed:
  lea rcx, [rsp + 32]
  call QueryPerformanceCounter
.due:
  mov rax, [rsp + 32]
  sub rax, [gfx_last]
  imul rax, [gfx_rate]
  cmp rax, [qpc_freq]
  jb .done
  mov ecx, SHOW_NEW
  jmp .present
.swapped:                                         ; a new guest frame: now, unless the last
  lea rcx, [rsp + 32]                             ; swap's present was under 1 / gfx_swap_rate s ago
  call QueryPerformanceCounter
  mov rax, [rsp + 32]
  sub rax, [gfx_last_swap]
  imul rax, [gfx_swap_rate]
  cmp rax, [qpc_freq]
  jb .done
  mov rax, [rsp + 32]
  mov [gfx_last_swap], rax
  mov ecx, SHOW_NEW | SHOW_SWAP
.present:
  mov rax, [rsp + 32]
  mov [gfx_last], rax
  mov eax, [g_swaps]
  mov [gfx_swaps], eax
  call vk_present
.done:
  call scr_due                                    ; a window of two displays, its present due
  add rsp, 40
.out:
  ret

; gfx_rates(): (once the window is up) the Windows desktop's refresh rate, the monitor the window
; is on (scr_refresh; 60 when Windows doesn't say), at most GFX_HZ_MAX, sets:
;   - gfx_rate, other drawing's presents a second at most (gfx_frame): the refresh, mailbox or
;     FIFO.  It was twice the refresh with mailbox, where a present replaces one the monitor
;     hasn't shown yet; but with the window in front it may show every present for a
;     refresh, in turn (gfx_tick), so the second one only queued up;
;   - gfx_swap_rate, swaps' presents a second at most: 4/3 of the refresh (gfx_tick has why);
;   - g_pipe_wait, how often the pipe thread looks while its ring is empty (gfx/pipe.asm): half a
;     refresh, at most 4 ms, so the cursor and X's drawing, which don't come through the ring,
;     are presented within half a refresh;
;   - the rate a window of two displays is presented at (scr_rate);
;   - with -b, each pipe's video format at that rate: the guest's vertical retrace, and what IRIX
;     reads in the DG2 EEPROM as it starts (sys/mpg.asm mpg_vsync_hz).
GFX_HZ_MAX equ 250
gfx_rates:
  sub rsp, 40
  call scr_refresh
  cmp eax, 2
  jae .said
  mov eax, 60                                     ; (0 or 1: Windows doesn't say)
.said:
  cmp eax, GFX_HZ_MAX
  jbe .capped
  mov eax, GFX_HZ_MAX
.capped:
  mov [gfx_hz], eax
  mov [gfx_rate], rax
  mov ecx, eax
  call scr_rate
  mov eax, [gfx_hz]
  shl eax, 2                                      ; 4/3 of it for swaps
  xor edx, edx
  mov ecx, 3
  div ecx
  mov [gfx_swap_rate], rax
  mov eax, 10000000 / 2                           ; half a refresh, in 100 ns units
  xor edx, edx
  div dword [gfx_hz]
  cmp eax, 40000
  jbe .wait
  mov eax, 40000
.wait:
  mov [g_pipe_wait], eax
  LOG "b2r: the desktop refreshes at ", DEC dword [gfx_hz], \
      " Hz: a swap presented at once (at most ", DEC qword [gfx_swap_rate], \
      " a second), other drawing at most once a refresh"
  cmp dword [opt_vblank], 0
  je .logged
  LOG "; -b: the vertical retrace at that rate, which IRIX is told"
  EACH_PIPE .retrace
.logged:
  call log_nl
  add rsp, 40
  ret
.retrace:                                         ; (EACH_PIPE) -b
  mov ecx, [gfx_hz]
  jmp mpg_vsync_hz

; dev_update(): g_dev_host's device clock (sys/sys.inc) up to the host's time.  At most DEV_STEP at a time:
; when the host has stalled (a GE's translation, the host scheduling something else) the clock catches
; up over a few rounds instead of at once.  In one jump several of a timer's periods would be one
; interrupt, and IRIX, which counts them, would lose that time for good; so each gets its rounds for the CPUs
; to take it.  IRIX's timer 0 period is 10 ms (startrtclock_8254: 3686400 / 1024 / 36), DEV_STEP * 5, at
; a step every DEV_CYCLES of CPU 0 (or every round, if a quantum is longer): 40,000 cycles of each CPU.
; With the CPUs on threads a round is the system thread's pass, and with a disk at work those are 3 us
; apart (SYS_GAP): five steps, a whole period, in less time than an idle CPU 0 takes to wake for the
; first one's interrupt (found by a review, 2026-12-19).  So there (dev_gap, set at .mt_go) the steps of
; a catch-up are a quarter of a ms apart at least, a period in over a ms.
;   Behind by more than DEV_LATE seconds, the PC has slept.  Made up, an hour of it was a minute or more in
; which IRIX's clock, its keys' repeats and every animation went up to 45 times too fast, and an Onyx's CPUs
; missed their clock interrupts.  So the device clock goes on from where it was (t0), and IRIX's time of day
; stays behind by as much.
;   The guest's read of the Onyx's bus clock calls it too (sys/ip19.asm local_read), on any CPU's thread
; with -M: holding the device lock, as the system thread does.  Clobbers the volatile registers.
DEV_CYCLES equ 8000
DEV_LATE equ 60
DEV_GAP_SHIFT equ 12                              ; dev_gap = the host counter's ticks a second >> this
; (DEV_STEP: dev_step, g_cpu_hz / 500, host_clock below)
dev_update:
  sub rsp, 56
  lea rcx, [rsp + 40]
  call QueryPerformanceCounter
  mov rax, [rsp + 40]
  sub rax, [t0]
  mov ecx, [g_cpu_hz]
  mul rcx
  div qword [qpc_freq]
  sub rax, [g_dev_now]
  jbe .out
  mov rdx, [dev_step]
  cmp rax, rdx
  jbe .move
  mov ecx, [g_cpu_hz]
  imul r8, rcx, DEV_LATE
  cmp rax, r8
  ja .slept
  mov rax, rdx
  mov rcx, [rsp + 40]
  cmp rcx, [dev_next]
  jb .out
  add rcx, [dev_gap]
  mov [dev_next], rcx
.move:
  add [g_dev_now], rax
.out:
  add rsp, 56
  ret
.slept:
  mul qword [qpc_freq]                            ; (the host counter's ticks)
  div rcx
  add [t0], rax
  jmp .out

; u64 dev_now(): the device clock as dev_update would make it now, which it stays short of: for a CPU's
; thread, which doesn't hold the device lock (sys/ip19.asm "The CC's own registers").  All ones if it
; is more than a step behind: then only dev_update can say.  Clobbers the volatile registers.
dev_now:
  sub rsp, 56
  lea rcx, [rsp + 40]
  call QueryPerformanceCounter
  mov rax, [rsp + 40]
  sub rax, [t0]
  mov ecx, [g_cpu_hz]
  mul rcx
  div qword [qpc_freq]
  mov rcx, [g_dev_now]
  cmp rax, rcx                                    ; (it has gone past this since)
  cmovb rax, rcx
  mov rdx, rax
  sub rdx, rcx
  mov rcx, -1
  cmp rdx, [dev_step]
  cmova rax, rcx
  add rsp, 56
  ret

; u32 host_iotimer(): the IO3's counter on host time (sys/ioboard.asm IOTIMER): IOTIMER_HZ steps a second
; of the host's clock since the run started, mod 2^32.  Not of the device clock, which dev_update moves a
; step at a time when it is behind: with the CPUs on threads one that came to the lock for it could read
; less than another just had without.  For any thread.  Clobbers the volatile registers.
host_iotimer:
  sub rsp, 56
  lea rcx, [rsp + 40]
  call QueryPerformanceCounter
  mov rax, [rsp + 40]
  sub rax, [t0]
  mov ecx, IOTIMER_HZ
  mul rcx
  div qword [qpc_freq]
  add rsp, 56
  ret

; u64 sys_until(u32 most ecx): how long -M's system thread waits for its next pass, in 100 ns units:
; most (SYS_WAIT, or SYS_NAP while every CPU is idle, 1 ms), or on host time until the next vertical
; retrace if that is due sooner: the programs that wait for it have it on time, as with one thread
; (dev_wait), and each frame its whole time.  So has what the Onyx's IO4 has due (sys_due): a clock
; chip's interrupt every 0.98 ms drives IRIX's sound driver, and naps of 1 ms, which Windows makes 1.5
; to 2, were too long for it: it came to its ring after the samples in it had been played, and a sound
; took twice its time, each part of it twice (2026-12-20).  (An 8254's or Compare's interrupt may be
; late by the whole wait: nobody waits for those to the ms.)  0: due already.
sys_until:
  push rbx
  sub rsp, 48
  mov ebx, ecx
  cmp dword [g_dev_host], 0
  je .most
  call retrace_due
  cmp rax, [sys_due]
  cmova rax, [sys_due]
  cmp rax, -1
  je .most
  mov [rsp + 32], rax
  lea rcx, [rsp + 40]
  call QueryPerformanceCounter
  mov rax, [rsp + 40]                             ; the device clock now, as dev_update has it
  sub rax, [t0]
  mov ecx, [g_cpu_hz]
  mul rcx
  div qword [qpc_freq]
  mov rcx, [rsp + 32]
  sub rcx, rax
  jbe .now
  cmp rcx, [poll_ticks]                           ; (a ms in cycles)
  jae .most
  imul rax, rcx, 10000000
  xor edx, edx
  mov ecx, [g_cpu_hz]
  div rcx
  cmp rax, rbx
  cmova rax, rbx
  jmp .out
.now:
  xor eax, eax
  jmp .out
.most:
  mov eax, ebx
.out:
  BACK 48, rbx

; host_clock(): the host's steps in the run's cycles a second (g_cpu_hz, sys/machine.asm), which
; were constants when each board had its own executable: dev_step (DEV_STEP, 2 ms) and pace_slack
; (PACE_SLACK, 2 ms), poll_ticks (POLL_TICKS, 1 ms), dev_wait_cyc (DEV_WAIT's 0.5 ms); and how long the
; CPUs run at a time (QUANTUM).  main, once the machine is chosen.  Clobbers rax, rcx, rdx.
host_clock:
  mov eax, [g_cpu_hz]
  xor edx, edx
  mov ecx, 500
  div ecx
  mov [dev_step], rax
  mov [pace_slack], rax
  mov eax, [g_cpu_hz]
  xor edx, edx
  mov ecx, 1000
  div ecx
  mov [poll_ticks], rax
  mov eax, [g_cpu_hz]                             ; (DEV_WAIT * hz / 10^7, as the constant was)
  imul rax, rax, DEV_WAIT
  xor edx, edx
  mov ecx, 10000000
  div rcx
  mov [dev_wait_cyc], rax
  mov eax, [opt_quantum]                          ; (-Q: both)
  test eax, eax
  jnz .quantum
  mov eax, [g_cpu_hz]
  xor edx, edx
  mov ecx, 1000000 / QUANTUM_US
  div ecx
  mov ecx, QUANTUM
  cmp eax, ecx
  cmovb eax, ecx
  cmp dword [g_ncpus], 1
  cmove ecx, eax
  mov [opt_quantum], ecx
.quantum:
  mov [mt_quantum], eax
  ret

; dev_due(): the device step's looks, on either clock (docs/timing.md, R1), from the run loop every
; round and from -M's system thread every pass: each pipe's vertical retrace when it is due
; (sys/mpg.asm mpg_vsync), and a poll of the mouse and of the keyboard every POLL_TICKS of the
; device clock, a ms.  The next poll is due a ms after the one that was due, so that the polls
; keep their phase however late a look comes, unless a host stall has passed that too: then a ms
; after now, never a burst (the retrace's rule, mpg_vsync).  The mouse counts its waits in polls
; (sys/mouse.asm), which so are milliseconds in every mode.  With the polls, a look whether the boot
; PROM runs: then no operating system does any more (os_up).  Clobbers the volatile registers.
; (POLL_TICKS: poll_ticks, g_cpu_hz / 1000, host_clock)
dev_due:
  sub rsp, 40
  EACH_PIPE mpg_vsync
  mov rax, [g_node]
  DEVCLOCK rax
  mov rdx, [next_poll]
  cmp rax, rdx
  jb .out
  add rdx, [poll_ticks]
  cmp rdx, rax
  ja .next
  mov rdx, rax
  add rdx, [poll_ticks]
.next:
  mov [next_poll], rdx
  call prom_runs
  mov [rsp + 32], eax
  test eax, eax
  jz .mouse
  mov rcx, [g_node]
  call pit_prom
.mouse:
  mov ecx, [rsp + 32]
  call mouse_poll                                 ; the window's mouse -> DUART0 B
  call kbd_poll                                   ; and its keys -> DUART0 A
.out:
  add rsp, 40
  ret

; prom_runs() -> eax = 1 while a boot PROM runs, else 0.  On the Onyx until an operating system's
; clock has run since the reset (sys/ip19.asm ip19_os: the IO4's PROM clears Status.BEV itself, for
; exception vectors of its own); on the other boards while CPU 0's Status.BEV is set, which a
; reset sets and their PROMs keep, and what they load clears (sash, IRIX, the 4D/480's monitor).
; Any thread.  Clobbers rcx.
prom_runs:
  cmp dword [g_family], FAMILY_IP19
  jae .ip19
  mov rax, [g_node]
  mov rax, [rax + node_t.cpu]
  cmp dword [g_family], FAMILY_IP17
  je .ip17
  mov eax, [rax + r3k_t.cop0 + 4*R3K_C0_STATUS]
  jmp .bev
.ip17:
  mov eax, [rax + r4k_t.cp0 + 8*R4K_C0_STATUS]
.bev:
%if R3K_STATUS_BEV != 1 << 22 || R4K_SR_BEV != 1 << 22
  %error "prom_runs: Status.BEV"
%endif
  shr eax, 22
  and eax, 1
  ret
.ip19:
  call ip19_os
  xor eax, 1
  ret

; os_up() -> eax = 1 while an operating system is up, else 0: from the first tick of its clock, which
; puts CPU 0's 8254 on host time (sys/i8254.asm "The two times"; on the Onyx sys/ip19.asm clock_look
; says so there), until the boot PROM runs again (dev_due, ip19_reset).  So also when it has crashed,
; and not while sash loads it.  With the devices on cycle time (-f) always 0.  Any thread, any time
os_up:
  mov rax, [g_node]
  test rax, rax
  jz .ret                                         ; (no machine yet)
  mov eax, [rax + node_t.pit + pit_t.host]
.ret:
  ret

; dev_start(): the device clock goes to host time from here (t0), unless -f: with the window, and
; with --ether, whose network keeps real time.  On cycle time a headless guest's clock ran 6 times
; the host's, so IRIX's DHCP client gave up on a new address before the router offered it
; (docs/ioboard.md "DHCP"; Decision (Ty, 2026-12-14)).  And with sound on an output of the host's
; (--sound), which plays in real time.
dev_start:
  cmp dword [opt_free], 0
  jne .ret
  cmp dword [gfx_on], 0
  jne .host
  cmp dword [opt_mt], 0                           ; -M on the Onyx: its CPUs' threads keep
  je .nomt                                        ; together on the host's time (sys/ip19.asm
  cmp dword [g_family], FAMILY_IP19               ; "Threads")
  jae .host
.nomt:
%if BOARD_LANCE
  cmp dword [g_net_on], 0                         ; --ether (host/net.asm net_open)
  jne .host
%endif
  cmp dword [g_snd_out], 0                        ; --sound
  jne .host
  jmp .ret
.host:
  sub rsp, 40
  mov dword [g_dev_host], 1
  xor ecx, ecx
  xor edx, edx
  mov r8d, 2                                      ; CREATE_WAITABLE_TIMER_HIGH_RESOLUTION: Sleep(1)
  mov r9d, 0x1f0003                               ; can be 15 ms; TIMER_ALL_ACCESS
  call CreateWaitableTimerExW
  mov [dev_timer], rax
  xor ecx, ecx
  xor edx, edx
  xor r8d, r8d
  xor r9d, r9d
  call CreateEventA
  mov [nap_ev], rax
  call wake_start
  add rsp, 40
.ret:
  ret

; wake_start(): the waker, unless -l: a thread that does nothing but sleep on a high-resolution
; waitable timer, armed WAKE_US ahead each time.  dev_start calls it, so only on host time.
;
; Why: on host time the emulator's threads spend most of a frame waiting (dev_wait's naps, the
; pipe's idle_wait, the GE workers' and the Vulkan thread's events, the presents), and on this
; host those waits ended late.  With the waker the IP17's desktop at 240 Hz (-b) made 7-22% more
; frames a second (skyfly 187 -> 228, atlantis 59 -> 68, perfly 91 -> 97, the three at once
; 315 -> 325) and at 60 Hz the three at once 168 -> 173, with the same CPU time a frame; single
; programs at 60 Hz, already at the retrace, didn't change (2026-11-25, docs/ip17.md "The
; waker as the default").  The same thread in another process did as well, from either CCD, so it isn't a
; matter of keeping our own cores awake.  A 0.5 ms timer resolution for the process
; (NtSetTimerResolution) gave only part of it.  How the waits end late is a GUESS: wake-ups
; held to the next timer interrupt, some of them outside this process (the presents, through
; Windows' compositor), which only more frequent timer interrupts reach.
;
; Asking 250 us gives a wake-up about every 0.5 ms (1,900-2,000 a second, measured: GUESS, the
; finest the host's timer interrupt goes).  The thread costs about 0.3% of a core (measured on
; the idle desktop, 2026-11-26), but the host's timer interrupts stay that frequent while the
; emulator runs: -l when that matters more.  The 4D/480's 3D load neither gained nor lost
; (docs/perf-ledger.md section 13: at 240 Hz its CPU thread hardly waits).
WAKE_US equ 250
wake_start:
  cmp dword [opt_nowake], 0
  jne .ret
  sub rsp, 56
  xor ecx, ecx
  xor edx, edx
  mov r8d, 2                                      ; CREATE_WAITABLE_TIMER_HIGH_RESOLUTION
  mov r9d, 0x1f0003                               ; TIMER_ALL_ACCESS
  call CreateWaitableTimerExW
  test rax, rax
  jz .out                                         ; (no high-resolution timers: no waker)
  mov [wake_timer], rax
  xor ecx, ecx
  xor edx, edx
  lea r8, [wake_thread]
  xor r9d, r9d
  mov qword [rsp + 32], 0
  mov qword [rsp + 40], 0
  call CreateThread
  test rax, rax
  jz .out
  mov rcx, rax                                    ; (the thread runs on without its handle)
  call CloseHandle
  mov ecx, WAKE_US
  LOG "b2r: the waker: a thread waking every ", DEC ecx, \
      " us on a high-resolution timer (-l: none)", NL
.out:
  add rsp, 56
.ret:
  ret

; wake_thread: the waker.  SetWaitableTimer's period is whole milliseconds, so the timer is armed
; again for each wake-up (a relative due time: negative, in 100 ns units).  The wait's 100 ms is
; only a bound.  It never returns: the process's exit ends it.  While wake_pause is set it only
; sleeps: with the CPUs on threads the system thread (.mt_go, .mt19_go) waits on a timer of its own
; as often, so the host's timer interrupts are as frequent without it, and the waker's wake-ups
; would be 0.5% of a core of their own (an idle 24-CPU Onyx, 2026-12-17).
wake_thread:
  sub rsp, 56
  mov qword [rsp + 48], -WAKE_US * 10
.loop:
  cmp dword [wake_pause], 0
  je .arm
  mov ecx, 50                                     ; (ms)
  call Sleep
  jmp .loop
.arm:
  mov rcx, [wake_timer]
  lea rdx, [rsp + 48]
  xor r8d, r8d
  xor r9d, r9d
  mov qword [rsp + 32], 0
  mov dword [rsp + 40], 0
  call SetWaitableTimer
  mov rcx, [wake_timer]
  mov edx, 100
  call WaitForSingleObject
  jmp .loop

; dev_wait(): on host time, CPUs that are only waiting have nothing to do until the devices' time has moved
; on, and spinning would only heat the host.  So every DEV_QUIET device steps (32,000 cycles of CPU 0), if
; no CPU has worked since the last look, wait DEV_WAIT 100 ns units.  g_idle_active says whether one has:
;   - on the R3000 boards' accurate core sys/idle.asm's idle_after: a quantum that wrote something or took
;     an exception;
;   - on their fast core sys/fxidle.asm's fxi_after, which can't see its stores: every quantum that ran;
;   - on the IP17 sys/ip17.asm's ip17_after: a run with a store (r4k_t.wrote) or an exception, and one
;     without either (a program's since 2026-12-16, the kernel's since 2026-12-18), unless the CPU goes in
;     circles or is in the kernel's delay loop;
;   - on the IP19 sys/ip19.asm's nap_look, much the same;
;   - on every board sys/mpg.asm: a write to the MPG.
; (The IP17 had no rule before 2026-11-26, and its guest napped however busy it was; until 2026-12-12 only
; the MPG's, and it napped while computing without drawing.)
;
; That is wider than sys/idle.asm's idle: it isn't asked to prove a loop, because CPUs can poll where its
; probe doesn't see a repeat, and at the desktop some do, for good (two of eight in the first measured run:
; GUESS, a loop with a miss in it).  One polling CPU would keep every other from waiting.  A mistake costs
; little: a guest that computes for 32,000 cycles on every CPU and looks quiet (the accurate core's without
; a store) runs at 32,000 cycles each per DEV_WAIT, 64 MHz.  That is also about how fast
; a quiet guest runs: 32,000 cycles in 0.8 ms is 40 MHz, as the real Power Series would be.  An interrupt
; finds its CPU at most DEV_WAIT late, and the rest of the run loop's IO boundary comes no less often than it
; did at that speed.
;
; Only once CPU 0's 8254 is on host time, that is, once the guest's clock is running (sys/i8254.asm).  Before
; that the PROM and the kernel's start are full of delay loops, quiet by nature, and nothing there is
; waiting for time to pass: waiting would just take the boot from 89 s to 131 s (measured).  (The boot PROM's
; own acknowledgements of timer 0 don't put the chip there: on the IP17 since 2026-12-12, until then its timer
; test did, and passed only by napping through its polls, sys/ip17.asm t0_ack; on the R3000 boards since
; 2026-12-13, sys/node.asm lr_tack.)
;
; A wait ends at the first thing due on the device clock, if that comes before DEV_WAIT: the
; RealityEngine's next vertical retrace (sys/mpg.asm mpg_vsync_due), any 8254's next edge on host time
; (sys/i8254.asm pit_due: IRIX's clock ticks), the next poll of the mouse and the keyboard (dev_due).
; The device step after it raises what is due: on time, not up to a nap late.  (Until 2026-12-13 only
; the retrace ended a wait: a timer tick could come a whole nap late.)
;
; And it ends when the pipe's thread has something for the CPU side, the GEs' messages and output DMA
; (nap_end): a guest that waits for the pipe has it then.  (Until 2026-12-18 it had it at the nap's end.)
DEV_QUIET equ 4                                   ; device steps (a power of 2)
DEV_WAIT  equ 5000
dev_wait:
  mov rax, [g_node]
  cmp dword [rax + node_t.pit + pit_t.host], 0
  je .ret
  xor eax, eax
  xchg eax, [g_idle_active]
  test eax, eax
  jnz .ret
  sub rsp, 88
  mov eax, 1                                      ; (before the looks: what the pipe's thread stores
  xchg [napping], eax                             ; after them ends the nap)
  call mpg_waits                                  ; (both are counted in rounds or cycles, not time)
  mov [rsp + 64], eax
  call link_pending                               ; (a file of a shared folder's, there any moment)
  or [rsp + 64], eax
  call scsi_pending
  or [rsp + 64], eax
  call s1_pending                                 ; (the Onyx's SCSI)
  or eax, [rsp + 64]
  jnz .out
  mov rcx, [dev_timer]
  test rcx, rcx
  jz .sleep
  call retrace_due                                ; the next retrace's device clock (all ones: none),
  mov [rsp + 48], rax                             ; or an 8254's edge or the next poll if sooner
  cmp dword [g_family], FAMILY_IP19               ; (the Onyx's clocks: sys/ip19.asm)
  jae .due19
  call pits_due
  jmp .due_at
.due19:
  call ip19_due
.due_at:
  cmp rax, [rsp + 48]
  jae .pits
  mov [rsp + 48], rax
.pits:
  mov rax, [next_poll]
  cmp rax, [rsp + 48]
  jae .poll
  mov [rsp + 48], rax
.poll:
  lea rcx, [rsp + 56]
  call QueryPerformanceCounter
  mov rax, [rsp + 56]                             ; the device clock now, as dev_update has it
  sub rax, [t0]
  mov ecx, [g_cpu_hz]
  mul rcx
  div qword [qpc_freq]
  mov rcx, [rsp + 48]
  sub rcx, rax                                    ; its device ticks from now
  jbe .out                                        ; (due already: no wait)
  mov rax, -DEV_WAIT
  cmp rcx, [dev_wait_cyc]                         ; (DEV_WAIT in cycles: host_clock)
  jae .set                                        ; (DEV_WAIT or more away: the whole nap)
  imul rax, rcx, 10000000
  xor edx, edx
  mov ecx, [g_cpu_hz]
  div rcx                                         ; (100 ns units to it)
  test rax, rax
  jz .out
  neg rax
.set:
  mov [rsp + 56], rax
  mov rcx, [dev_timer]
  lea rdx, [rsp + 56]
  xor r8d, r8d
  xor r9d, r9d
  mov qword [rsp + 32], 0
  mov dword [rsp + 40], 0
  call SetWaitableTimer
  mov rax, [dev_timer]
  mov [rsp + 64], rax
  mov rax, [nap_ev]
  mov [rsp + 72], rax
  mov ecx, 2
  lea rdx, [rsp + 64]
  xor r8d, r8d
  mov r9d, 100                                    ; (ms: never for long, whatever happens)
  call WaitForMultipleObjects
  jmp .out
.sleep:
  mov ecx, 1
  call Sleep
.out:
  and dword [napping], 0
  add rsp, 88
.ret:
  ret

; void nap_end(): from a pipe's thread (rbp: its pipe), after each batch of stores (gfx/pipe.asm
; g_pipe_msgs): a nap ends if the GEs have stored something for the CPU side in it, which is the
; run loop's (sys/mpg.asm mpg_service).
nap_end:
  cmp dword [napping], 0
  je .ret
  call mpg_pending
  test eax, eax
  jz .ret
  sub rsp, 40
  mov rcx, [nap_ev]
  call SetEvent
  add rsp, 40
.ret:
  ret

; pace(): -f, while someone is using the RealityEngine window - a mouse or key message in the last
; PACE_SECS of host time - guest time doesn't run ahead of host time.  Otherwise an idle IRIX
; runs many times faster than real time (sys/idle.asm skips idle CPUs' cycles), and a key held
; for a tenth of a second would be held for seconds of guest time: the X server auto-repeats
; it, and double clicks never come close enough together.  Held back only: when the guest is
; slower, the anchor moves up to now, so a busy stretch is never made up by racing later.
; (Without -f the devices are on host time, which needs none of this: dev_update.)
PACE_SECS equ 2
pace:
  cmp dword [opt_free], 0
  je .ret
  cmp dword [gfx_on], 0
  je .ret
  push rbx
  sub rsp, 48
  lea rcx, [rsp + 32]
  call QueryPerformanceCounter
  mov rbx, [rsp + 32]                             ; host now
  cmp dword [g_vk_input], 0
  je .noin
  and dword [g_vk_input], 0
  mov [pace_in], rbx
  cmp dword [pace_on], 0
  jne .noin
  mov dword [pace_on], 1
  call .anchor
.noin:
  cmp dword [pace_on], 0
  je .out
  mov rax, rbx
  sub rax, [pace_in]
  mov rcx, [qpc_freq]
  imul rcx, rcx, PACE_SECS
  cmp rax, rcx
  jb .check
  and dword [pace_on], 0                          ; no input for a while: free running again
  jmp .out
.check:
  mov rax, rbx                                    ; cycles host time allows since the anchor
  sub rax, [pace_q]
  mov ecx, [g_cpu_hz]
  mul rcx
  div qword [qpc_freq]
  mov rcx, [cpus]
  mov rdx, [rcx + r3k_t.now]
  sub rdx, [pace_c]                               ; cycles the guest ran since
  cmp rdx, rax
  jbe .behind
  mov ecx, 1                                      ; ahead: wait
  call Sleep
  lea rcx, [rsp + 32]
  call QueryPerformanceCounter
  mov rbx, [rsp + 32]
  jmp .check
.behind:
  call .anchor                                    ; (never made up later)
.out:
  add rsp, 48
  pop rbx
.ret:
  ret
.anchor:                                          ; pace_q / pace_c = host now (rbx) / CPU 0 now
  mov [pace_q], rbx
  mov rax, [cpus]
  mov rax, [rax + r3k_t.now]
  mov [pace_c], rax
  ret

; pace_mt(): pace with -M (docs/cpu-threads.md "Time").  The CPUs are on their own threads, so it
; can't hold them back by sleeping here: it sets g_limit, the cycle no CPU runs past, to what host
; time allows since the anchor, plus PACE_SLACK (the system thread's host side comes about every
; 2 ms).  The anchor is g_time, the running CPUs' frontier, instead of CPU 0's clock.  Otherwise as
; pace: only with -f and the window, only while there was input in the last PACE_SECS, and a
; guest that is behind is never let race to catch up.
; (PACE_SLACK: pace_slack, g_cpu_hz / 500, host_clock)
pace_mt:
  cmp dword [opt_free], 0
  je .ret
  cmp dword [gfx_on], 0
  je .ret
  push rbx
  sub rsp, 48
  lea rcx, [rsp + 32]
  call QueryPerformanceCounter
  mov rbx, [rsp + 32]                             ; host now
  cmp dword [g_vk_input], 0
  je .noin
  and dword [g_vk_input], 0
  mov [pace_in], rbx
  cmp dword [pace_on], 0
  jne .noin
  mov dword [pace_on], 1
  mov [pace_q], rbx
  mov rax, [g_time]
  mov [pace_c], rax
.noin:
  cmp dword [pace_on], 0
  je .free
  mov rax, rbx
  sub rax, [pace_in]
  mov rcx, [qpc_freq]
  imul rcx, rcx, PACE_SECS
  cmp rax, rcx
  jb .check
  and dword [pace_on], 0                          ; no input for a while: free running again
.free:
  or qword [g_limit], -1
  jmp .out
.check:
  mov rax, rbx                                    ; cycles host time allows since the anchor
  sub rax, [pace_q]
  mov ecx, [g_cpu_hz]
  mul rcx
  div qword [qpc_freq]
  mov rdx, [g_time]
  sub rdx, [pace_c]                               ; cycles the guest ran since
  cmp rdx, rax
  ja .limit
  mov [pace_q], rbx                               ; behind: anchored again at now (never made
  mov rax, [g_time]                               ; up later)
  mov [pace_c], rax
  xor eax, eax
.limit:
  add rax, [pace_c]
  add rax, [pace_slack]
  mov [g_limit], rax
.out:
  add rsp, 48
  pop rbx
.ret:
  ret

; cpu_hold(): a quantum is over, and the guest waits for the GE8's flash (g_fl_wait: sys/mpg.asm
; mpg_ee_write): the quantum is given about the time that it takes on the real machine, FL_HOLD.
;   SGI's flashprom, which inst starts when the RealityEngine's microcode is installed, first times
; its own calls for the time, and our CPU is too fast for that (2026-12-30: inst looked dead in its
; exit commands, but with -f, where the clock is the CPU's cycles):
;   - IRIX 5.3's times 10,000 calls of times(), whose tick is 10 ms.  On a real CPU they take 10 ticks
;     and more: a call takes the 10 us that a byte needs, and it waits no more.  Ours made them in
;     one, and then it waited for the next tick after each byte: an hour and a half for the chip.
;   - 6.2's and 6.5's time 100,000 calls of gettimeofday, in whole microseconds a call.  Ours took
;     less than one: 0, which they take for "not measured yet", so each byte measured again.
;   An ordinary byte's wait is over within FL_SKIP quanta, and those aren't held: so the chip takes
; seconds, not SGI's minute.  Clobbers rax, rcx, rdx.
FL_SKIP equ 16
FL_HOLD equ 1000000                               ; TSC ticks, some 0.2 ms: for an R3000's 4,000 cycles
cpu_hold:                                         ; 2 to 2.5 clocks an instruction (GUESS, for a kernel)
  dec dword [g_fl_wait]
  cmp dword [g_fl_wait], FL_WAIT - FL_SKIP
  jae .ret
  PS_TSC
  lea rcx, [rax + FL_HOLD]
.spin:
  pause
  PS_TSC
  cmp rax, rcx
  jb .spin
.ret:
  ret

; shot(eax = 1 + n): the pipe's screen to -W's name with _nnn inserted before its last '.' (then
; pipe n's _pn: pipe_path); with a -g trace, the position it had got to logged (since 2026-12-02: a
; live run's shots found in its trace)
shot:
  push rsi
  push rdi
  sub rsp, 40
  mov rsi, [opt_wbmp]
  test rsi, rsi
  jz .out
  lea r8d, [rax - 1]
  lea rdi, [shot_path]
  xor r9, r9                                      ; where the last '.' went
.copy:
  mov al, [rsi]
  test al, al
  jz .ins
  cmp al, '.'
  jne .c1
  mov r9, rdi
.c1:
  mov [rdi], al
  inc rsi
  inc rdi
  lea rax, [shot_path + 256]
  cmp rdi, rax
  jb .copy
.ins:
  mov byte [rdi], 0
  test r9, r9
  jnz .dot
  mov r9, rdi                                     ; (no extension: append)
.dot:
  sub rsp, 16                                     ; the extension, saved
  mov rax, [r9]
  mov [rsp], rax
  mov rax, [r9 + 8]
  mov [rsp + 8], rax
  mov byte [r9], '_'
  mov eax, r8d                                    ; three digits
  xor edx, edx
  mov ecx, 100
  div ecx
  add al, '0'
  mov [r9 + 1], al
  mov eax, edx
  xor edx, edx
  mov ecx, 10
  div ecx
  add al, '0'
  mov [r9 + 2], al
  add dl, '0'
  mov [r9 + 3], dl
  mov rax, [rsp]
  mov [r9 + 4], rax
  mov rax, [rsp + 8]
  mov [r9 + 12], rax
  add rsp, 16
  lea rcx, [shot_path]
  call pipe_path
  mov rsi, rax
  mov rcx, rax
  call vk_dump_bmp
  call mpg_trace_pos                              ; with a -g trace, where it had got to (the
  test rax, rax                                   ; positions getest -r stops at), so the shot's
  js .out                                         ; moment can be found in it: "b2r: shot
  mov [rsp + 32], rax                             ; PATH at trace byte N"
  LOG "b2r: shot ", STR rsi, " at trace byte ", DEC qword [rsp + 32], NL
.out:
  add rsp, 40
  pop rdi
  pop rsi
  ret

; capreq(eax = 1 + code): tools/drive.py's capture steps, as WM_APP + 1000 + code
; (gfx/screen.asm):
;   code n < 1000   "capture n": open PREFIX_nnn.rcap (gfx/capture.asm cap_start: the state now, then
;                   every word and VC write; one open at a time)
;   code 1000       "capture stop": close it (exit closes it too)
;   code 2000 + n   "state n": PREFIX_nnn.rcap, the state alone (any pixel, every plane)
; with PREFIX from -K (nothing without it), and pipe n's _pn (pipe_path).  Each records where the
; -g trace had got to (mpg_trace_pos, -1 without one), so its moment can be found in the trace.  The
; first runs of this are Ty's to approve (docs/re-renderer.md "Captures"): vk_fb_out reads the whole frame
; buffer back mid-session.
capreq:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  lea ebx, [rax - 1]
  cmp ebx, 1000
  je .stop
  mov rsi, [opt_kpfx]
  test rsi, rsi
  jz .out
  mov eax, ebx                                    ; n
  cmp ebx, 2000
  jb .num
  sub eax, 2000
.num:
  cmp eax, 1000
  jae .out                                        ; (codes 1001-1999: none)
  lea rdi, [cap_path]                             ; PREFIX _ nnn .rcap
.copy:
  mov dl, [rsi]
  test dl, dl
  jz .tail
  mov [rdi], dl
  inc rsi
  inc rdi
  lea rdx, [cap_path + 256]
  cmp rdi, rdx
  jb .copy
.tail:
  mov byte [rdi], '_'
  xor edx, edx
  mov ecx, 100
  div ecx
  add al, '0'
  mov [rdi + 1], al
  mov eax, edx
  xor edx, edx
  mov ecx, 10
  div ecx
  add al, '0'
  mov [rdi + 2], al
  add dl, '0'
  mov [rdi + 3], dl
  mov dword [rdi + 4], '.rca'
  mov word [rdi + 8], 'p'                         ; ('p', then the terminating 0)
  lea rcx, [cap_path]
  call pipe_path
  mov rsi, rax
  call mpg_trace_pos
  mov rdx, rax
  mov rcx, rsi
  cmp ebx, 2000
  jae .state
  call cap_start
  jmp .out
.state:
  call cap_state
  jmp .out
.stop:
  call cap_stop
.out:
  BACK 32, rbx, rsi, rdi

; poll_input(): offer one waiting host character to the console UART
poll_input:
  push rbx
  sub rsp, 48
  cmp dword [in_pending], -1
  jne .offer
  call page_key                                   ; (typed in the interface)
  cmp eax, -1
  jne .got
  cmp dword [in_eof], 0
  jne .done
  mov eax, [in_type]
  cmp eax, 2
  je .console
  cmp eax, 3
  je .pipe
  ; a file: read on
  jmp .read1
.pipe:
  mov rcx, [hin]
  xor edx, edx
  xor r8d, r8d
  xor r9d, r9d
  lea rax, [scratch + 8]
  mov dword [rax], 0
  mov [rsp + 32], rax                             ; lpTotalBytesAvail
  mov qword [rsp + 40], 0                         ; lpBytesLeftThisMessage
  call PeekNamedPipe
  test eax, eax
  jz .eof
  cmp dword [scratch + 8], 0
  je .done
.read1:
  mov rcx, [hin]
  lea rdx, [scratch]
  mov r8d, 1
  lea r9, [rsp + 40]
  mov qword [rsp + 32], 0
  call ReadFile
  test eax, eax
  jz .eof
  cmp dword [rsp + 40], 0
  je .eof
  movzx eax, byte [scratch]
  cmp eax, 10
  jne .got
  mov eax, 13                                     ; a line from a pipe ends in CR for the guest
.got:
  mov [in_pending], eax
  jmp .offer
.console:
  mov rcx, [hin]
  lea rdx, [rsp + 40]
  call GetNumberOfConsoleInputEvents
  cmp dword [rsp + 40], 0
  je .done
  mov rcx, [hin]
  lea rdx, [inrec]
  mov r8d, 1
  lea r9, [rsp + 40]
  call ReadConsoleInputA
  cmp word [inrec], 1                             ; KEY_EVENT
  jne .done
  cmp dword [inrec + 4], 0                        ; bKeyDown
  je .done
  movzx eax, byte [inrec + 14]                    ; uChar.AsciiChar
  test eax, eax
  jz .done
  mov [in_pending], eax
.offer:
  mov rcx, [nodes]
  mov edx, 1                                      ; DUART1
  xor r8d, r8d                                    ; channel A
  mov r9d, [in_pending]
  call duart_rx
  test eax, eax
  jz .done
  or dword [in_pending], -1
  jmp .done
.eof:
  mov dword [in_eof], 1
  cmp dword [opt_eofstop], 0
  je .done
  mov dword [g_quit], 1                           ; -e
.done:
  BACK 48, rbx

; ── building the machine ────────────────────────────────────────────────────────────────────────

; build_cpu(ecx = CPU number): allocate and configure one CPU and its node, of the run's board
build_cpu:
  cmp dword [g_family], FAMILY_IP17               ; (and from there up)
  jae build_cpu_r4k
  jmp build_cpu_r3k

; (PCACHE_MAX, SCACHE_MAX: sys/sys.inc, the IP17's caches at most; the run's are board_t's)

; A CPU's memory, one region: on 2 MiB pages where allowed, so that the registers, the TLB and the
; data translation cache are under one host TLB entry (2026-11-16)
struc cpu4_t
  .core:   resb (r4k_t_size + 4095) & ~4095       ; its r4k_t
  .node:   resb (node_t_size + 4095) & ~4095      ; its node_t (sys/ip17.asm)
  .tag_i:  resb PCACHE_MAX / 4                    ; the caches' tags (r4k.inc section 7): a u32
  .tag_d:  resb PCACHE_MAX / 4                    ; per 16 bytes
  .tag_s:  resb SCACHE_MAX / 4
  .data_i: resb PCACHE_MAX                        ; their data, for cache mode
  .data_d: resb PCACHE_MAX
  .data_s: resb SCACHE_MAX
  .w_d:    resb PCACHE_MAX / 16                   ; ... a W byte per D line
  .par_i:  resb PCACHE_MAX / 8                    ; ... a parity byte per primary doubleword
  .par_d:  resb PCACHE_MAX / 8
  .ecc_s:  resb SCACHE_MAX / 8                    ; ... an ECC byte per secondary doubleword
  .kept:   resb R4K_KEPT_BYTES                    ; the kept pairs of TLB entries (r4k_t.kept)
endstruc

;
; build_cpu_r4k(ecx = n), IP17, IP19 and IP25: the R4000 (r4k/r4k.inc) or the R10000 (r10k/r10k.inc: the
; same structure) and its node (sys/ip17.asm, sys/ip19.asm).  Config and the timer from the E2PROM's
; boot-mode stream (ip17_config: the same chip on both R4000 boards), or the IP25's PROM (ip25_config);
; the caches (cpu4_t; an R10000's are laid out in the same room by its core: r4k_cache_mem); with the
; first CPU the decoded pages, which every CPU shares, with the boot PROM as the ROM window.
;
build_cpu_r4k:
  push rbx
  push rsi
  push rdi
  push r12
  sub rsp, 40
  mov edi, ecx
  MEM_GET cpu4_t_size, MEM_LARGE, "a CPU"
  mov rbx, rax                                    ; r4k_t
  lea rsi, [rax + cpu4_t.node]                     ; node_t
  lea rax, [cpus]
  mov [rax + rdi*8], rbx
  lea rax, [nodes]
  mov [rax + rdi*8], rsi
  lea rax, [g_node]
  mov [rax + rdi*8], rsi
%macro CPU_PART 2                                 ; r4k_t's pointer to a part of the block
  lea rax, [rbx + cpu4_t.%2]
  mov [rbx + r4k_t.%1], rax
%endmacro
  cmp dword [g_family], FAMILY_IP25
  jne .caches4
  mov rcx, rbx
  call ip25_config
  mov rcx, rbx
  xor edx, edx
  call r4k_cache_mem                              ; (how large the arrays are)
  cmp rax, cpu4_t.kept - cpu4_t.tag_i
  ja .core_set                                    ; (not with 4 MiB at most: ip25_config)
  mov rcx, rbx
  lea rdx, [rbx + cpu4_t.tag_i]
  call r4k_cache_mem
  jmp .core_set
.caches4:
  CPU_PART tag_i, tag_i
  CPU_PART tag_d, tag_d
  CPU_PART tag_s, tag_s
  CPU_PART data_i, data_i
  CPU_PART data_d, data_d
  CPU_PART data_s, data_s
  CPU_PART cm_w, w_d
  CPU_PART cm_par_i, par_i
  CPU_PART cm_par_d, par_d
  CPU_PART cm_ecc_s, ecc_s
  mov eax, 4096                                   ; the primaries: 8 or 16 KiB (the run's CPU)
  mov ecx, [g_board + board_t.pcache_log]
  shl eax, cl
  mov [rbx + r4k_t.size_i], eax
  mov [rbx + r4k_t.size_d], eax
  ; the secondary: 1 MiB, or 4 MiB when the E2PROM's byte 32 is 0xba (IP17.h E2SCSIZE_4MB)
  mov r12d, [g_board + board_t.scache]
  cmp dword [g_family], FAMILY_IP19               ; (the IP19's says it outright)
  jne .s17
  call ip19_scache_log
  mov ecx, eax
  mov r12d, 1
  shl r12d, cl
  jmp .s1
.s17:
  mov rax, [g_e2prom]
  test rax, rax
  jz .s1
  cmp dword [g_e2prom_size], 32
  jbe .s1
  cmp byte [rax + 32], 0xba
  jne .s1
  mov r12d, SCACHE_MAX
.s1:
  mov [rbx + r4k_t.size_s], r12d
  lea rcx, [rbx + r4k_t.timer_on]
  call ip17_config
  mov [rbx + r4k_t.config], eax
  shr eax, 22
  and eax, 3                                      ; Config.SB: the secondary's line, 16 << SB
  mov ecx, eax
  mov eax, 16
  shl eax, cl
  mov [rbx + r4k_t.line_s], eax
.core_set:
  ; the core's configuration
  mov rax, [g_ram]
  mov [rbx + r4k_t.ram], rax
  mov rax, [g_ram_size]
  mov [rbx + r4k_t.ram_size], rax
  cmp dword [g_family], FAMILY_IP19               ; the Onyx: uncached, its devices are in front of
  jb .noio                                        ; RAM's 256 MiB to 512 MiB, which is uncached at
  mov eax, 0x10000000                             ; 0xf_f000_0000 (r4k.inc 4; docs/ip19.md "The
  mov [rbx + r4k_t.io_lo], rax                    ; physical map")
  mov [rbx + r4k_t.io_len], rax
  mov rax, 0xff0000000
  mov [rbx + r4k_t.io_alias], rax
.noio:
  mov eax, [g_board + board_t.prid]
  mov [rbx + r4k_t.prid], eax
  mov eax, [g_board + board_t.fcr0]
  mov [rbx + r4k_t.fcr0], eax
  mov eax, [g_board + board_t.io_lat + 4]
  mov [rbx + r4k_t.io_lat], eax
  mov eax, [g_board + board_t.prom_lat + 4]
  mov [rbx + r4k_t.rom_lat], rax
  cmp dword [opt_exc], 0                          ; -E: every exception logged (ip17_exc_hook)
  je .noexc
  lea rax, [ip17_exc_hook]
  mov [rbx + r4k_t.exc_hook], rax
.noexc:
  cmp dword [g_kfix_off], 0                       ; IRIX's TLB refills done natively
  jne .norefill                                   ; (sys/irixr4k.asm; -x: by its handler)
  mov byte [rbx + r4k_t.fp_ieee], 1               ; (2026-11-25) IRIX emulates the FPU's E
                                                  ; exception with the IEEE result (r4k.inc)
  cmp dword [g_family], FAMILY_IP19               ; (2026-12-17) IRIX 6.5's, a 64-bit kernel's: the
  jb .refill62                                    ; core's own (sys/irixr4k.asm, sys/irixr10k.asm)
  lea rax, [irix65_refill]
  lea rcx, [irix65_refill_lite]
  je .refill65
  lea rax, [irix65_r10k_refill]
  lea rcx, [irix65_r10k_refill_lite]
.refill65:
  mov [rbx + r4k_t.refill_fn], rax
  mov [rbx + r4k_t.refill_lite], rcx
  cmp dword [opt_nokeep], 0                       ; (2026-12-19) ... and its kept translations, of
  jne .norefill                                   ; 16 KiB pages (-d off)
  mov byte [rbx + r4k_t.tlb_keep], 2
  mov byte [rbx + r4k_t.tlb_late], 1
  CPU_PART kept, kept
  jmp .norefill
.refill62:
  lea rax, [irix_refill]
  mov [rbx + r4k_t.refill_fn], rax
  lea rax, [irix_refill_lite]                     ; (kj_dmiss's, without the mode change)
  mov [rbx + r4k_t.refill_lite], rax
  cmp dword [opt_nokeep], 0                       ; (2026-11-25) kept translations: IRIX keeps
  jne .norefill                                   ; the TLB as the core's tlb_keep expects (-d off)
  mov byte [rbx + r4k_t.tlb_keep], 1
  mov byte [rbx + r4k_t.tlb_late], 1
  CPU_PART kept, kept
.norefill:
  mov [rbx + r4k_t.bus_ctx], rsi
  mov rax, [g_board + board_t.ops + bops_t.bus_read]  ; (the board's own: no thunk)
  mov [rbx + r4k_t.bus_read], rax
  mov rax, [g_board + board_t.ops + bops_t.bus_write]
  mov [rbx + r4k_t.bus_write], rax
  mov rcx, rbx
  call r4k_reset
  test edi, edi                                   ; (the first CPU's are everyone's)
  jnz .attach
  ; the decoded pages: R4K_CTX_MIN_BYTES and more for the RAM's tables, and the arena
  mov rcx, [g_ram_size]
  shr rcx, 12
  imul rcx, rcx, 9
  add rcx, R4K_CTX_MIN_BYTES + R4K_ARENA
  mov eax, [g_ncpus]
  dec eax
  imul rax, rax, R4K_ARENA_CPU
  add rcx, rax
  mov r12, rcx
  MEM_GET rcx, MEM_LARGE, "decoded pages"
  mov [g_r4k_ctx], rax
  mov rcx, rax
  mov rdx, r12
  mov r8, [g_ram_size]
  call r4k_ctx_init
.attach:
  mov rcx, rbx
  mov rdx, [g_r4k_ctx]
  call r4k_attach
  test edi, edi
  jnz .cmode
  mov rcx, [opt_prof]                             ; -z: the sampling profiler (host/r4kprof.asm)
  test rcx, rcx
  jz .noprof
  mov rdx, [g_r4k_ctx]
  call prof_start
.noprof:
  mov rcx, [g_r4k_ctx]                            ; the PROM: fetched without the bus (r4k_rom)
  mov rdx, [g_prom]
  mov r8d, PA_PROM
  mov r9d, [g_prom_mask]
  inc r9d
  call r4k_rom
.cmode:
  mov rcx, rbx                                    ; the PROM runs in cache mode (r4k.inc
  mov edx, 1                                      ; section 7): its cache tests need data in the
  call r4k_cache_mode                             ; primaries; main ends it once the OS runs.  (The
                                                  ; R10000's has its arrays: r10kcache.asm)
  mov rcx, rsi
  mov edx, edi
  mov r8, rbx
  call node_init
  BACK 40, rbx, rsi, rdi, r12

; A CPU's memory, one region, on 2 MiB pages where allowed.  The caches have room for the largest
; board's (the IP15's: every board's I- and D-caches are 64 KiB, its L2 1 MiB); the run's board
; uses what it has (board_t).
R3K_CACHE_MAX equ 65536
R3K_L2_MAX    equ 1 << 20
struc cpu3_t
  .core:   resb (r3k_t_size + 4095) & ~4095       ; its r3k_t
  .node:   resb (node_t_size + 4095) & ~4095      ; its node_t (sys/node.asm)
  .icache: resb R3K_CACHE_MAX * 4                 ; the caches: an I-cache entry is 16 bytes per
  .dcache: resb R3K_CACHE_MAX * 2                 ; word of data, a D-cache entry 8
  .l2tag:  resb R3K_L2_MAX / 4                    ; the L2: one tag word per 16-byte line
  .l2data: resb R3K_L2_MAX
endstruc

; build_cpu_r3k(ecx = n), the IP7, IP13 and IP15: the R3000 (r3k/r3k.inc) and its node (sys/node.asm)
build_cpu_r3k:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov edi, ecx
  MEM_GET cpu3_t_size, MEM_LARGE, "a CPU"
  mov rbx, rax                                    ; r3k_t
  lea rsi, [rax + cpu3_t.node]                     ; node_t
  lea rax, [cpus]
  mov [rax + rdi*8], rbx
  lea rax, [nodes]
  mov [rax + rdi*8], rsi
  lea rax, [g_node]
  mov [rax + rdi*8], rsi
  lea rax, [rbx + cpu3_t.icache]
  mov [rbx + r3k_t.icache], rax
  mov eax, [g_board + board_t.icache]
  dec eax
  and eax, ~3
  mov [rbx + r3k_t.icache_mask], eax
  lea rax, [rbx + cpu3_t.dcache]
  mov [rbx + r3k_t.dcache], rax
  mov eax, [g_board + board_t.dcache]
  dec eax
  and eax, ~3
  mov [rbx + r3k_t.dcache_mask], eax
  lea rax, [rbx + cpu3_t.l2tag]
  mov [rsi + node_t.l2tag], rax
  lea rax, [rbx + cpu3_t.l2data]
  mov [rsi + node_t.l2data], rax
  ; the core's configuration
  mov rax, [g_ram]
  mov [rbx + r3k_t.ram], rax
  and dword [rbx + r3k_t.ram_size], 0             ; RAM goes through the bus callbacks: the L2
  mov eax, [g_board + board_t.irefill]            ; (every R3000 board models it)
  mov [rbx + r3k_t.irefill], eax
  mov eax, [g_board + board_t.drefill]
  mov [rbx + r3k_t.drefill], eax
  mov eax, [g_board + board_t.rd_lat]
  mov [rbx + r3k_t.rd_lat], eax
  mov eax, [g_board + board_t.rd_word]
  mov [rbx + r3k_t.rd_word], eax
  mov eax, [g_board + board_t.wr_lat]
  mov [rbx + r3k_t.wr_lat], eax
  mov dword [rbx + r3k_t.mult_cycles], R3K_MULT_CYCLES
  mov dword [rbx + r3k_t.div_cycles], R3K_DIV_CYCLES
  mov dword [rbx + r3k_t.prid], R3K_DEFAULT_PRID
  mov dword [rbx + r3k_t.istream], 1
  mov dword [rbx + r3k_t.fcr0], 0x0330            ; R3010A
  mov dword [rbx + r3k_t.fpint], 3                ; the R3010 is on Int3 on every R3000 board
  mov [rbx + r3k_t.bus_ctx], rsi
  mov rax, [g_board + board_t.ops + bops_t.bus_read_t] ; (sys/node.asm, the board's own:
  mov [rbx + r3k_t.bus_read], rax                 ; counted, one in PS_CALLS timed, for pstat)
  mov rax, [g_board + board_t.ops + bops_t.bus_write_t]
  mov [rbx + r3k_t.bus_write], rax
  mov rcx, rbx
  call r3k_reset
  mov rcx, rbx
  call r3k_flush_caches
  mov rcx, rbx
  call r3k_clear_tlb
  mov rcx, rsi
  mov edx, edi
  mov r8, rbx
  call node_init
  BACK 32, rbx, rsi, rdi

; ko_report(r4k_ctx_t *ctx rcx): the JIT's second tier (r4k/r4kopt.asm), in the line that is being written:
; "regions N, too large N, undone N": made since the start, tries given up, undone; with --regions check how many
; of their runs the interpreter did again, and a line for each region that made something else (ko_vent's kv_bad)
ko_report:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov rbx, rcx
  LOG "  regions ", DEC qword [rbx + r4k_ctx_t.jit_nko], ", too large ", \
      DEC qword [rbx + r4k_ctx_t.jit_nkono], ", undone ", DEC qword [rbx + r4k_ctx_t.jit_nkoout]
  cmp qword [rbx + r4k_ctx_t.jit_nkov], 0
  je .out
  LOG ", their runs checked ", DEC qword [rbx + r4k_ctx_t.jit_nkov], ", not checked ", \
      DEC qword [rbx + r4k_ctx_t.jit_nkovs], ", wrong ", DEC qword [rbx + r4k_ctx_t.jit_nkobad]
  mov rsi, [rbx + r4k_ctx_t.jit_kobad]
  mov rbx, [rbx + r4k_ctx_t.jit_nkobad]
.bad:
  dec rbx
  js .out
  LOG 10, "  wrong: "
  mov edi, 8
.bad1:
  mov rcx, [rsi]
  add rsi, 8
  call log_hex64
  LOG " "
  dec edi
  jnz .bad1
  jmp .bad
.out:
  BACK 32, rbx, rsi, rdi

; fxjit_report(): -P with -T, and at the end: "fxjit: blocks B none N flushes F kills K stale S dropped D" since the
; start (blocks translated, pcs that couldn't start one, JIT memory flushes, pages whose blocks a store
; or DMA killed, stale words decoded again on CPU 0, decoded pages dropped as data), then the regions made,
; given up as too large, undone.
fxjit_report:
  push rbx
  sub rsp, 32
  mov rbx, [g_fx_ctx]
  cmp qword [rbx + fx_ctx_t.jit], 0
  je .out
  mov rcx, rbx
  call r3k_fx_stats
  mov [scratch], rax                              ; (the pages whose blocks were killed)
  mov rax, [cpus]
  LOG "fxjit: blocks ", DEC qword [rbx + fx_ctx_t.jit_nblock], " none ", \
      DEC qword [rbx + fx_ctx_t.jit_nnone], " flushes ", DEC qword [rbx + fx_ctx_t.jit_nflush], \
      " kills ", DEC qword [scratch], " stale(cpu0) ", DEC qword [rax + r3k_t.fx_nstale], \
      " dropped ", DEC dword [rbx + fx_ctx_t.ndrop]
  mov rcx, rbx                                    ; (the core's context has the regions')
  call r3k_fx_core
  mov rbx, rax
  mov rcx, rax
  call ko_report
  call log_nl
.out:
  BACK 32, rbx

; fast_switch(): -O, between rounds, once the kernel (or sash) runs (the run loop decides when).
; docs/fast-core.md "The hybrid switch":
;   1. every CPU settles at an instruction boundary on the accurate core (r3k_fx_settle: a few
;      cycles each), so its state is architectural only;
;   2. every L2 writes its M lines back and empties (l2_flush), so RAM is memory's whole truth -
;      the fast core reads and writes it in place, and nothing fills the L2s again;
;   3. every CPU attaches to the shared decoded pages, with fx_partial from its 3-way state;
;   4. g_fx_ctx is set: the run loop calls r3k_fx_run from now on (never idle_skip), and l2_written
;      marks decoded code that IO has written over (r3k_fx_written).
; The core's memory is what the R4000s take (build_cpu, onyx_mode): the decoded pages and the page JIT's
; blocks, a part of both for each CPU past the first.
; There is no way back.  A CPU that won't settle (FX_SETTLE_MAX cycles) ends the run: the CPUs
; settled before it can't go on on the accurate core either (their fetch_pc was moved).
fast_switch:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov esi, [g_ram_size]
  shr esi, 12
  imul rsi, rsi, 9
  mov eax, [g_ncpus]
  dec eax
  imul ecx, eax, R4K_ARENA_CPU
  imul ebx, eax, R4KJIT_CPU
  lea rsi, [rsi + rcx + R3K_FX_MIN_BYTES + R4K_ARENA]
  add rbx, R4KJIT_BYTES                           ; rbx = the JIT's
  mov rcx, rsi
  MEM_GET rcx, MEM_LARGE, "decoded pages"
  mov rdi, rax
  mov rcx, rax
  mov rdx, rsi
  mov r8d, [g_ram_size]
  call r3k_fx_ctx
  mov rcx, rdi                                    ; -z: the sampling profiler (host/r4kprof.asm)
  call r3k_fx_core
  mov rdx, rax
  mov rcx, [opt_prof]
  test rcx, rcx
  jz .noprof
  call prof_start
.noprof:
  cmp dword [opt_exact], 0                        ; blocks may end late unless -y
  jne .exact
  mov rcx, rdi
  mov edx, 1
  call r3k_fx_soft
.exact:
  cmp dword [opt_jit_at], 0                       ; -T: the page JIT, before the CPUs attach
  je .nojit
  mov rcx, rbx
  MEM_GET rcx, MEM_CODE | MEM_LARGE, "JIT's code"
  mov rcx, rdi
  mov rdx, rax
  mov r8, rbx
  mov r9d, [opt_jit_at]
  call r3k_fx_jit
.nojit:
  mov rcx, rdi                                    ; the boot PROM: decoded pages, as RAM (it
  mov rdx, [g_prom]                               ; runs there after a shutdown)
  mov r8d, PA_PROM
  mov r9d, [g_prom_mask]
  inc r9d
  call r3k_fx_rom
  xor ebx, ebx
.settle:
  lea rax, [cpus]
  mov rcx, [rax + rbx*8]
  call r3k_fx_settle
  test rax, rax
  js .unsettled
  inc ebx
  cmp ebx, [g_ncpus]
  jb .settle
  xor ebx, ebx
.attach:
  lea rax, [nodes]
  mov rcx, [rax + rbx*8]
  call l2_flush                                   ; (the board's L2, sys/l2.asm: written back)
  lea rax, [cpus]
  mov rcx, [rax + rbx*8]
  mov rdx, rdi
  call r3k_fx_init
  lea rax, [nodes]
  mov rcx, [rax + rbx*8]
  mov rdx, [rcx + node_t.cpu]
  xor eax, eax
  test dword [rcx + node_t.tw2], 6                ; (as node.asm's TW_FX)
  setnz al
  mov [rdx + r3k_t.fx_partial], eax
  inc ebx
  cmp ebx, [g_ncpus]
  jb .attach
  mov rcx, rdi                                    ; IRIX's own bugs (sys/irixfix.asm): its page_fn,
  mov rax, [cpus]                                 ; and the image CPU 0 runs in is looked at now, the
  mov edx, [rax + r3k_t.fetch_pc]                 ; L2s written back
  xor eax, eax                                    ; (2026-12-25: what a native refill replaces stays
  cmp dword [opt_nokeep], 0                       ; until the kernel is entered; not with -d)
  sete al
  mov [rcx + fx_ctx_t.late], eax
  xor eax, eax                                    ; (2026-12-25: IRIX 5.3 computes the IEEE result where the
  cmp dword [g_kfix_off], 0                       ; R3010 gives up, as the later ones do; not with -x)
  sete al
  mov [rcx + fx_ctx_t.ieee], eax
  call irixfix_attach
  mov [g_fx_ctx], rdi
  mov rax, [cpus]
  LOG "b2r: -O: the fast core from cycle ", DEC qword [rax + r3k_t.now], ", CPU 0 at pc ", \
      HEX32 dword [rax + r3k_t.fetch_pc], NL, FLUSH
  BACK 32, rbx, rsi, rdi
.unsettled:
  LOG "b2r: -O: a CPU didn't settle on an instruction boundary, CPU ", DEC ebx, NL, FLUSH
  mov ecx, 3
  call ExitProcess

; ── reports ─────────────────────────────────────────────────────────────────────────────────────

; sample_rates(): -P.  Logs "rates: T ms host, MIPS  cpu0 A.a  cpu1 B.b ...": the host time since
; the last sample (or the start) and what each CPU retired in it, per host microsecond.
sample_rates:
  push rbx
  push rsi
  push rdi
  sub rsp, 48
  lea rcx, [rsp + 40]
  call QueryPerformanceCounter
  mov rax, [rsp + 40]
  mov rcx, [smp_qpc]
  test rcx, rcx
  cmovz rcx, [t0]
  mov [smp_qpc], rax
  sub rax, rcx                                    ; host ticks
  mov ecx, 1000000
  mul rcx
  div qword [qpc_freq]
  mov rsi, rax                                    ; host microseconds
  test rsi, rsi
  jz .out
  mov rax, rsi
  xor edx, edx
  mov ecx, 1000
  div rcx
  LOG "rates: ", DEC rax, " ms host, MIPS"
  xor ebx, ebx
.cpu:
  LOG "  cpu", DEC ebx, " "
  lea rax, [cpus]
  mov rax, [rax + rbx*8]
  mov edx, r3k_t.stat_instret                     ; each core keeps its count at its own place (until
  mov ecx, r4k_t.stat_instret                     ; 2026-12-20 the R4000s' lines showed another field)
  cmp dword [g_family], FAMILY_IP17               ; (and from there up)
  cmovae edx, ecx
  mov rax, [rax + rdx]
  lea rcx, [smp_ret]
  mov rdx, rax
  sub rax, [rcx + rbx*8]                          ; retired since the last sample
  mov [rcx + rbx*8], rdx
  imul rax, rax, 10
  xor edx, edx
  div rsi                                         ; MIPS x 10
  xor edx, edx
  mov ecx, 10
  div rcx
  mov rdi, rdx
  LOG DEC rax, ".", DEC rdi
  inc ebx
  cmp ebx, [g_ncpus]
  jb .cpu
  call log_nl
.out:
  BACK 48, rbx, rsi, rdi

; report_cpu(ecx = CPU number, edx = 1: with the registers, and the rest of the CPU's state), of
; the run's core
report_cpu:
  cmp dword [g_family], FAMILY_IP17               ; (and from there up)
  jae report_cpu_r4k
  jmp report_cpu_r3k

; ctx_part(rcx = a name, r8, r9, edx = three of r4k_ctx_t's fields: where a part of its memory starts,
; its first free byte, its end): the name and how much of it is used, in per cent, to the log
ctx_part:
  push rdi
  sub rsp, 32
  mov rax, [g_r4k_ctx]
  mov r10, [rax + r8]
  mov r9, [rax + r9]
  mov r8, [rax + rdx]
  sub r9, r10
  sub r8, r10
  imul rax, r9, 100
  xor edx, edx
  div r8
  mov rdi, rax
  call log_str
  mov rcx, rdi
  call log_dec
  add rsp, 32
  pop rdi
  ret

;
; report_cpu_r4k(ecx = n, edx = registers too), IP17: two lines of the R4000's state; with edx,
; then r0..r31 (64 bits, 4 a line), HI and LO.
;
report_cpu_r4k:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov edi, edx
  mov esi, ecx
  lea rax, [cpus]
  mov rbx, [rax + rcx*8]
  LOG "cpu", DEC esi, " r4k pc ", HEX64 qword [rbx + r4k_t.pc], "  now ", \
      DEC qword [rbx + r4k_t.now], "  instret ", DEC qword [rbx + r4k_t.stat_instret], \
      "  exceptions ", DEC qword [rbx + r4k_t.stat_exc], "  stale ", \
      DEC qword [rbx + r4k_t.stat_stale]
  mov rax, [g_r4k_ctx]                            ; the page JIT: blocks made, pcs that can't start
  cmp qword [rax + r4k_ctx_t.jit], 0              ; one, pages flushed (decoded pages and blocks)
  je .nojit
  mov rax, [g_r4k_ctx]
  ; pages whose blocks died; block entries the loop ran (kj_interp)
  LOG "  jit blocks ", DEC qword [rax + r4k_ctx_t.jit_nblock], "  interpreted pcs ", \
      DEC qword [rax + r4k_ctx_t.jit_nnone], "  flushes ", DEC qword [rax + r4k_ctx_t.nflush], \
      "  kills ", DEC qword [rbx + r4k_t.stat_kjkill]
  mov rcx, [g_r4k_ctx]
  call ko_report
  ; decoded pages dropped as data (k_page_drop)
  LOG "  loop entries ", DEC qword [rbx + r4k_t.stat_kjint], "  pages dropped ", \
      DEC qword [rbx + r4k_t.stat_pgdrop]
  test esi, esi                                   ; (2026-12-18) how full the shared memory's
  jnz .nojit                                      ; parts are: with CPU 0's line
  lea rcx, [s_r4kq]
  mov r8d, r4k_ctx_t.arena
  mov r9d, r4k_ctx_t.free
  mov edx, r4k_ctx_t.limit
  call ctx_part
  lea rcx, [s_r4kr]
  mov r8d, r4k_ctx_t.jit
  mov r9d, r4k_ctx_t.jit_free
  mov edx, r4k_ctx_t.jit_limit
  call ctx_part
  lea rcx, [s_r4ks]
  mov r8d, r4k_ctx_t.jit_cold0
  mov r9d, r4k_ctx_t.jit_cold
  mov edx, r4k_ctx_t.jit_cold_end
  call ctx_part
  lea rcx, [s_r4kt]
  mov r8d, r4k_ctx_t.jit_cell0
  mov r9d, r4k_ctx_t.jit_cell
  mov edx, r4k_ctx_t.jit_cell_end
  call ctx_part
  mov rax, [g_r4k_ctx]
  LOG "  pages decoded ", DEC qword [rax + r4k_ctx_t.ndecode]
.nojit:
  ; TLB refills, and those done natively (r4k_t.refill_fn: sys/irixr4k.asm) (sys/irixr4k.asm: why
  ; not natively) (IRIX 6.5's: a handler other than utlbmiss and utlbmiss2, or utlbmiss2's
  ; sentinel)
  LOG "  tlb misses ", DEC qword [rbx + r4k_t.stat_tlbmiss], " (native ", \
      DEC qword [rbx + r4k_t.stat_refill], ") (left to the vector: words ", \
      DEC qword [g_refill_why], ", unmapped ", DEC qword [g_refill_why + 8], ", not RAM ", \
      DEC qword [g_refill_why + 16], ", other handler ", DEC qword [g_refill_why + 24]
  cmp qword [g_refill_other], 0                   ; (the va of the last handler not known)
  je .noother
  LOG " (the last at ", HEX64 qword [g_refill_other], ")"
.noother:
  mov ecx, [rbx + r4k_t.cp0 + 8*R4K_C0_STATUS]
  mov r8d, [rbx + r4k_t.cp0 + 8*R4K_C0_CAUSE]
  mov r9, [rbx + r4k_t.cp0 + 8*R4K_C0_EPC]
  mov r10, [rbx + r4k_t.cp0 + 8*R4K_C0_BADVADDR]
  ; (2026-11-25) kept translations, and those dropped by a TLBWI or TLBP (tlb_keep) (2026-12-19)
  ; slots filled from a kept pair
  LOG ")  kept ", DEC qword [rbx + r4k_t.stat_kept], " (dropped ", \
      DEC qword [rbx + r4k_t.stat_keptdrop], ", pairs used ", \
      DEC qword [rbx + r4k_t.stat_keptuse], ")", NL, "  sr ", HEX32 ecx, "  cause ", HEX32 r8d, \
      "  epc ", HEX64 r9, "  badva ", HEX64 r10
  test edi, edi
  jz .done
  xor esi, esi                                    ; r0..r31, 4 a line
.reg:
  test esi, 3
  jnz .same
  call log_nl
.same:
  mov rcx, [rbx + r4k_t.regs + rsi*8]
  LOG "  r", DEC esi, "=", HEX64 rcx
  inc esi
  cmp esi, 32
  jb .reg
  LOG NL, "  hi=", HEX64 qword [rbx + r4k_t.hi], "  lo=", HEX64 qword [rbx + r4k_t.lo]
.done:
  call log_nl
  add rsp, 32
  pop rdi
  pop rsi
  pop rbx
  ret

;
; ip17_exc_hook(r4k_t *rcx, u32 request edx, u64 pc r8, u64 badva r9): -E on IP17 (r4k_t.exc_hook):
; once now has passed -A, one line per exception that isn't a repeat of the one before (the same
; code, pc and bad address: a storm logs once), the first EXC_LOG_MAX of them:
; "exc code C pc P badva B sr S ra R sp S @NOW".
;

EXC_LOG_MAX equ 200000
ip17_exc_hook:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov rbx, rcx
  mov rax, [rbx + r4k_t.now]
  cmp rax, [opt_arm]
  jb .out
  mov eax, [opt_xepc]                             ; -X: an exception at this pc stops the run (the
  test eax, eax                                   ; core ends it before the handler runs; the
  jz .nox                                         ; final report has the registers)
  cmp eax, r8d
  jne .nox
  mov byte [rbx + r4k_t.stopreq], 1
  mov dword [exc_xstop], 1                        ; (main's round loop stops on it)
.nox:
  cmp edx, [exc_last]                             ; a repeat of the last one (code, pc, badva):
  jne .new                                        ; not logged
  cmp r8, [exc_last_pc]
  jne .new
  cmp r9, [exc_last_va]
  je .out
.new:
  mov [exc_last], edx
  mov [exc_last_pc], r8
  mov [exc_last_va], r9
  inc dword [exc_logged]
  cmp dword [exc_logged], EXC_LOG_MAX
  ja .out
  mov esi, edx
  mov rdi, r9
  push r8
  sub rsp, 8
  mov ecx, esi
  and ecx, 31
  LOG "exc code ", DEC ecx, " pc "
  add rsp, 8
  pop rcx
  call log_hex64
  mov ecx, [rbx + r4k_t.cp0 + 8*R4K_C0_STATUS]
  mov r8, [rbx + r4k_t.regs + 31*8]
  mov r9, [rbx + r4k_t.regs + 29*8]
  LOG " badva ", HEX64 rdi, " sr ", HEX32 ecx, " ra ", HEX64 r8, " sp ", HEX64 r9, " @", \
      DEC qword [rbx + r4k_t.now], NL
.out:
  BACK 32, rbx, rsi, rdi

; report_cpu_r3k(ecx = n, edx = registers too): the R3000's
report_cpu_r3k:
  push rbx
  push rsi
  push rdi
  push r12
  sub rsp, 40
  mov edi, ecx
  mov r12d, edx
  lea rax, [cpus]
  mov rbx, [rax + rdi*8]
  lea rax, [nodes]
  mov rsi, [rax + rdi*8]
  LOG "cpu", DEC edi, ": pc ", HEX32 dword [rbx + r3k_t.fetch_pc], "  now ", \
      DEC qword [rbx + r3k_t.now]
  test r12d, r12d
  jz .nl
  mov ecx, [rbx + r3k_t.cop0 + R3K_C0_STATUS*4]
  mov r8d, [rbx + r3k_t.cop0 + R3K_C0_CAUSE*4]
  mov r9d, [rbx + r3k_t.cop0 + R3K_C0_EPC*4]
  mov r10d, [rbx + r3k_t.cop0 + R3K_C0_BADVADDR*4]
  LOG "  instret ", DEC qword [rbx + r3k_t.stat_instret], NL, "  sr ", HEX32 ecx, " cause ", \
      HEX32 r8d, " epc ", HEX32 r9d, " badva ", HEX32 r10d, " isrc ", \
      HEX32 dword [rsi + node_t.isrc]
  ; r0..r31, 4 per line
  xor esi, esi
.reg:
  test esi, 3
  jnz .same
  call log_nl
.same:
  mov ecx, [rbx + r3k_t.regs + rsi*4]
  LOG "  r", DEC esi, "=", HEX32 ecx
  inc esi
  cmp esi, 32
  jb .reg
  ; FCR31 and f0..f31, 4 per line
  LOG NL, "  fcr31 ", HEX32 dword [rbx + r3k_t.fcr31]
  xor esi, esi
.fgr:
  test esi, 3
  jnz .fsame
  call log_nl
.fsame:
  mov ecx, [rbx + r3k_t.fgr + rsi*4]
  LOG "  f", DEC esi, "=", HEX32 ecx
  inc esi
  cmp esi, 32
  jb .fgr
  ; EntryHi, then the TLB (hi:lo), 4 per line
  cmp qword [g_fx_ctx], 0                         ; (the fast core's: the r3k_t has it when asked for)
  je .tlb_here
  mov rcx, rbx
  call r3k_fx_tlb
.tlb_here:
  mov ecx, [rbx + r3k_t.cop0 + R3K_C0_ENTRYHI*4]
  LOG NL, "  entryhi ", HEX32 ecx
  xor esi, esi
.tlb:
  test esi, 3
  jnz .tsame
  LOG NL, " "
.tsame:
  mov ecx, [rbx + r3k_t.tlb_hi + rsi*4]
  mov r8d, [rbx + r3k_t.tlb_lo + rsi*4]
  LOG " ", HEX32 ecx, ":", HEX32 r8d
  inc esi
  cmp esi, 64
  jb .tlb
  ; the micro-TLB and the fetch window
  ; the D-cache entries (tag:data) of the 8 words at sp + 0x30.. (debugging the PROM's
  ; isolated-stack cache test)
  LOG NL, "  utlb ", HEX32 dword [rbx + r3k_t.utlb_hi], ":", HEX32 dword [rbx + r3k_t.utlb_lo], \
      " ", HEX32 dword [rbx + r3k_t.utlb_hi + 4], ":", HEX32 dword [rbx + r3k_t.utlb_lo + 4], \
      "  if_page_va ", HEX32 dword [rbx + r3k_t.if_page_va], NL, "  D-cache at sp: "
  xor esi, esi
.dc:
  mov eax, [rbx + r3k_t.regs + 29*4]
  lea eax, [rax + rsi*4 + 0x30]
  and eax, [rbx + r3k_t.dcache_mask]
  mov rdx, [rbx + r3k_t.dcache]
  lea rdi, [rdx + rax*2]
  LOG HEX32 dword [rdi], ":", HEX32 dword [rdi + 4], " "
  inc esi
  cmp esi, 8
  jb .dc
.nl:
  call log_nl
  BACK 40, rbx, rsi, rdi, r12

; eax = exc_trace(ecx = CPU number): -E.  If the CPU's fetch pc has just become an exception
; vector, log "exc cpuN now N vec V epc E cause C badva B sr S sp P k1 K ra R".  eax = 1 if that
; exception's EPC is -X's (stop the run), else 0.
exc_trace:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov edi, ecx
  lea rax, [cpus]
  mov rbx, [rax + rdi*8]
  mov eax, [rbx + r3k_t.fetch_pc]
  and eax, ~0x7f
  mov ecx, eax                                    ; ecx = the vector if in its first 16 bytes
  mov edx, [rbx + r3k_t.fetch_pc]
  sub edx, eax
  cmp edx, 16
  jae .none
  cmp eax, 0x80000080
  je .vec
  cmp eax, 0x80000000
  jne .none
.vec:
  lea rdx, [exc_lastpc]
  cmp ecx, [rdx + rdi*4]                          ; still the same entry
  mov [rdx + rdi*4], ecx
  je .out
  jmp .log
.none:
  lea rdx, [exc_lastpc]
  and dword [rdx + rdi*4], 0
  jmp .out
.log:
  mov esi, ecx
  mov ecx, [rbx + r3k_t.cop0 + R3K_C0_EPC*4]
  mov r8d, [rbx + r3k_t.cop0 + R3K_C0_CAUSE*4]
  mov r9d, [rbx + r3k_t.cop0 + R3K_C0_BADVADDR*4]
  mov r10d, [rbx + r3k_t.cop0 + R3K_C0_STATUS*4]
  mov r11d, [rbx + r3k_t.regs + 29*4]
  LOG "exc cpu", DEC edi, "  now ", DEC qword [rbx + r3k_t.now], " vec ", HEX32 esi, " epc ", \
      HEX32 ecx, " cause ", HEX32 r8d, " badva ", HEX32 r9d, "  sr ", HEX32 r10d, " sp ", \
      HEX32 r11d, " k1 "
  mov ecx, [rbx + r3k_t.regs + 27*4]
  mov r8d, [rbx + r3k_t.regs + 31*4]
  LOG HEX32 ecx, " ra ", HEX32 r8d, NL
  mov eax, [rbx + r3k_t.cop0 + R3K_C0_EPC*4]
  cmp dword [opt_xepc], 0
  je .out
  cmp eax, [opt_xepc]
  jne .out
  mov eax, 1
  jmp .ret
.out:
  xor eax, eax
.ret:
  BACK 32, rbx, rsi, rdi

; ── SCSI images ─────────────────────────────────────────────────────────────────────────────────

; eax = attach_image(rcx = -D's "C,ID,FILE"): map the file, give it to the SCSI target model as a
; disk.  0 on success.  A file that can't be opened is fatal.  (-R's: host/media.asm)
attach_image:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 64
  mov rbx, rcx
  movzx esi, byte [rbx]                           ; controller
  sub esi, '0'
  cmp esi, 1
  ja .bad
  cmp byte [rbx + 1], ','
  jne .bad
  movzx edi, byte [rbx + 2]                       ; target
  sub edi, '0'
  cmp edi, 7
  ja .bad
  cmp byte [rbx + 3], ','
  jne .bad
  lea r13, [rbx + 4]                              ; the file
  mov r12d, [opt_cow]                             ; -o: read only, mapped copy-on-write
  mov rcx, r13
  mov edx, 0xc0000000                             ; GENERIC_READ | GENERIC_WRITE
  test r12d, r12d
  jz .open
  mov edx, 0x80000000                             ; GENERIC_READ
  or dword [opt_cow], 2                           ; (it has a disk: parse_args)
.open:
  mov r8d, 1                                      ; FILE_SHARE_READ
  xor r9d, r9d
  mov qword [rsp + 32], 3                         ; OPEN_EXISTING
  mov qword [rsp + 40], 0x80
  mov qword [rsp + 48], 0
  call CreateFileA
  cmp rax, -1
  je .noimage
  mov rbx, rax                                    ; file handle (the token isn't needed now)
  mov rcx, rbx
  lea rdx, [rsp + 56]
  call GetFileSizeEx
  mov rcx, rbx
  xor edx, edx
  mov r8d, 4                                      ; PAGE_READWRITE
  test r12d, r12d
  jz .map
  mov r8d, 8                                      ; PAGE_WRITECOPY
.map:
  xor r9d, r9d
  mov qword [rsp + 32], 0
  mov qword [rsp + 40], 0
  call CreateFileMappingA
  test rax, rax
  jz .noimage
  mov rcx, rax
  mov edx, 2                                      ; FILE_MAP_WRITE
  test r12d, r12d
  jz .view
  mov edx, 1                                      ; FILE_MAP_COPY
.view:
  xor r8d, r8d
  xor r9d, r9d
  mov qword [rsp + 32], 0
  call MapViewOfFile
  test rax, rax
  jz .noimage
  mov ecx, esi
  mov edx, edi
  mov r8d, 1                                      ; a disk
  mov r9, rax
  mov rax, [rsp + 56]
  mov [rsp + 32], rax                             ; size
  call sdev_attach
  xor eax, eax
  jmp .out
.noimage:
  call GetLastError
  LOG "b2r: cannot open the disk image ", STR r13, NL
  mov ecx, eax
  call log_why
  mov ecx, 2
  call ExitProcess
.bad:
  LOG "b2r: -D takes C,ID,FILE", NL
  mov eax, 1
.out:
  BACK 64, rbx, rsi, rdi, r12, r13

; ── the IO board's NVRAM file and the SmartWatch's start time ───────────────────────────────────

; nvram_where(): rcx = the NVRAM's bytes, edx = how many: the IO3's 2048, or the IO4's 4096.
; Keeps the other registers.
nvram_where:
  lea rcx, [g_nvram]
  mov edx, 2048
  cmp dword [g_family], FAMILY_IP19
  jb .ret
  lea rcx, [g_io4_nvram]
  mov edx, 4096
.ret:
  ret

; nvram_load(): read opt_nvram into the NVRAM if the file exists
nvram_load:
  push rbx
  push rsi
  push rdi
  sub rsp, 48
  mov rcx, [opt_nvram]
  call os_read_file
  lea rcx, [rax - 1]
  cmp rcx, -3                                     ; (0: there is none; -1: it can't be read)
  ja .done
  mov r8, rdx
  call nvram_where
  mov rdi, rcx
  mov rcx, r8
  cmp rcx, rdx
  cmova rcx, rdx
  mov rsi, rax
  rep movsb
  mov rcx, rax
  call os_vfree
.done:
  BACK 48, rbx, rsi, rdi

; mlog_write(): --mouse-log FILE: host mode's timeline (sys/mouse.asm "the timeline") to FILE, for
; tools/mouselog.py: a 64-byte header ("MLOG", version 1, the record count, the TSC and the QPC when
; the option was read and now, the QPC's rate: the TSC's rate from them), then the records, 32 bytes
; each.  Nothing without the option.
mlog_write:
  push rbx
  sub rsp, 64
  cmp qword [g_mlog], 0
  je .done
  lea rbx, [mlog_hdr]
  mov dword [rbx], 'MLOG'
  mov dword [rbx + 4], 1
  mov rax, [g_mlog_n]
  mov [rbx + 8], rax
  mov rax, [mlog_tsc0]
  mov [rbx + 16], rax
  rdtsc
  shl rdx, 32
  or rax, rdx
  mov [rbx + 24], rax
  mov rax, [mlog_qpc0]
  mov [rbx + 32], rax
  lea rcx, [rbx + 40]
  call QueryPerformanceCounter
  mov rax, [qpc_freq]
  mov [rbx + 48], rax
  mov rcx, [opt_mlog]
  mov edx, 0x40000000                             ; GENERIC_WRITE
  xor r8d, r8d
  xor r9d, r9d
  mov qword [rsp + 32], 2                         ; CREATE_ALWAYS
  mov qword [rsp + 40], 0x80
  mov qword [rsp + 48], 0
  call CreateFileA
  cmp rax, -1
  je .done
  mov rbx, rax
  mov rcx, rbx
  lea rdx, [mlog_hdr]
  mov r8d, 64
  lea r9, [rsp + 56]
  mov qword [rsp + 32], 0
  call WriteFile
  mov rcx, rbx
  mov rdx, [g_mlog]
  mov r8, [g_mlog_n]
  shl r8d, 5
  lea r9, [rsp + 56]
  mov qword [rsp + 32], 0
  call WriteFile
  mov rcx, rbx
  call CloseHandle
.done:
  BACK 64, rbx

; nvram_save(): write the NVRAM to opt_nvram
nvram_save:
  push rbx
  sub rsp, 64
  mov rcx, [opt_nvram]
  mov edx, 0x40000000                             ; GENERIC_WRITE
  xor r8d, r8d
  xor r9d, r9d
  mov qword [rsp + 32], 2                         ; CREATE_ALWAYS
  mov qword [rsp + 40], 0x80
  mov qword [rsp + 48], 0
  call CreateFileA
  cmp rax, -1
  je .done
  mov rbx, rax
  call nvram_where
  mov r8d, edx
  mov rdx, rcx
  mov rcx, rbx
  lea r9, [rsp + 56]
  mov qword [rsp + 32], 0
  call WriteFile
  mov rcx, rbx
  call CloseHandle
.done:
  BACK 64, rbx

; clock_start(): the SmartWatch starts at the host's UTC, taken into 1999 by rtc_init (sys/ds1216.asm
; "The year"): IRIX takes the clock as GMT, and shows the zone in the disk's /etc/TIMEZONE
; (docs/ds1216.md).  -h gives the start instead (YYYYMMDDhhmm UTC, taken into 1999 the same way;
; 2026-11-16): without the window the clock then runs on
; CPU 0's cycles from the same moment every run, so a measured run's guest work doesn't depend on
; when it ran (the SPEC load's guest ran 8.5% more instructions one evening than the afternoon
; before: the guest's time-of-day work, cron and the like)
clock_start:
  sub rsp, 56
  mov rax, [opt_clock]
  test rax, rax
  jnz .fixed
  lea rcx, [systime]
  call GetSystemTime
  jmp .have
.fixed:                                           ; YYYYMMDDhhmm → systime's fields
  xor edx, edx
  mov ecx, 100
  div rcx
  mov [systime + 10], dx                          ; wMinute
  xor edx, edx
  div rcx
  mov [systime + 8], dx                           ; wHour
  xor edx, edx
  div rcx
  mov [systime + 6], dx                           ; wDay
  xor edx, edx
  div rcx
  mov [systime + 2], dx                           ; wMonth
  mov [systime + 0], ax                           ; wYear
  mov word [systime + 12], 0                      ; wSecond
  mov word [systime + 14], 0                      ; wMilliseconds
.have:
  movzx ecx, word [systime + 0]                   ; wYear
  movzx edx, word [systime + 2]                   ; wMonth
  movzx r8d, word [systime + 6]                   ; wDay
  movzx eax, word [systime + 8]                   ; wHour
  shl eax, 16
  movzx r9d, word [systime + 10]                  ; wMinute
  shl r9d, 8
  or r9d, eax
  movzx eax, word [systime + 12]                  ; wSecond
  or r9d, eax
  movzx eax, word [systime + 14]                  ; wMilliseconds
  xor r10d, r10d
  push rdx
  xor edx, edx
  mov r10d, 10
  div r10d
  pop rdx
  mov [rsp + 32], eax                             ; hundredths
  call rtc_init
  add rsp, 56
  ret

; ── each RealityEngine pipe ─────────────────────────────────────────────────────────────────────
; What the host does for each in turn (EACH_PIPE calls these: rbp = the pipe)

; pipe_conf(): the options the pipe has of its own, before mpg_init reads them: --rms, its RM
; boards, --rmtype, their type, and then the video format of the DG2 EEPROM, one the display takes
; with those: --size's size, or else --vof's file
pipe_conf:
  push rbx
  sub rsp, 32
  mov ebx, [g_pipe_no]
  lea rax, [opt_rms]
  mov ecx, [rax + rbx*4]
  test ecx, ecx
  jz .rms_set                                     ; (not said: one)
  call recfg_rms
.rms_set:
  lea rax, [opt_rmt]
  mov ecx, [rax + rbx*4]
  test ecx, ecx
  jz .rmt_set                                     ; (not said: RM4)
  call recfg_rmt
.rmt_set:
  lea rax, [opt_size]
  mov eax, [rax + rbx*4]
  test eax, eax
  jnz .size
  lea rax, [opt_vof]
  mov rbx, [rax + rbx*8]
  test rbx, rbx
  jz .out
  cmp byte [rbx], 0
  je .out                                         ; ("--vof ,FILE": pipe 0 has none)
  mov rcx, rbx
  call load_file
  test rax, rax
  lea rcx, [s_novof]
  jz .bad
  mov rcx, rax
  call vof_body
  test rax, rax
  lea rcx, [s_vofform]
  jz .bad
  mov [g_vof_body], rax
  mov rcx, rdx                                    ; (its file info)
  call vof_fits
  test eax, eax
  jnz .out
  and qword [g_vof_body], 0
  lea rcx, [s_voffit]
.bad:
  call log_str
  LOG STR rbx, NL
.out:
  BACK 32, rbx
.size:
  mov ebx, eax
  movzx ecx, ax
  shr eax, 16
  mov edx, eax
  cmp ecx, DESK_MINW
  jb .no_size
  cmp edx, DESK_MINH
  jb .no_size
  call vof_room
  test eax, eax
  jz .no_size
  mov [g_vof_size], ebx
  jmp .out
.no_size:
  movzx ecx, bx
  LOG "b2r: --size: not from 640x480 up to what these raster managers show (--rms 2 or 4 ", \
      "show more), so 1280x1024 instead of ", DEC ecx, "x"
  shr ebx, 16
  LOG DEC ebx, NL
  jmp .out

; pipe_threads(): -H: the pipe on a thread of its own, and unless -1 each GE on one (gfx/gework.asm)
pipe_threads:
  sub rsp, 40
  call pipe_start
  test eax, eax
  jz .out
  cmp dword [opt_gw1], 0
  jne .out
  call pipe_workers
.out:
  add rsp, 40
  ret

; pipe_dumps(): -W and -F, at the end: the pipe's screen and its frame buffer
pipe_dumps:
  sub rsp, 40
  call page_last
  mov rcx, [opt_wbmp]
  test rcx, rcx
  jz .nowbmp
  call pipe_path
  mov rcx, rax
  call vk_dump_bmp
.nowbmp:
  mov rcx, [opt_fb]
  test rcx, rcx
  jz .nofb
  call pipe_path
  mov rcx, rax
  call vk_dump_fb
.nofb:
  add rsp, 40
  ret

; mpg_waits() -> eax != 0: a pipe's MPG has something pending (sys/mpg.asm mpg_pending)
; pipes_busy() -> eax != 0: a pipe's thread has work (gfx/pipe.asm pipe_busy)
; busy_others() -> eax: with the CPUs on threads, how many threads keep a processor of the host busy
; besides theirs: the system thread while it goes round without a wait, a pipe's while it is awake
; retrace_due() -> rax: the first of the pipes' next retraces (sys/mpg.asm mpg_vsync_due), a device
; clock, all ones for none
mpg_waits:
  sub rsp, 40
  and dword [each_n], 0
  EACH_PIPE .pipe
  mov eax, [each_n]
  add rsp, 40
  ret
.pipe:
  sub rsp, 40
  call mpg_pending
  or [each_n], eax
  add rsp, 40
  ret
pipes_busy:
  sub rsp, 40
  and dword [each_n], 0
  EACH_PIPE .pipe
  mov eax, [each_n]
  add rsp, 40
  ret
.pipe:
  sub rsp, 40
  call pipe_busy
  or [each_n], eax
  add rsp, 40
  ret
busy_others:
  sub rsp, 40
  xor eax, eax
  cmp [sys_again], eax
  setne al
  mov [each_n], eax
  EACH_PIPE .pipe
  mov eax, [each_n]
  add rsp, 40
  ret
.pipe:
  sub rsp, 40
  call pipe_awake
  add [each_n], eax
  add rsp, 40
  ret
retrace_due:
  sub rsp, 40
  or qword [each_at], -1
  EACH_PIPE .pipe
  mov rax, [each_at]
  add rsp, 40
  ret
.pipe:
  sub rsp, 40
  call mpg_vsync_due
  cmp rax, [each_at]
  jae .later
  mov [each_at], rax
.later:
  add rsp, 40
  ret

; skip_hold(): g_skip_hold for this round (sys/idle.asm idle_skip, sys/fxidle.asm fxi_skip).  On
; cycle time with the pipe on its own thread (-H given with -f, or -M before the CPUs' threads take
; over), while the pipe has work in flight, an idle CPU runs its quanta instead of having its clock
; moved on, so that an idle guest's time doesn't race past the pipe's work: its completions would
; land that much later in guest time (docs/timing.md, R3; -M's system thread has the same test,
; .sys_again).  The same on cycle time for a question to the shared folders' server, which is a
; thread too (host/link.asm link_pending).  Clobbers the volatile registers.
skip_hold:
  xor eax, eax
  cmp dword [g_dev_host], 0
  jne .set
  sub rsp, 40
  call link_pending
  mov [rsp + 32], eax
  cmp dword [skip_guard], 0
  je .link
  call pipes_busy
  or [rsp + 32], eax
  call mpg_waits
  or [rsp + 32], eax
.link:
  mov eax, [rsp + 32]
  add rsp, 40
.set:
  mov [g_skip_hold], eax
  ret

; pits_due() -> rax: the first of the CPUs' 8254s' next timer edges on host time (sys/i8254.asm
; pit_due), a device clock, all ones for none
pits_due:
  push rbx
  push rsi
  sub rsp, 40
  mov rsi, -1
  xor ebx, ebx
.node:
  lea rax, [nodes]
  mov rcx, [rax + rbx*8]
  call pit_due
  cmp rax, rsi
  cmovb rsi, rax
  inc ebx
  cmp ebx, [g_ncpus]
  jb .node
  mov rax, rsi
  BACK 40, rbx, rsi

; ── the Onyx's cache mode and resets ───────────────────────────────────────────────────────────

; onyx_mode(), before every round: the Onyx's cache mode ends (r4k_cache_mode) when CPU 0 has run from
; memory for FAST_ROUNDS rounds in a row: the IP19 PROM runs uncached in place to its end, and with its
; data in the caches alone, and then jumps to the IO4 PROM's loader in memory (0x81b00000, which goes on
; at 0xa800000001b00110).  From there on software counts on caches that the Ebus keeps coherent: flat
; memory.  Then the page JIT, as the IP17's.
; The IP25's R10000s have no cache mode: their memory is flat from the start, and what the PROM's tests
; see of the caches are arrays that only CACHE's index operations reach (r10k/r10kcache.asm).  The JIT
; starts for them at the same place.  The arrays go once an operating system's clock runs (ip19_os), not
; before, for the sake of diagnostics that run without one; from then on a CACHE stays in its block.
; And at that moment, on either board, IRIX's kernel gets the fix of its own code (sys/irixfix.asm
; irixfix_kernel): no program runs yet, and with -M the CPUs' threads start after this round's call.
onyx_mode:
  mov eax, [onyx_phase]
  test eax, eax
  jz .prom
  cmp eax, 2
  jb .arrays
  je .kernel
  ret
.prom:
  mov rax, [cpus]
  mov rcx, [rax + r4k_t.pc]
  mov edx, ecx                                    ; kseg0, or xkphys cached: in memory?
  and edx, 0x1fffffff
  cmp rdx, [g_ram_size]
  jae .not
  mov rdx, rcx
  sar rdx, 29
  cmp rdx, -4                                     ; 0xffffffff_80000000-9fffffff
  je .ram
  shr rcx, 32
  cmp ecx, 0xa8000000
  jne .not
.ram:
  inc dword [fast_wait]
  cmp dword [fast_wait], FAST_ROUNDS
  jb .ret
  push rbx
  push rsi
  sub rsp, 40
  mov dword [onyx_phase], 1
  cmp dword [g_family], FAMILY_IP25
  je .jit
  mov dword [onyx_phase], 2
  xor ebx, ebx
.cpu:
  lea rax, [cpus]
  mov rcx, [rax + rbx*8]
  xor edx, edx
  call r4k_cache_mode
  inc ebx
  cmp ebx, [g_ncpus]
  jb .cpu
.jit:
  mov esi, [opt_jit_at]                           ; (-T 0: no JIT)
  test esi, esi
  jz .out
  mov rcx, [g_r4k_ctx]
  cmp qword [rcx + r4k_ctx_t.jit], 0              ; (there since before a reset)
  jne .hot
  mov ecx, [g_ncpus]
  dec ecx
  imul rcx, rcx, R4KJIT_CPU
  add rcx, R4KJIT_BYTES
  mov rbx, rcx
  MEM_GET rcx, MEM_CODE | MEM_LARGE, "JIT's code"
  mov rcx, [g_r4k_ctx]
  cmp dword [opt_exact], 0                        ; soft block ends unless -y
  jne .exact
  mov qword [rcx + r4k_ctx_t.jit_soft], 1
.exact:
  mov rdx, rax
  mov r8, rbx
  mov r9d, esi
  call r4k_jit
.hot:                                             ; (r4k_jit's count is the attached CPU's)
  xor ebx, ebx
.hot1:
  lea rax, [cpus]
  mov rcx, [rax + rbx*8]
  mov [rcx + r4k_t.jhot], esi
  inc ebx
  cmp ebx, [g_ncpus]
  jb .hot1
.out:
  add rsp, 40
  pop rsi
  pop rbx
.ret:
  ret
.not:
  mov dword [fast_wait], 0
  ret
.arrays:
  sub rsp, 40
  call ip19_os
  add rsp, 40
  test eax, eax
  jz .ret
  push rbx
  sub rsp, 32
  mov dword [onyx_phase], 2
  xor ebx, ebx
.away:
  lea rax, [cpus]
  mov rcx, [rax + rbx*8]
  xor edx, edx
  call r4k_cache_mode
  inc ebx
  cmp ebx, [g_ncpus]
  jb .away
  mov rcx, [g_r4k_ctx]                            ; the blocks there are leave CACHE to the
  call r4k_flush                                  ; interpreter: they go, and every CPU's
  xor ebx, ebx                                    ; translation cache with them (r4k_sync)
.synced:
  lea rax, [cpus]
  mov rcx, [rax + rbx*8]
  call r4k_sync
  inc ebx
  cmp ebx, [g_ncpus]
  jb .synced
  add rsp, 32
  pop rbx
.kernel:
  sub rsp, 40
  call ip19_os
  test eax, eax
  jz .not_yet
  mov dword [onyx_phase], 3
  call ip19_irixfix_kernel
.not_yet:
  add rsp, 40
  ret

; onyx_reset(): a CPU wrote EV_KZRESET, between rounds: every CPU back at its reset vector with the
; PROM's cache mode, or its arrays, the decoded instructions of memory all stale (cache mode writes
; memory behind them; a block made without the arrays does nothing for a CACHE), and the boards' part
; (sys/ip19.asm ip19_reset)
onyx_reset:
  push rbx
  sub rsp, 32
  LOG "b2r: the machine is reset (EV_KZRESET)", NL
  and dword [fast_wait], 0
  and dword [onyx_phase], 0
  mov rcx, [g_r4k_ctx]
  xor edx, edx
  mov r8, [g_ram_size]
  call r4k_written
  xor ebx, ebx
.cpu:
  lea rax, [cpus]
  mov rcx, [rax + rbx*8]
  and dword [rcx + r4k_t.jhot], 0                 ; (its blocks do flat memory's loads and stores)
  call r4k_reset
  lea rax, [cpus]
  mov rcx, [rax + rbx*8]
  mov edx, 1
  call r4k_cache_mode
  inc ebx
  cmp ebx, [g_ncpus]
  jb .cpu
  call ip19_reset
  BACK 32, rbx

; ── main ────────────────────────────────────────────────────────────────────────────────────────

main:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 48
  call cpu_start                                  ; the host's CPU, before anything else (sys/hostcpu.asm)
  call wtext_start                                ; the texts in UTF-16 (sys/wtext.asm)
  mov ecx, 1                                      ; the emulator's memory (sys/mem.asm)
  call mem_start
  call ui_asked                                   ; no options, or --library: the interface
  test eax, eax                                   ; (ui/main.asm), which starts each machine as a
  jz .machine                                     ; process of its own
  lea rcx, [crash_rest]
  call SetUnhandledExceptionFilter
  call ui_main
  mov ecx, eax
  call ExitProcess
.machine:
  mov ecx, 1                                      ; a crash says where before the process goes
  lea rdx, [crash_handler]
  call AddVectoredExceptionHandler
  call con_there
  call sys_select                                 ; --system and the rest (sys/machine.asm): the
                                                  ; board, its CPUs, clock and RAM, or the run ends
  cmp dword [g_family], FAMILY_IP19               ; the boards' arrays
  jae .onyx_arrays
  MEM_ARRAYS mpbus, 0, "boards' arrays"
  jmp .arrays
.onyx_arrays:
  MEM_ARRAYS onyx, 0, "boards' arrays"
.arrays:
  call host_clock
  mov rcx, [g_ram_size]
  MEM_GET rcx, MEM_RAM | MEM_LARGE, "guest RAM"
  mov [g_ram], rax
  mov [ram_large], edx
  call pipe_new                                   ; RealityEngine pipe 0: this thread's rbp, from
                                                  ; here on (nothing here uses rbp otherwise)
  call parse_args
  test eax, eax
  jz .args_ok
  lea rcx, [s_usage]
  lea rdx, [s_pipecpus]
  cmp eax, 2
  cmove rcx, rdx
  lea rdx, [s_nocow]
  cmp eax, 3
  cmove rcx, rdx
  lea rdx, [s_pipes3]
  cmp eax, 4
  cmove rcx, rdx
  lea rdx, [s_asoonly]
  cmp eax, 5
  cmove rcx, rdx
  LOG STR rcx, NL, FLUSH
  mov ecx, 2
  call ExitProcess
.args_ok:
  call ctl_init
  cmp dword [ram_large], 0
  je .small_ram
  LOG "b2r: 2 MiB pages for the guest's RAM, the CPUs, the decoded pages and the JIT", NL
.small_ram:
  ; the boot PROM, big-endian bytes → host-native words (r3k.inc section 2)
  mov rcx, [opt_prom]
  call load_file
  test rax, rax
  jnz .prom_ok
  LOG "b2r: cannot read the PROM image ", STR qword [opt_prom], NL, FLUSH
  mov ecx, 2
  call ExitProcess
.prom_ok:
  mov [g_prom], rax
  lea rcx, [rdx - 1]
  test rdx, rcx
  jnz .badprom
  cmp rdx, PA_PROM_WINDOW
  ja .badprom
  mov [g_prom_mask], ecx
  cmp dword [g_family], FAMILY_IP19               ; (the IP19's image has each word's bytes in the
  je .prom19                                      ; host's order already: docs/ip19.md "The PROM"; so
  ja .e2_done                                     ; has the IP25's, which has no E2PROM)
  mov rcx, rdx
  shr rcx, 2
.swap:
  mov r8d, [rax]
  bswap r8d
  mov [rax], r8d
  add rax, 4
  dec rcx
  jnz .swap
  jmp .e2
.prom19:
  mov rcx, rax
  call ip19_prom_fix
.e2:
  ; the IP17's E2PROM: raw bytes, the R4000's boot-mode stream (sys/ip17.asm ip17_config); the
  ; IP19's, whose image has its wires crossed (sys/ip19.asm ip19_earom)
  cmp dword [g_family], FAMILY_IP17
  jb .e2_done
  lea rdi, [s_e2prom_def]
  lea rax, [s_e2prom_19]
  cmovne rdi, rax
  mov rax, [opt_e2prom]
  test rax, rax
  cmovnz rdi, rax
  mov rcx, rdi
  call load_file
  test rax, rax
  jnz .e2_ok
  LOG "no E2PROM image (the R4000's boot-mode stream: built-in default): ", STR rdi, NL
  xor eax, eax
  xor edx, edx
  cmp dword [g_family], FAMILY_IP19
  jne .e2_done
.e2_ok:
  cmp dword [g_family], FAMILY_IP19
  jne .e2_set
  mov rcx, rax                                    ; (0: no image, the values built in)
  call ip19_earom
  mov edx, 64
.e2_set:
  mov [g_e2prom], rax
  mov [g_e2prom_size], edx
.e2_done:
  ; the IO3 PROM, raw bytes (ioboard.asm reads it as four byte-wide chips); the IO4's
  mov rcx, [opt_ioprom]
  call load_file
  test rax, rax
  jnz .io_ok
  LOG "b2r: no IO3 PROM image (continuing without it): ", STR qword [opt_ioprom], NL
  jmp .io_done
.io_ok:
  cmp dword [g_family], FAMILY_IP19
  jb .io3
  mov rcx, rax
  call io4_flash_load
  jmp .io_done
.io3:
  mov [g_ioprom], rax
  mov [g_ioprom_size], edx
.io_done:
  ; the RealityEngine (sys/mpg.asm): only with a GE8 EEPROM image
  mov rcx, [opt_ge8prom]
  test rcx, rcx
  jz .ge8_done
  call load_file
  test rax, rax
  jnz .ge8_ok
  LOG "b2r: cannot read the GE8 EEPROM image (no RealityEngine): ", STR qword [opt_ge8prom], NL
  jmp .ge8_done
.ge8_ok:
  mov [g_ge8prom], rax
  mov [g_ge8prom_size], edx
  ; the Onyx's is a RealityEngine2, whose image is GE10prom.u: protocol 13 in its fourth word, which
  ; the IO4 PROM and IRIX ask for there (docs/ip19.md); GE8prom.u's is 12
  xor edx, edx
  cmp dword [g_family], FAMILY_IP19
  setae dl
  mov [g_fcg], edx
  xor r8d, r8d
  cmp word [rax + 14], 13 << 8                    ; (big-endian)
  sete r8b
  cmp edx, r8d
  je .pipes
  lea rcx, [s_ge8kind]
  lea r9, [s_ge10kind]
  test edx, edx
  cmovnz rcx, r9
  LOG STR rcx, STR qword [opt_ge8prom], NL, FLUSH
  mov ecx, 2
  call ExitProcess
.pipes:                                           ; --pipes N: the other pipes' blocks, and pipe
  mov eax, [opt_pipes]                            ; 0's in rbp again
  cmp [g_npipes], eax
  jae .pipes_made
  call pipe_new
  jmp .pipes
.pipes_made:
  mov rbp, [g_pipes]
  EACH_PIPE pipe_conf                             ; --rms, --rmtype, --vof
.ge8_done:
  EACH_PIPE mpg_init
  cmp qword [g_ge8prom], 0
  je .vk_done
  cmp dword [g_vk_none], 0
  jne .vk_there
  call vk_there                                   ; (gfx/vkload.asm: B2R starts without Vulkan's DLL)
  test eax, eax
  jz .vk_missing
.vk_there:
  call screen_init                                ; the RealityEngines' displays
  test eax, eax
  jnz .vk_fail
  cmp dword [g_vk_quiet], 0                       ; (-N: nobody is there to read it)
  jne .untold
  lea rax, [dlg_gone]
  mov [g_vk_told], rax
.untold:
  mov dword [gfx_on], 1
  call gfx_rates                                  ; the desktop's refresh: presents, -b
  cmp dword [g_vk_none], 0
  jne .vk_done
  cmp dword [g_gl_ok], 0                          ; venice HLE can't draw what is made of vertices on
  jne .gl_there                                   ; this driver (the log has said so: gfx/vk.asm
  cmp dword [g_hle], 0                            ; gl_none): venice JIT then, which takes no more
  je .gl_there                                    ; than compute shaders
  and dword [g_hle], 0
  LOG "b2r: so SGI's microcode draws (--jit), which is slower", NL
.gl_there:
  cmp dword [opt_vt], 0                           ; -2: Vulkan on a thread of its own, before
  je .vk_done                                     ; anything draws (gfx/vkthread.asm)
  EACH_PIPE vt_start
  jmp .vk_done
.vk_missing:
  LOG "b2r: this PC has no Vulkan, which a RealityEngine (-G) needs: it is part of the ", \
      "graphics driver", NL, FLUSH
  cmp dword [g_vk_quiet], 0                       ; (-N: nobody is there to read it)
  jne .vk_end
  xor ecx, ecx
  lea rdx, [w_novkdll]
  lea r8, [w_b2r]
  mov r9d, 0x10                                   ; MB_ICONERROR
  call MessageBoxW
.vk_end:
  mov ecx, 2
  call ExitProcess
.vk_fail:                                         ; (the pipes' drawing would call it all the same:
  ; until 2026-12-11 the run went on to that, and died of it)
  mov eax, [g_vk_bad]
  add eax, 2                                      ; VK_ERROR_OUT_OF_DEVICE_MEMORY, _OUT_OF_HOST_MEMORY
  cmp eax, 1
  ja .vk_cant
  LOG "b2r: there is too little free graphics memory for a RealityEngine (-G), which takes ", \
      "400 MB a display, and more: end other programs that draw", NL, FLUSH
  jmp .vk_end
.vk_cant:
  LOG "b2r: the graphics card or its driver can't draw a RealityEngine (-G): that takes ", \
      "Vulkan 1.3 with 64-bit and 16-bit integers in shaders. A newer driver may help", NL, FLUSH
  jmp .vk_end
.vk_done:
  ; --aso: its sound's way (docs/aso.md "The sound on Windows"): with a window that is there to be
  ; looked at to the host's output, unless --sound says otherwise
  cmp dword [g_aso], 0
  jl .snd_done
  mov rcx, [opt_sound]
  test rcx, rcx
  jnz .snd_open
  lea rcx, [s_snone]
  cmp dword [gfx_on], 0
  je .snd_open
  mov eax, [g_vk_none]
  or eax, [g_vk_quiet]
  jnz .snd_open
  lea rcx, [s_sauto]
.snd_open:
  mov [opt_sound], rcx
  call snd_open
  test eax, eax
  jnz .snd_done
  LOG "b2r: --sound: auto, exclusive, mute, none or a file's name with a point in it, not ", \
      STR qword [opt_sound], NL, FLUSH
  mov ecx, 2
  call ExitProcess
.snd_done:
  ; -M: a host thread per CPU (docs/cpu-threads.md).  Needs -O; not with -g, -B or -E (they need
  ; one order, or every CPU between rounds).  With a RealityEngine the pipe goes on its own thread
  ; too (-H), so no CPU thread ever calls Vulkan.
  ; The default with several CPUs (2026-12-18, Ty), when the devices are on the host's time anyway
  ; (dev_start) and nothing asks for one thread: a run on cycle time stays repeatable.  (The IP17 has
  ; one CPU.)
  cmp dword [opt_mt], MT_DEFAULT
  jne .mt_asked
  and dword [opt_mt], 0
  cmp dword [g_ncpus], 1
  je .mt_checked
  cmp dword [opt_free], 0                         ; -f
  jne .mt_checked
  cmp dword [gfx_on], 0                           ; the window (--no-display's too), --ether, or
  jne .mt_hosted                                  ; sound on the host's output
  cmp dword [g_snd_out], 0
  jne .mt_hosted
  cmp qword [opt_ether], 0
  je .mt_checked
.mt_hosted:
  cmp dword [opt_fast], 0                         ; -a
  je .mt_checked
  cmp qword [g_mpg_trace], 0                      ; -g
  jne .mt_checked
  cmp dword [opt_break], 0                        ; -B
  jne .mt_checked
  cmp dword [opt_exc], 0                          ; -E
  jne .mt_checked
  cmp dword [opt_hthread], 0                      ; -u: the pipe on the CPUs' one thread
  je .mt_checked
  mov dword [opt_mt], 1
.mt_asked:
  cmp dword [opt_mt], 0
  je .mt_checked
  lea rcx, [s_mt_ip17]
  cmp dword [g_family], FAMILY_IP17
  je .mt_say
  cmp dword [opt_fast], 0
  je .mt_no
  cmp qword [g_mpg_trace], 0
  jne .mt_no
  cmp dword [opt_break], 0
  jne .mt_no
  cmp dword [opt_exc], 0
  jne .mt_no
  cmp dword [g_family], FAMILY_IP19               ; (the Onyx's threads: on host time only)
  jb .mt_ok
  cmp dword [opt_free], 0
  je .mt_ok
  lea rcx, [s_mt_free]
  jmp .mt_say
.mt_ok:
  mov dword [opt_hthread], 1
  jmp .mt_checked
.mt_no:
  lea rcx, [s_mt_no]
.mt_say:
  call log_str
  call log_nl
  and dword [opt_mt], 0
.mt_checked:
  ; -H: the pipe on its own thread (docs/re-threads.md), not with the MPG trace (-g), which
  ; records both sides in one order
  cmp dword [opt_hthread], 0
  je .ht_done
  cmp qword [g_ge8prom], 0
  je .ht_done
  cmp qword [g_mpg_trace], 0
  je .ht_go
  cmp dword [opt_hthread], 2                      ; (said only to an -H on the command line:
  jne .ht_done                                    ; it is the default)
  LOG "b2r: -H ignored: the MPG trace (-g) needs the pipe on the CPUs' thread", NL
  jmp .ht_done
.ht_go:
  mov dword [skip_guard], 1                       ; (skip_hold: the pipe has its own thread)
  lea rax, [mpg_service]
  mov [g_pipe_svc], rax
  cmp dword [gfx_on], 0
  je .ht_noframe
  lea rax, [gfx_frame]
  mov [g_pipe_frame], rax
.ht_noframe:
  call mt_place                                   ; one logical processor per core (sys/mt.asm)
  EACH_PIPE pipe_threads
  cmp dword [opt_mt], 0                           ; the FIFO stores to the pipe thread in batches,
  je .ht_batches                                  ; the rest after each round's runs (.ran).  With
  cmp dword [g_family], FAMILY_IP19               ; the CPUs on threads each gathers its own and
  jb .ht_done                                     ; gives them to the ring together, published once
.ht_batches:                                      ; (sys/ip19.asm "The write gatherers", sys/mt.asm
  mov dword [g_pipe_pub], PIPE_PUB                ; "Gathered stores"); what the Power Series' don't
.ht_done:                                         ; gather is published as it is made
  ; the CPUs
  cmp dword [g_family], FAMILY_IP19
  jb .boards
  call ip19_setup                                 ; (the Onyx's slots and bus clock first)
.boards:
  xor ebx, ebx
.build:
  mov ecx, ebx
  call build_cpu
  inc ebx
  cmp ebx, [g_ncpus]
  jb .build
  cmp dword [g_family], FAMILY_IP19
  jb .io_board
  call sc_reset                                   ; (and the rest of it)
  call io4_reset
.io_board:
%if BOARD_LANCE
  cmp dword [opt_mac_set], 0                      ; --mac: the Ethernet ID PROM's address, or
  je .mac_board                                   ; the board's own (sys/lance.asm)
  lea rcx, [opt_mac]
  call lance_set_mac
  jmp .mac_done
.mac_board:
  call lance_board_mac
.mac_done:
  mov rcx, [opt_ether]                            ; --ether: the LANCE on a host adapter's wire,
  test rcx, rcx                                   ; or the run ends (the reason is in the log)
  jz .ether_done
  call lance_attach
  test eax, eax
  jz .ether_done
  mov ecx, 2
  call ExitProcess
.ether_done:
%endif
  call nvram_load
  call clock_start
  call media_start                                ; -R's folders made CDs
  call nfs_start                                  ; (a disk that is set up asks for the shared
  call ctl_start                                  ; folders whether there are any or not)
  call page_start                                 ; --home: the interface sees it from here on
  call input_init
  call sys_banner                                  ; "b2r 0.1.0: 4D/480 (IP15), 8 CPUs ..."
  lea rcx, [s_v3]
  lea rdx, [s_v4]
  cmp dword [cpu_tier], CPU_V4
  cmove rcx, rdx
  ; "b2r: host CPU ..., with AVX-512"
  LOG "b2r: host CPU ", TEXT cpu_name, STR rcx, NL, FLUSH
  call pstat_init                                 ; (the performance counters' start)
  mov rcx, [opt_tl]
  test rcx, rcx
  jz .tl_done
  call pstat_tl_open
  test eax, eax
  jnz .tl_done
  LOG "pstat: no memory for the timeline (-L)", NL
.tl_done:
  lea rcx, [qpc_freq]
  call QueryPerformanceFrequency
  lea rcx, [t0]
  call QueryPerformanceCounter
  call dev_start
  cmp qword [nap_ev], 0                           ; on host time the CPUs' thread naps (dev_wait), and
  je .nap_set                                     ; the pipe's thread, if it has one, ends a nap with
  cmp qword [g_pipe_svc], 0                       ; what it has for the CPU side.  (Until 2026-12-19
  je .nap_set                                     ; this stood where the pipe's thread is made, before
  lea rax, [nap_end]                              ; there was an event, and never took place)
  mov [g_pipe_msgs], rax
.nap_set:

  ; ── the run loop ──
  xor r12d, r12d                                  ; rounds
.round:
  cmp dword [g_kfix_flush], 0                     ; an image is being loaded again in this run: its
  jne .fix_flush                                  ; entry page must come afresh (irixfix.asm)
.round2:
  cmp dword [g_family], FAMILY_IP17
  jb .r3k_fast
  ja .onyx
  ; the IP17's cache mode ends (r4k_cache_mode) when CPU 0 has had Status.BEV clear and its pc in kseg0 for
  ; FAST_ROUNDS rounds in a row: sash or the kernel, past the PROM's cache tests (as the R3000's
  ; fast switch: a PROM diagnostic setting RAM vectors for a moment doesn't last that long)
  mov rax, [cpus]
  cmp dword [rax + r4k_t.cmode], 0
  je .accurate4
  test dword [rax + r4k_t.cp0 + 8*R4K_C0_STATUS], R4K_SR_BEV
  jnz .c_not
  mov ecx, [rax + r4k_t.pc]
  sub ecx, 0x80000000
  cmp ecx, 0x20000000
  jae .c_not
  inc dword [fast_wait]
  cmp dword [fast_wait], FAST_ROUNDS
  jb .accurate4
  mov rcx, rax
  xor edx, edx
  call r4k_cache_mode
  ; the page JIT (r4kjit.asm; -T N as for the R3000, the same default) from here on: its blocks do
  ; flat memory's loads and stores, so not while cache mode lasts
  cmp dword [opt_jit_at], 0
  je .accurate4
  MEM_GET R4KJIT_BYTES, MEM_CODE | MEM_LARGE, "JIT's code"
  mov rcx, [g_r4k_ctx]
  cmp dword [opt_exact], 0                        ; soft block ends unless -y
  jne .exact
  mov qword [rcx + r4k_ctx_t.jit_soft], 1
.exact:
  mov rdx, rax
  mov r8, R4KJIT_BYTES
  mov r9d, [opt_jit_at]
  call r4k_jit
  mov rcx, [cpus]                                 ; and its words for the pipe go through its queue
  call ip17_posts                                 ; (sys/ip17.asm "Posted stores")
  jmp .accurate4
.c_not:
  and dword [fast_wait], 0
  jmp .accurate4
.r3k_fast:
  cmp dword [opt_fast], 0
  je .accurate
  cmp qword [g_fx_ctx], 0
  jne .on_fast
  mov rax, [cpus]                                 ; -O: CPU 0 has left the PROM's vectors and
  test dword [rax + r3k_t.cop0 + R3K_C0_STATUS*4], R3K_STATUS_BEV
  jnz .not_yet                                    ; runs from kseg0 RAM, for FAST_ROUNDS rounds
  mov eax, [rax + r3k_t.fetch_pc]                 ; in a row (GUESS: enough to pass over a PROM
  sub eax, 0x80000000                             ; diagnostic that sets RAM vectors for a
  cmp eax, 0x20000000                             ; moment; sash and the kernel stay)
  jae .not_yet
  inc dword [fast_wait]
  cmp dword [fast_wait], FAST_ROUNDS
  jb .accurate
  call fast_switch
  cmp qword [g_fx_ctx], 0
  je .accurate
.on_fast:                                         ; -M: the threads take over (below), on the host's time
  cmp dword [opt_mt], 0                           ; once the operating system has every CPU
  je .accurate
  call mt_ready
  test eax, eax
  jnz .mt_go
  jmp .accurate
.not_yet:
  and dword [fast_wait], 0
  jmp .accurate
.fix_flush:                                       ; (no CPU is in r3k_fx_run between rounds)
  and dword [g_kfix_flush], 0
  mov rcx, [g_fx_ctx]
  call r3k_fx_flush
  jmp .round2
.accurate4:                                       ; the IP17's round
  xor ebx, ebx
.run4:
  lea rax, [cpus]
  mov rcx, [rax + rbx*8]
  call ip17_count                                 ; (Count on the device clock while the 8254 is:
  lea rax, [cpus]                                 ; sys/ip17.asm)
  mov rcx, [rax + rbx*8]
  mov edx, [opt_quantum]
  mov r8, [rax]
  mov r8, [r8 + r4k_t.now]
  cmp r8, [opt_arm]
  jae .armed4
  mov edx, QUANTUM                                ; -A: not yet
.armed4:
  mov r8, rdx                                     ; (pstat: the run is timed; PS_TSC clobbers rdx)
  PS_TSC
  mov [ml_t0], rax
  mov rdx, r8
  call r4k_run
  call core_lap
  lea rax, [cpus]
  mov rcx, [rax + rbx*8]
  call ip17_after                                 ; (whether the guest worked in the run, for
  inc ebx                                         ; dev_wait's naps: sys/ip17.asm)
  cmp ebx, [g_ncpus]
  jb .run4
  jmp .ran_all
.onyx:                                            ; the Onyx's round: its CPUs' turns, each up to
  call onyx_mode                                  ; the same cycle (sys/ip19.asm ip19_run); with
  cmp dword [opt_mt], 0                           ; -M, once the guest's clock runs on the host's
  je .onyx1                                       ; (clock_look), a thread per CPU (.mt19_go)
  cmp dword [rtc_host], 0
  jne .mt19_go
.onyx1:
  call skip_hold                                  ; (its idle CPUs: loop_still, loop_look)
  PS_TSC                                          ; (pstat: timed as one run, all of them: an idle
  mov [ml_t0], rax                                ; CPU's turn is no longer than reading the TSC)
  xor ebx, ebx
.run19:
  mov edx, [opt_quantum]
  mov rax, [cpus]
  mov rax, [rax + r4k_t.now]
  cmp rax, [opt_arm]
  jae .armed19
  mov edx, QUANTUM                                ; -A: not yet
.armed19:
  mov ecx, ebx
  call ip19_run
  inc ebx
  cmp ebx, [g_ncpus]
  jb .run19
  call core_lap
  call ip19_reset_due                             ; (a CPU wrote EV_KZRESET)
  test eax, eax
  jz .ran_all
  call onyx_reset
  jmp .ran_all
.accurate:                                        ; the R3000s' round
  call skip_hold                                  ; (this round's: -f with the pipe's thread)
  xor ebx, ebx
.run:
  lea rax, [cpus]
  mov rcx, [rax + rbx*8]
  mov edx, [opt_quantum]
  mov r8, [rax]
  mov r8, [r8 + r3k_t.now]
  cmp r8, [opt_arm]
  jae .armed
  mov edx, QUANTUM                                ; -A: not yet
.armed:
  push rcx
  push rdx
  sub rsp, 32
  mov ecx, ebx
  cmp qword [g_fx_ctx], 0
  jne .fx_skip
  call idle_skip
  jmp .skip_asked
.fx_skip:
  call fxi_skip                                   ; -O: the fast core's idle (sys/fxidle.asm)
.skip_asked:
  add rsp, 32
  pop rdx
  pop rcx
  test eax, eax
  jz .go
  ; an idle CPU (sys/idle.asm, fxidle.asm): its clock moves on by the quantum without running
  ; it, the cycles counted as bubbles so that instret stays the count of instructions retired
  add [rcx + r3k_t.now], rdx
  add [rcx + r3k_t.stat_bubble], rdx
  inc qword [g_ps + ML_SKIPS]                     ; (pstat)
  jmp .ran
.go:
  mov r8, rdx                                     ; (pstat: the run is timed; PS_TSC clobbers rdx)
  PS_TSC
  mov [ml_t0], rax
  mov rdx, r8
  cmp qword [g_fx_ctx], 0
  jne .fx_go
  call r3k_run
  call core_lap
  mov ecx, ebx
  call idle_after
  jmp .ran
.fx_go:
  call r3k_fx_run                                 ; -O: the fast core
  call core_lap
  mov ecx, ebx
  call fxi_after
.ran:
  inc ebx
  cmp ebx, [g_ncpus]
  jb .run
.ran_all:
  CPU_HOLD
  EACH_PIPE pipe_publish                          ; (-H: the round's FIFO stores the pipe thread
  PS_TSC                                          ; hasn't been given, before any nap: pipe.asm
  mov [ml_t0], rax                                ; "Batches")  (pstat: the devices' step and the
                                                  ; ticks; dev_wait's own time apart)
  ; The device step, every round on both clocks (docs/timing.md, R1).  On host time the device
  ; clock moves every DEV_CYCLES of CPU 0 (dev_update), and dev_wait may nap every DEV_QUIET of
  ; those; on cycle time it is CPU 0's cycle, which every round moves.  Then on either clock
  ; whatever is due on it: each pipe's retrace (mpg_vsync) and the polls of the mouse and the
  ; keyboard, one every ms of the device clock (next_poll), so that the mouse's waits, counted in
  ; polls, are milliseconds in every mode (sys/mouse.asm).  The GE's hold and SCSI are on CPU 0's
  ; cycles, looked at below (mpg_service, io_tick).  (Until 2026-12-13 only host time had a
  ; device step: under -f the retrace and the polls came with the host side, every IO_CYCLES, and
  ; the retrace was rescheduled from that late look, 58.6 Hz on the IP17, 52.1 Hz at 40 MHz.)
  cmp dword [g_dev_host], 0
  je .due
  mov rax, [cpus]
  mov rax, [rax + r3k_t.now]
  cmp rax, [next_dev]
  jb .due                                         ; the device clock moves every DEV_CYCLES of
  add rax, DEV_CYCLES                             ; CPU 0
  mov [next_dev], rax
  inc dword [dev_steps]
  test dword [dev_steps], DEV_QUIET - 1
  jnz .dev
  PS_TSC
  mov [ml_t1], rax
  call dev_wait
  PS_TSC
  sub rax, [ml_t1]
  add [g_ps + ML_DEVWAIT], rax
  add [ml_t0], rax                                ; (not the ticks')
.dev:
  call dev_update
.due:
  call dev_due
.ticks:
  xor ebx, ebx
.tick:
  lea rax, [nodes]
  mov rcx, [rax + rbx*8]
  call node_tick
  inc ebx
  cmp ebx, [g_ncpus]
  jb .tick
  cmp dword [g_family], FAMILY_IP19
  jae .io4
  call io_tick
  EACH_PIPE mpg_service                           ; (-H: the GE's queued ODMA and GEF stores)
  jmp .ticked
.io4:
  call io4_tick_all
  EACH_PIPE mpg_service
.ticked:
  PS_TSC
  sub rax, [ml_t0]
  add [g_ps + ML_TICKS], rax
  inc qword [g_ps + ML_ROUNDS]
  inc r12
  cmp dword [opt_break], 0
  je .nobreak
  mov rax, [cpus]
  mov rax, [rax + r3k_t.now]
  cmp rax, [opt_arm]
  jb .nobreak                                     ; -A: not yet
  xor ebx, ebx
.brk:
  mov eax, [opt_bcpu]
  test eax, eax
  jz .brkany
  dec eax
  cmp eax, ebx
  jne .brknext
.brkany:
  lea rax, [cpus]
  mov rax, [rax + rbx*8]
  cmp dword [g_family], FAMILY_IP17
  jae .brk4
  mov eax, [rax + r3k_t.fetch_pc]
  jmp .brkpc
.brk4:
  mov eax, [rax + r4k_t.pc]
.brkpc:
  sub eax, [opt_break]
  cmp eax, 16
  jb .stop
.brknext:
  inc ebx
  cmp ebx, [g_ncpus]
  jb .brk
.nobreak:
  cmp dword [opt_exc], 0
  je .noexc
  mov rax, [cpus]
  mov rax, [rax + r3k_t.now]
  cmp rax, [opt_arm]
  jb .noexc
  xor ebx, ebx
.exc:
  cmp dword [g_family], FAMILY_IP17
  jae .exc4
  mov ecx, ebx
  call exc_trace
  test eax, eax
  jnz .stop                                       ; -X matched
  jmp .exc_next
.exc4:
  cmp dword [exc_xstop], 0                        ; -X matched (ip17_exc_hook)
  jne .stop
.exc_next:
  inc ebx
  cmp ebx, [g_ncpus]
  jb .exc
.noexc:
  mov rax, [cpus]
  mov rax, [rax + r3k_t.now]
  cmp rax, [next_io]
  jb .round                                       ; the host side every IO_CYCLES of CPU 0
  add rax, IO_CYCLES
  mov [next_io], rax
  PS_TSC                                          ; (pstat: the host side's time)
  mov [ml_t0], rax
  call poll_input                                 ; (the console: a script or a person typing,
  call con_flush                                  ; R1's one exception, docs/timing.md)
  call log_flush
  call gfx_tick
  call ctl_tick                                   ; (host/control.asm: a menu's or a script's)
  call media_tick                                 ; (host/media.asm: CDs in and out)
  call drop_tick                                  ; (first: a drop may have become a copy)
  call copy_tick
  call share_tick
  lea rax, [irixfix_tick]                         ; (sys/irixfix.asm: what it fixed, logged; the
  lea rcx, [ip17_irixfix_tick]                    ; R4000 machines have a half each)
  lea rdx, [ip19_irixfix_tick]
  cmp dword [g_family], FAMILY_IP17
  cmove rax, rcx
  cmova rax, rdx
  call rax
  call pace
  PS_TSC
  sub rax, [ml_t0]
  add [g_ps + ML_HOST], rax
  cmp dword [g_quit], 0
  jne .stop
  mov rax, [cpus]
  mov rax, [rax + r3k_t.now]
  mov rcx, [opt_cycles]
  test rcx, rcx
  jz .nolimit
  cmp rax, rcx
  jae .stop
.nolimit:
  mov rcx, [opt_sample]
  test rcx, rcx
  jz .round
  cmp rax, [next_sample]
  jb .round
  add rcx, [next_sample]
  mov [next_sample], rcx
  lea rcx, [s_sample]
  call log_str
  call log_nl
  xor ebx, ebx
.sample:
  mov ecx, ebx
  mov edx, [opt_regs]
  call report_cpu
  inc ebx
  cmp ebx, [g_ncpus]
  jb .sample
  call sample_rates
  xor ecx, ecx                                    ; the performance counters since the last
  call pstat_report
  cmp dword [g_family], FAMILY_IP17               ; (the R3000s' idle schemes and page JIT)
  jae .round
  cmp qword [g_fx_ctx], 0
  jne .fx_report
  call idle_report
  jmp .round
.fx_report:
  call fxi_report
  call fxjit_report
  jmp .round

  ; ── -M: the system thread (docs/cpu-threads.md "The system thread") ──
  ; The CPUs run on their own threads (sys/mt.asm).  This thread, holding the device lock: the
  ; device clock (host time), what is due on it (dev_due: the retrace, the polls), every node's
  ; tick, io_tick, the ODMA queue, g_time; every IO_CYCLES of g_time or SYS_HOST of host time, the
  ; host side, the stop and -P.  Then it waits SYS_WAIT (.sys_again: 0), unless:
  ;   1  on cycle time every CPU is idle and nothing is in flight: round again at once;
  ;   2  a disk is at work (its steps are this thread's passes), or the shared folders' server at a
  ;      question: round again SYS_GAP later, the device lock free meanwhile.  (Until 2026-12-18 only
  ;      while every CPU was idle.)  A CPU that starts one ends the wait (mt_work).  Not when that
  ;      leaves a CPU that runs without a processor of the host (mt_tight): then it waits too.
.mt_go:
  and dword [g_skip_hold], 0                      ; (the one-thread rounds' alone: .sys_again is
                                                  ; this thread's)
  mov dword [wake_pause], 1                       ; (this thread's timer does the waker's work)
  cmp qword [dev_timer], 0                        ; (dev_start made it only for host time)
  jne .mt_timer
  xor ecx, ecx
  xor edx, edx
  mov r8d, 2                                      ; CREATE_WAITABLE_TIMER_HIGH_RESOLUTION
  mov r9d, 0x1f0003                               ; TIMER_ALL_ACCESS
  call CreateWaitableTimerExW
  mov [dev_timer], rax
.mt_timer:
  lea rcx, [s_mt]
  call log_str
  mov rax, [cpus]
  LOG DEC qword [rax + r3k_t.now], NL, FLUSH
  lea rax, [mt_pipe_msgs]
  mov [g_pipe_msgs], rax
  mov rax, [qpc_freq]                             ; (dev_update: a catch-up's steps apart)
  shr rax, DEV_GAP_SHIFT
  mov [dev_gap], rax
  mov ecx, [mt_quantum]
  call mt_start
  test eax, eax
  jnz .mt_fail
.sys:
  PS_TSC                                          ; (pstat: the locked part's time, the host side
  mov [ml_t0], rax                                ; apart, then the wait)
  and qword [ml_t1], 0
  inc qword [g_ps + ML_ROUNDS]
  and dword [mt_waits], 0
  call mt_lock
  cmp dword [g_dev_host], 0
  je .sys_due
  call dev_update
.sys_due:
  call dev_due                                    ; (the retrace and the polls when due: every
.sys_ticks:                                       ; pass, on either clock)
  xor ebx, ebx
.sys_tick:
  lea rax, [nodes]
  mov rcx, [rax + rbx*8]
  call node_tick
  inc ebx
  cmp ebx, [g_ncpus]
  jb .sys_tick
  call io_tick
  EACH_PIPE mpg_service
  call mt_time
  cmp dword [g_dev_host], 0
  jne .sys_work
  test eax, eax                                   ; every CPU idle and time moved on: round again
  jz .sys_work                                    ; at once, unless a device on host time has
  call pipes_busy                                 ; work in flight.  The pipe thread's (-H) is:
  mov ebx, eax                                    ; racing an idle guest's time past it made the
  call mpg_waits                                  ; kernel's RE deactivation time out, then
  or eax, ebx                                     ; panic (venice_hyperpipe, 2026-11-08)
  mov eax, 0
  jnz .sys_again
  inc eax
  jmp .sys_again
.sys_work:
  call scsi_pending                               ; (as the one-thread loop doesn't nap then:
  test eax, eax                                   ; dev_wait)
  jnz .sys_gap
  call link_pending
  test eax, eax
  jz .sys_again
.sys_gap:
  mov eax, 2
.sys_again:
  mov [sys_again], eax
  xor r13d, r13d                                  ; r13d = 1: stop
  lea rcx, [rsp + 32]
  call QueryPerformanceCounter
  mov rax, [g_time]
  cmp rax, [next_io]
  jae .sys_host
  mov rax, [rsp + 32]
  cmp rax, [next_ioq]
  jb .sys_done
.sys_host:
  PS_TSC
  mov [ml_t1], rax
  mov rax, [g_time]
  add rax, IO_CYCLES
  mov [next_io], rax
  mov rax, [qpc_freq]
  shr rax, SYS_HOST_SHIFT
  add rax, [rsp + 32]
  mov [next_ioq], rax
  call poll_input                                 ; (the console: R1's exception, as in the
  call con_flush                                  ; one-thread loop)
  call log_flush
  call gfx_tick
  call ctl_tick
  call media_tick
  call drop_tick
  call copy_tick
  call share_tick
  call irixfix_tick
  call pace_mt
  cmp dword [g_quit], 0
  jne .sys_stop
  mov rcx, [opt_cycles]
  test rcx, rcx
  jz .sys_nolimit
  mov rax, [cpus]
  cmp [rax + r3k_t.now], rcx
  jae .sys_stop
.sys_nolimit:
  mov rcx, [opt_sample]
  test rcx, rcx
  jz .sys_done
  mov rax, [g_time]
  cmp rax, [next_sample]
  jb .sys_done
  add rax, rcx
  mov [next_sample], rax
  lea rcx, [s_sample]
  call log_str
  call log_nl
  xor ebx, ebx
.sys_sample:                                      ; (the CPUs' registers as they are: running)
  mov ecx, ebx
  mov edx, [opt_regs]
  call report_cpu
  inc ebx
  cmp ebx, [g_ncpus]
  jb .sys_sample
  call sample_rates
  xor ecx, ecx
  call pstat_report
  call fxi_report
  call fxjit_report
  jmp .sys_done
.sys_stop:
  mov r13d, 1
.sys_done:
  call mt_unlock
  PS_TSC
  mov rcx, [ml_t1]
  test rcx, rcx
  jz .sys_noh
  mov rdx, rax
  sub rdx, rcx
  add [g_ps + ML_HOST], rdx
  mov rax, rcx                                    ; (the ticks' part ends where the host's began)
.sys_noh:
  sub rax, [ml_t0]
  add [g_ps + ML_TICKS], rax
  test r13d, r13d
  jnz .stop
  cmp dword [mt_over], 0
  jne .sys_one
  call mt_looks                                   ; (an idle CPU whose lines have changed wakes)
  call busy_others
  mov ecx, eax
  call mt_places                                  ; (where the threads may run on the host)
  mov eax, [sys_again]
  cmp eax, 1                                      ; every CPU idle: the next slice now
  je .sys
  jb .sys_sleep
  cmp dword [mt_tight], 0
  jne .sys_sleep
  PS_TSC
  lea rcx, [rax + SYS_GAP]
.sys_spin:
  pause
  PS_TSC
  cmp rax, rcx
  jb .sys_spin
  jmp .sys
.sys_sleep:
  mov eax, 1                                      ; a device that gets work from now on ends the wait
  xchg [mt_waits], eax                            ; (mt_work); one that got it since the pass looked:
  cmp dword [mt_tight], 0                         ; no wait
  jne .sys_wait
  call scsi_pending
  test eax, eax
  jnz .sys
  call link_pending
  test eax, eax
  jnz .sys
.sys_wait:
  call mt_nap                                     ; every CPU idle: a nap (SYS_NAP)
  mov ecx, SYS_WAIT
  mov edx, SYS_NAP
  test eax, eax
  cmovnz ecx, edx
  call sys_until
  neg rax
  mov [scratch], rax
  mov rcx, [dev_timer]
  lea rdx, [scratch]
  xor r8d, r8d
  xor r9d, r9d
  mov qword [rsp + 32], 0
  mov dword [rsp + 40], 0
  call SetWaitableTimer
  PS_TSC
  mov [ml_t0], rax
  mov rax, [dev_timer]                            ; the timer, or the pipe's messages
  mov [sys_waits], rax
  mov rax, [mt_kick]
  mov [sys_waits + 8], rax
  mov ecx, 2
  lea rdx, [sys_waits]
  xor r8d, r8d                                    ; (any)
  mov r9d, 100                                    ; (ms: never for long, whatever happens)
  call WaitForMultipleObjects
  PS_TSC
  sub rax, [ml_t0]
  add [g_ps + ML_SYSWAIT], rax
  jmp .sys
.sys_one:                                         ; a CPU is in the boot PROM: on one thread again, until
  and dword [wake_pause], 0                       ; the operating system has every CPU (mt_ready)
  lea rax, [nap_end]                              ; (dev_wait naps again)
  mov [g_pipe_msgs], rax
  and qword [dev_gap], 0
  call mt_back
  mov rax, [cpus]
  LOG "b2r: -M: the boot PROM runs: on one thread from cycle ", DEC qword [rax + r3k_t.now], NL, \
      FLUSH
  jmp .round

  ; ── -M on the Onyx: the system thread (sys/ip19.asm "Threads") ──
  ; Once the guest's clock runs on the host's, each CPU runs on a thread of its own.  This thread,
  ; holding the device lock: the device clock, what is due on it, every CC's tick, the IO4's, the
  ; pipes' ODMA queue; then, without it: the parked CPUs to wake (ip19_mt_watch), a flush the core
  ; asked for (every CPU held for it), a reset (EV_KZRESET: the threads end and the machine goes on
  ; on one thread, which comes back here once the new boot's clock runs); every SYS_HOST of host
  ; time the host side, the stop and -P.  Then it waits SYS_WAIT, unless a SCSI controller's
  ; program runs or the shared folders' server is at a question (what comes of them comes with this
  ; thread's passes, as the one thread doesn't nap then).
.mt19_go:
  and dword [g_skip_hold], 0                      ; (the one-thread rounds' alone)
  mov dword [wake_pause], 1                       ; (this thread's timer does the waker's work)
  cmp qword [dev_timer], 0                        ; (dev_start made it: -M on the Onyx is on host
  jne .mt19_timer                                 ; time)
  xor ecx, ecx
  xor edx, edx
  mov r8d, 2                                      ; CREATE_WAITABLE_TIMER_HIGH_RESOLUTION
  mov r9d, 0x1f0003                               ; TIMER_ALL_ACCESS
  call CreateWaitableTimerExW
  mov [dev_timer], rax
.mt19_timer:
  lea rcx, [s_mt]
  call log_str
  mov rax, [cpus]
  LOG DEC qword [rax + r4k_t.now], NL, FLUSH
  mov rax, [cpus]
  mov rax, [rax + r4k_t.now]
  sub rax, [g_dev_now]
  mov [mt19_ahead], rax
  lea rax, [mt_pipe_msgs]
  mov [g_pipe_msgs], rax
  mov ecx, [mt_quantum]
  call ip19_mt_start
  test eax, eax
  jnz .mt_fail
.sys19:
  and dword [mt_waits], 0
  inc qword [g_ps + ML_ROUNDS]
  call ip19_mt_pass                               ; (posted pins are this thread's to find)
  call mt_lock
  call dev_update
  call dev_due                                    ; (the retrace and the polls when due)
  xor ebx, ebx
.sys19_tick:
  lea rax, [nodes]
  mov rcx, [rax + rbx*8]
  call node_tick
  inc ebx
  cmp ebx, [g_ncpus]
  jb .sys19_tick
  call io4_tick_all
  call io4_due
  mov [sys_due], rax
  EACH_PIPE mpg_service
  call s1_pending                                 ; (a disk at work, or the shared folders' server at
  mov [sys_again], eax                            ; a question: the next pass soon)
  call link_pending
  or [sys_again], eax
  call mt_unlock
  call busy_others
  mov ecx, eax
  call ip19_mt_watch                              ; the parked CPUs' clocks and timers; the threads' place
  mov rax, [g_r4k_ctx]                            ; the core's memory full: every CPU out of it,
  cmp dword [rax + r4k_ctx_t.flush_req], 0        ; then the flush
  je .sys19_reset
  call ip19_mt_hold
  mov rcx, [g_r4k_ctx]
  call r4k_flush
  call ip19_mt_release
.sys19_reset:
  call ip19_reset_due                             ; (a CPU wrote EV_KZRESET)
  test eax, eax
  jnz .sys19_one
  lea rcx, [rsp + 32]
  call QueryPerformanceCounter
  mov rax, [rsp + 32]
  cmp rax, [next_ioq]
  jb .sys19_wait
  mov rax, [qpc_freq]
  shr rax, SYS_HOST_SHIFT
  add rax, [rsp + 32]
  mov [next_ioq], rax
  call ip19_mt_away                               ; (posted pins wake the CPUs' threads meanwhile)
  call mt_lock
  call poll_input                                 ; the host side
  call con_flush
  call log_flush
  call gfx_tick
  call ctl_tick
  call media_tick
  call drop_tick
  call copy_tick
  call share_tick
  call ip19_irixfix_tick
  xor r13d, r13d                                  ; r13d = 1: stop
  cmp dword [g_quit], 0
  jne .sys19_stop
  mov rdx, [g_dev_now]                            ; -c and -P go on from CPU 0's cycles with the
  add rdx, [mt19_ahead]                           ; device clock: a parked CPU's cycles stand
  mov rcx, [opt_cycles]
  test rcx, rcx
  jz .sys19_nolimit
  cmp rdx, rcx
  jae .sys19_stop
.sys19_nolimit:
  mov rcx, [opt_sample]                           ; -P
  test rcx, rcx
  jz .sys19_hosted
  cmp rdx, [next_sample]
  jb .sys19_hosted
  add rdx, rcx
  mov [next_sample], rdx
  lea rcx, [s_sample]
  call log_str
  call log_nl
  xor ebx, ebx
.sys19_sample:                                    ; (the CPUs' registers as they are: running)
  mov ecx, ebx
  mov edx, [opt_regs]
  call report_cpu
  inc ebx
  cmp ebx, [g_ncpus]
  jb .sys19_sample
  call sample_rates
  xor ecx, ecx
  call pstat_report
  jmp .sys19_hosted
.sys19_stop:
  mov r13d, 1
.sys19_hosted:
  call mt_unlock
  test r13d, r13d
  jnz .stop
  call ip19_mt_back
.sys19_wait:
  cmp dword [sys_again], 0
  je .sys19_poll
  cmp dword [mt_tight], 0                         ; (a CPU that runs has no processor: it waits too)
  jne .sys19_poll
  call ip19_mt_due
.sys19_poll:
  call ip19_mt_poll                               ; what the parked CPUs have to do, and more of it
  test eax, eax                                   ; while that comes often
  jnz .sys19
  mov eax, 1                                      ; (a device that gets work from now on ends the
  xchg [mt_waits], eax                            ; wait: mt_work)
  cmp dword [mt_tight], 0
  jne .sys19_nap
  call s1_pending
  test eax, eax
  jnz .sys19
  call link_pending
  test eax, eax
  jnz .sys19
.sys19_nap:
  call ip19_mt_napping                            ; every CPU parked: a nap (SYS_NAP)
  mov [mt19_napped], eax
  mov ecx, SYS_WAIT
  mov edx, SYS_NAP
  test eax, eax
  cmovnz ecx, edx
  call sys_until
  neg rax
  mov [scratch], rax
  mov rcx, [dev_timer]
  lea rdx, [scratch]
  xor r8d, r8d
  xor r9d, r9d
  mov qword [rsp + 32], 0
  mov dword [rsp + 40], 0
  call SetWaitableTimer
  mov rax, [dev_timer]                            ; the timer, or a CPU waking in a nap
  mov [sys_waits], rax
  mov rax, [mt_kick]
  mov [sys_waits + 8], rax
  mov ecx, 2
  lea rdx, [sys_waits]
  xor r8d, r8d                                    ; (any)
  mov r9d, 100                                    ; (ms: never for long, whatever happens)
  call WaitForMultipleObjects
  jmp .sys19
.sys19_one:                                       ; EV_KZRESET: on one thread again
  and dword [wake_pause], 0
  call ip19_mt_stop
  mov rax, [cpus]                                 ; (-P: on CPU 0's cycles again)
  mov rax, [rax + r4k_t.now]
  add rax, [opt_sample]
  mov [next_sample], rax
  lea rax, [nap_end]                              ; (dev_wait naps again)
  mov [g_pipe_msgs], rax
  call onyx_reset
  jmp .round

.mt_fail:
  LOG "b2r: -M: a CPU thread couldn't be made", NL, FLUSH
  mov ecx, 3
  call ExitProcess

.stop:
  lea rcx, [t1]
  call QueryPerformanceCounter
  cmp dword [g_family], FAMILY_IP19
  jb .stop_mt
  call ip19_mt_stop                               ; (-M on the Onyx: its CPU threads end)
.stop_mt:
  call mt_stop                                    ; (-M: the CPU threads end)
  EACH_PIPE pipe_stop                             ; (-H: the queued stores run, the thread ends)
  EACH_PIPE vt_stop                               ; (-2: Vulkan this thread's again, for the dumps)
  call nvram_save
%if BOARD_LANCE
  call net_report                                 ; (--ether: the frames' counts)
%endif
  call snd_close                                  ; (--sound: the file's sizes, the output given back)
  call nfs_report                                 ; (what IRIX did in the shared folders)
  mov rcx, [g_fx_ctx]                             ; (the R3000s' exit counts for -z)
  test rcx, rcx
  jz .prof
  call r3k_fx_stats
.prof:
  call prof_finish                                ; (-z: the profile's file)
  EACH_PIPE mpg_finish                            ; write out the MPG trace (-g)
  cmp dword [gfx_on], 0
  je .nogfx
  EACH_PIPE hle_finish                            ; (venice HLE's counts)
  EACH_PIPE cap_stop                              ; (a capture still open: its words, its count)
  mov rcx, [opt_gedump]
  test rcx, rcx
  jz .nogedump
  call ge_aot_dump
.nogedump:
  mov rcx, [opt_gecount]
  test rcx, rcx
  jz .nogecount
  call ge_aot_report
.nogecount:
  EACH_PIPE pipe_dumps                            ; -W, -F
  EACH_PIPE vk_finish
  EACH_PIPE irixcur_report                        ; (IRIX's cursor: sys/irixcur.asm)
  call mouse_report                               ; (the host's cursor: sys/mouse.asm)
  call mlog_write                                 ; (--mouse-log)
.nogfx:
  call con_flush
  call node_log_finish
  mov rax, [cpus]
  LOG NL, "--- stopped at cycle ", DEC qword [rax + r3k_t.now], " "
  ; Mcycles/s = now * freq / (t1 - t0) / 1e6
  mov rax, [cpus]
  mov rax, [rax + r3k_t.now]
  mul qword [qpc_freq]
  mov rcx, [t1]
  sub rcx, [t0]
  jz .notime
  div rcx
  xor edx, edx
  mov ecx, 1000000
  div rcx
  LOG DEC rax, " Mcycles/s (CPU 0)"
.notime:
  call log_nl
  xor ebx, ebx
  cmp qword [g_home], 0                           ; the interface's machine: its log is for a person, so without the
  je .counts                                      ; counters, and with the CPUs' registers only if IRIX was up, which
  call pstat_finish                               ; it is not after a proper end (it may have hung)
  call os_up
  test eax, eax
  jz .reported
  jmp .report
.counts:
  mov ecx, 1                                      ; the performance counters' totals, and -L's
  call pstat_report                               ; file
  call pstat_finish
.report:
  mov ecx, ebx
  mov edx, 1
  call report_cpu
  inc ebx
  cmp ebx, [g_ncpus]
  jb .report
  cmp dword [g_family], FAMILY_IP17               ; (the R3000s' page JIT; the others' line is report_cpu's)
  jae .reported
  cmp qword [g_fx_ctx], 0
  je .reported
  call fxjit_report
.reported:
  call log_flush
  xor ecx, ecx
  call ExitProcess
.badprom:
  LOG "b2r: the PROM image size must be a power of 2, at most 2 MiB", NL, FLUSH
  mov ecx, 2
  call ExitProcess

; core_lap(): (pstat) a core's run just ended: its time since ml_t0 to ML_CORE, and one more run.
; Clobbers rax, rdx.
core_lap:
  PS_TSC
  sub rax, [ml_t0]
  add [g_ps + ML_CORE], rax
  inc qword [g_ps + ML_RUNS]
  ret

; LONG crash_handler(EXCEPTION_POINTERS *rcx): an access violation or the like in the emulator
; logs its code, the faulting address as an offset into the exe (for the .pdb) and rsp, then (2026-12-25) the
; address it wanted, the registers and the code around it - a fault in code that a JIT made has no .pdb - and
; ends the process.  Other exceptions go on to the next handler: debugger events, and those that a program
; raises itself, whose codes aren't Windows' own (0xc000xxxx) - a C++ one's is 0xe06d7363.  Windows' DLLs, a
; driver's or an overlay's throw such in our process and catch them again (2026-12-27: Windows' text input
; does, on a desktop that isn't the person's), and until then each was the end of a session.
;   A page of a mapped file that Windows can't read or write is no fault of ours, and is said in words: the
; drive of a disk's image is full, or gone.
crash_handler:
  push rbx
  push rsi
  sub rsp, 40
  mov rbx, [rcx]                                  ; EXCEPTION_RECORD
  mov rsi, [rcx + 8]                              ; CONTEXT
  mov eax, [rbx]
  shr eax, 16
  cmp eax, 0xc000
  je .say
  xor eax, eax                                    ; EXCEPTION_CONTINUE_SEARCH
  BACK 40, rbx, rsi
.interface:                                       ; (from crash_frame and crash_rest)
  mov eax, 1
  xchg [ui_fell], eax
  test eax, eax
  jnz .exit                                       ; (what follows has faulted itself)
  call ui_fault_log
.say:
  cmp dword [rbx], 0xc0000006                     ; (an in-page error)
  jne .ours
  LOG "b2r: Windows can't read or write a file of this machine's, such as its disk's image", NL
  mov ecx, [rbx + 48]                             ; ExceptionInformation[2]: why, an NTSTATUS
  call RtlNtStatusToDosError
  mov ecx, eax
  call log_why
  jmp .end
.ours:
  LOG "host: exception ", HEX32 dword [rbx], " at exe+"
  xor ecx, ecx
  call GetModuleHandleA
  mov rcx, [rbx + 16]
  sub rcx, rax
  ; ExceptionAddress CONTEXT.Rsp (what follows may fault itself)
  LOG HEX64 rcx, " rsp ", HEX64 qword [rsi + 0x98], ", b2r ", B2R_VERSION, NL, FLUSH
  cmp dword [rbx], 0xc0000005
  jne .regs
  ; ExceptionInformation[1]
  LOG "host: it wanted ", HEX64 qword [rbx + 40], NL
.regs:
  LOG "host: rax rcx rdx rbx rsp rbp rsi rdi r8 .. r15:"
  xor edi, edi
.r:
  mov rcx, [rsi + rdi*8 + 0x78]
  LOG " ", HEX64 rcx                              ; CONTEXT.Rax ...
  inc edi
  cmp edi, 16
  jb .r
  call log_nl
  call log_flush
  mov rsi, [rbx + 16]
  cmp rsi, [rbx + 40]                             ; (a jump to nowhere)
  je .end
  LOG "host: the 96 bytes before it, and 48 from it on: "
  sub rsi, 96
  mov edi, 96 + 48
.c:
  movzx ecx, byte [rsi]
  call log_hex8
  inc rsi
  dec edi
  jnz .c
  call log_nl
  call log_flush
.end:
  cmp dword [ui_fell], 0
  je .exit
  call ui_fault_said
.exit:
  mov ecx, 3
  call ExitProcess

; The interface's process runs others' code as well, for Windows' own dialogs, and what faults there may be caught there: so a
; fault is only its end when nobody has caught it.  Windows asks each routine on the stack, from the one that
; faulted on: this entry says that all of our code asks crash_frame.  (A machine's faults never come
; here: crash_handler has them first.)
extern v3_last                                    ; (hostcpu.asm: behind the last of the code)
section .pdata
  dd 0x1000                                       ; (where the program's first section begins: its code)
  dd v3_last wrt ..imagebase
  dd our_frames wrt ..imagebase
section .xdata
our_frames:
  db 1 | 1 << 3, 0, 0, 0                          ; there is a handler (nothing of how we use the stack)
  dd crash_frame wrt ..imagebase
section .text

; crash_frame(rcx = EXCEPTION_RECORD, rdx, r8 = CONTEXT, r9) -> eax = 1, ExceptionContinueSearch: not for us
crash_frame:
  test dword [rcx + 4], 0x66                      ; (somebody has caught it: only the way back there)
  jnz .on
  mov eax, [rcx]
  shr eax, 16
  cmp eax, 0xc000
  jne .on
  push rbx
  push rsi
  sub rsp, 40
  mov rbx, rcx
  mov rsi, r8
  jmp crash_handler.interface
.on:
  mov eax, 1
  ret

; LONG crash_rest(EXCEPTION_POINTERS*): the interface's: a fault on a thread of Windows' that nobody there has caught
crash_rest:
  push rbx
  push rsi
  sub rsp, 40
  mov rbx, [rcx]
  mov rsi, [rcx + 8]
  jmp crash_handler.interface

section .bss
alignb 4
ui_fell:  resd 1                                  ; 1: the interface has faulted
section .text

PIPE_STATE_FITS PS_HOST_PIPE
