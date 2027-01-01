# The host's CPU: what the emulator needs, and code for more than one kind

Decision (Ty, 2026-12-24): the public release has to run on lower-end PCs. Code that uses special
instructions has a version for each kind of host CPU, by macros, and which one runs is decided at
the start, from CPUID. (AVX-512 is in AMD's CPUs since Zen 4, 2022, and in Intel's server CPUs and a
few desktop generations.)

**Status (2026-12-31):** two kinds of CPU, x86-64-v3 (AVX2) and x86-64-v4 (AVX-512), in one
executable. The code without AVX-512 passes every test that the other passes ("Tests" below), on the
CPU that the project is developed on (a Ryzen 9 9950X3D), which has both. **It has not run on a CPU
without AVX-512 yet**, nor on any Intel CPU.

## What a CPU must have

| | |
|---|---|
| Needed (tier v3) | SSE3, SSSE3, SSE4.1, SSE4.2, AVX, AVX2, FMA, F16C, BMI1, BMI2, LZCNT, MOVBE, POPCNT, CMPXCHG16B, and a Windows that saves the ymm registers |
| Used if there (tier v4) | AVX-512 F, CD, BW, DQ and VL, and a Windows that saves the zmm registers |

- **Tier v3** is what compilers call x86-64-v3: Intel's Core CPUs since Haswell (2013), AMD's since Zen
  (2017). Intel's Pentium and Celeron CPUs of the same years often have no AVX2, or no AVX at all; the
  emulator can't run on them. It says so and ends (exit code 3):

  ```
  This program can't run on this CPU, or under this Windows: it needs AVX2, BMI2, FMA, F16C, LZCNT and
  MOVBE (Intel since Haswell, AMD since Zen), and there is no AVX2.  The CPU: Intel(R) ...
  ```

  `b2r.exe` also shows it in a message box where nobody would see the line: without a standard
  error, or with a console that Windows made for this start alone (a double click, before Windows 11
  24H2).

- There is no tier below v3. The JITs' templates use BMI, MOVBE and three-operand AVX instructions
  throughout, and the R3000's, R4000's and R10000's floating point relies on them. A tier for older
  CPUs would be a second set of templates, for CPUs from before 2013.
- The emulator says at its start which it has: `b2r: host CPU AMD Ryzen 9 9950X3D 16-Core Processor:
  the code with AVX-512`.
- PDEP and PEXT are microcoded and slow on AMD's Zen, Zen+ and Zen 2 (INFERRED from published
  instruction tables, not measured here). They are used where little time goes: the R10000's eight
  floating-point conditions, once as a run of the core begins and once as it ends (`k_fcr31_out`,
  `k_fcr31_in`: [r4k/r4kfpu.asm](../r4k/r4kfpu.asm)), and, with `--jit` alone, one kind of value in
  the GEs' output conversion (`gfx/gef.asm`).
- **CPUs with two kinds of core** (Intel's since 2021: performance and efficiency cores) are not
  looked at in any special way. The emulator gives Windows a set of cores for its threads
  ([cpu-threads.md](cpu-threads.md) "Threads"), and which of these gets the busiest thread is
  Windows' choice, which prefers the fast ones (INFERRED). Only when more CPUs are busy than there are
  cores is each CPU's thread held to one, fast or slow. Not tested: there is no such CPU here.

## How code for two kinds is written

[sys/hostcpu.inc](../sys/hostcpu.inc) has the macros and [sys/hostcpu.asm](../sys/hostcpu.asm) the
look at the CPU.

```nasm
    V4                            ; from here on AVX-512
      vmovdqu64 zmm0, [rsi]
      vmovdqu64 [rdi], zmm0
    V4_ELSE                       ; the same for a CPU without it
      vmovdqu ymm0, [rsi]
      vmovdqu ymm1, [rsi + 32]
      vmovdqu [rdi], ymm0
      vmovdqu [rdi + 32], ymm1
    V4_END                        ; both go on here
```

- The first piece runs unless `cpu_init` says otherwise. At `V4` stands a five-byte no-operation;
  `cpu_init` makes it a jump to the second piece. So nothing is tested while the emulator runs, and
  a CPU with AVX-512 pays one no-operation.
- The second piece is in a section of its own (`.v3text`), out of the way of the first. Each `V4_END`
  leaves a record of the three places in the section `.cpufx`; the linker puts all modules' records
  together, and `cpu_init` goes through them.
- `cpu_init` overwrites what it puts out of use with breakpoints (`int3`). Code that got into it by
  another way than `V4` would stop at once.
- What counts behind `V4_END` (registers, flags) has to be the same after either piece. A jump out of
  either is allowed, a jump into one isn't.
- **`cpu_start` is the first call of every program** (`b2r.exe`, `gfxview`, `getest`, the test
  programs of the cores): `cpu_init`, and the message above where the program can't run. A DLL for the
  Python tests exports `cpu_init` (`onyxtest.dll`).
- **In code that is copied** (the JITs' templates) `V4` can't stand: there are two templates, the
  one for AVX-512 between `V4_ONLY` and `V4_ONLY_END`, and the choice between them has the `V4`.
- `V3_LANES` stores some of a word's bytes and no others, one at a time: AVX-512's masked store without
  AVX-512 ([cpu-threads.md](cpu-threads.md) "What the CPUs share, and what guards it").

**The assembler checks it.** Every module is assembled with `--before "cpu noevex"` (`build.ps1`):
NASM then refuses an instruction that has only an EVEX encoding, and the registers 16 to 31 and
`zmm`, outside the pieces between `V4` and `V4_ELSE`. The mask registers' own instructions (`kmovd`
and the like) have a VEX encoding and are not caught.

`.v3text` isn't a section of code for the assembler (`cpu_init` makes it executable): NASM 3.02 stops
with an access violation, with `-g`, when a source file has lines in one section of code and none in
another. For the same reason the macros are `.nolist`.

## Where AVX-512 is used

| Where | What for | Without it |
|---|---|---|
| `r4k/r4kmmu.asm`, `r3k/r3k.asm` | the TLB search: eight entries in one compare | four at a time |
| `r4k/r4k.asm`, `r4k/r4kjit.asm`, `r3k/r3kfast.asm`, `sys/node.asm`, `sys/ioboard.asm` | stores of some of a word's bytes (SWL, SWR, SDL, SDR, byte enables) | a byte at a time (`V3_LANES`) |
| `r3k/r3k.asm` | the accurate R3000 core's rounding of a product or sum in the instruction itself | MXCSR changed around it |
| `sys/fcg.asm` | the Onyx's drawing commands from memory: eight words looked at at a time | four at a time |
| `gfx/hle.asm`, `gfx/hlegl.asm` | the graphics commands' words; a vertex in one 64-byte move | two 32-byte moves |
| `gfx/raster.asm` | which textures are decoded already, and which a download touches | eight-byte or 32-byte compares |

The JIT's second tier ([r4k.md](r4k.md)) emits no AVX-512. The GEs' and the raster's translators
(`gfx/i860jit.asm`, `gfx/raster.asm`) don't either.

## On few cores

Measured (2026-12-25) with SPEC CPU2000's test inputs ([r4k.md](r4k.md) "SPEC CPU2000 as the load"), a
thread for each of the guest's CPUs and as many programs at once as it has CPUs. Each machine was held
to some of the host's cores, two logical processors each. The seconds from the first program's start to
the last one's end:

| Machine | eight cores | four | two | one |
|---|---|---|---|---|
| the 4D/480 with eight CPUs | 12.7 | 14.2 | 16.7 | 31.0 |
| the Onyx with four R10000s | | 8.2 | 9.2 | |
| the Onyx with four R4400s | | 8.4 | 9.5 | |
| the Crimson, one CPU | | 20.9 | 20.6 | |

So a machine with more CPUs than the host has cores gets slower, and nothing more. This was without a
window: the RealityEngine's and the sound's threads come on top, and a session with graphics on few
cores hasn't been measured. The cores were a Zen 5's; an older CPU's are slower.

## Tests

`B2R_CPU=v3` in the environment, or `b2r --host-cpu v3`, has a CPU with AVX-512 taken for one
without it. The variable works for every program and test that has the two kinds, and
`tools/re/regress.py` hands it on to what it runs in its own process.

On 2026-12-25 `regress.py` passed on the graphics card with both kinds of code (290 checks each, none
failed), and so did every unit test and SPEC CPU2000 on the four machines.

A run in this mode shows that the code without AVX-512 is right, and that no code for AVX-512 is
reached by way of `V4`. It can't show that no single instruction was missed: the CPU would carry it
out. That is the assembler's check, and in the end a run on such a CPU, or in an emulator of one.

The finished program was also searched for them, the mask registers' instructions included, which
the assembler doesn't catch: `b2r.exe` has 135 instructions of AVX-512, and all of them stand in the
first pieces of its 50 places (2026-12-31).

**Which places a run reaches** says `tools/v3cover.py`: it runs a program this way under Windows'
debugger with a breakpoint at each place's second piece, and adds up what several runs reached;
`--left` names the places that none has.
