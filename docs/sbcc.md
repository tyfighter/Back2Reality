# The SBCC (Sync Bus Controller Chip)

One per CPU: 64K hardware test-and-set locks kept coherent over the Sync Bus, and the CPU's
Sync Bus interrupt controller (per-source interrupt levels and status bytes, VME/IO-board
interrupts, inter-processor interrupts through `intxmit`). The whole model is
[sys/sbcc.asm](../sys/sbcc.asm), reached through the CPU-local decode in
[sys/node.asm](../sys/node.asm) (or [sys/ip17.asm](../sys/ip17.asm) on the IRIS Crimson).

## Status

As of 2026-12-30:

- **Modelled:** the lock windows (normal and diagnostic) with a copy of the lock state per SBCC,
  every register of `struct sbcc`, interrupt levels onto the CPU's pins, `intxmit` (SINGLE and
  GROUP), device interrupts from the IO board and the RealityEngine. The Sync Bus is
  instantaneous.
- **Lanes:** split (d[23:16] + d[7:0]) on the IP7 family, d[15:0] on the IP17
  (`BOARD_SBCC_SPLIT` = 0 in [sys/boards/ip17.inc](../sys/boards/ip17.inc)).
- **Checked:** the IP15 PROM discovers CPU 1 over the SBCC and passes its SBCC test; ide bus 8/8
  and mp 21 (12 skipped) pass (2026-10-25); IRIX 5.3's MP kernel (hardlocks.a + hlock.o, chosen
  by autoconfig) runs on two CPUs with its inter-CPU interrupts, and SPEC CPU89/92 rate runs on up
  to 8 CPUs. On the IP17, ide.IP17's bus group
  passes 4 of 4, its bus 2 writing and reading back idintpending ([ip17.md](ip17.md), 2026-11-14).
- **Not modelled:** Sync Bus timing and arbitration, IP5 / IP9, VME through slot E (Open
  questions).

## Role

The Power Series system bus is two parallel buses: the MP Bus for memory and IO, and the Sync
Bus for synchronization primitives, interrupts and CPU-to-CPU messages without using the memory
interface (Ty's notes, "SGI system bus + address map"). Every CPU on every board, IP17 included,
has its own SBCC, reached only by uncached 32-bit accesses to 0x1e000000-0x1effffff, with the
same layout on every board (Ty's notes, "SBCC"). Ty believes each SBCC keeps its own copy of the
lock state in a nearby SRAM, kept up to date over the Sync Bus. The public sources speak of "64K
test-and-set variables, 64 per page" and directed interrupts ([S1], [S3] in Ty's MP Bus notes).

The emulator keeps one `sbcc_t` per node and one byte of lock state per lock per SBCC. The Sync
Bus is instantaneous: a take or release updates every SBCC's copy at once, and an interrupt
message is delivered at once to the target node.

## Guest-visible interface

Window decode ([sbcc.asm:5-12](../sys/sbcc.asm#L5), `sbcc_read` / `sbcc_write`):

| pa | IRIX name (IP5.h) | Contents |
|---|---|---|
| 0x1e000000-0x1e1fffff | `LOCK_ADDR` 0xbe000000 | locks, normal operation (kernel pages 0-511) |
| 0x1e200000-0x1e3fffff | `U_LOCK_ADDR` 0xbe200000 "Users' portion" | locks, normal operation (user pages 512-1023) |
| 0x1e400000-0x1e4000ff | `SBCC_ADDR` 0xbe400000 | registers (`struct sbcc`) |
| 0x1e400100-0x1ebfffff | | unknown: reads 0, writes dropped, both logged |
| 0x1ec00000-0x1edfffff | `LOCK_DIAGADDR` 0xbec00000 | the same locks, diagnostic |
| 0x1ee00000-0x1effffff | `U_LOCK_DIAGADDR` 0xbee00000 | the same, users' portion |

The model treats kernel and user pages alike. Access width is not checked (Ty: accesses are
always 32-bit). Reads cost `BOARD_IO_EXTRA` extra cycles like every CPU-local device; they are
uncached, so the write buffer drains first ([l2.md](l2.md#write-buffers)).

### Locks

Lock number = **pa[21:12] : pa[7:2]**, 16 bits ([sbcc.asm:210-221](../sys/sbcc.asm#L210)). That
is 1024 pages of 64 locks at offsets 0x000-0x0fc (IP5.h `LOCK_NUMPAGES` 1024, `LOCK_PERPAGE` 64,
`LOCK_NUMKPAGES` / `LOCK_NUMUPAGES` 512). pa[11:8] is ignored, so offsets 0x100-0xffc of each
page alias the same 64 locks (an inference in Ty's notes; the model does it). IP5.h
`LOCK_TAKEN` 0x1 "least significant bit of value".

Each SBCC's copy (`sbcc_t.locks`, 64 KiB allocated by `build_cpu`): 0 free, 1 held by this SBCC,
2 held by another.

| Access | Normal window | Diagnostic window |
|---|---|---|
| read | free: every SBCC's copy becomes 2, this one's 1; returns **0** (taken). Held by anyone, this SBCC included: returns **1**, nothing changes | free: this copy becomes 1, returns 0. Held (1 or 2): returns 1 |
| write 0 | every copy becomes 0 (release, whoever holds it) | this copy becomes 0 |
| write non-zero | free: taken as by a read (every copy 2, this one 1). Held: nothing | this copy becomes 1 |

The write test is on the raw 32-bit data, any lane.

Evidence:

- Known (Ty): the window, the lock number, read = try to acquire (0 = success, 1 = fail), write 0
  = release, the diagnostic window that leaves the Sync Bus out.
- Inferred from IRIX 5.3 ide ([sbcc.asm:25-31](../sys/sbcc.asm#L25)):
  - reading a lock this SBCC already holds returns 1 (bus 4, 0xb005f100: clear, take every lock,
    re-read, expect 1);
  - writing 0 releases a lock whoever holds it (mp 15: the slaves' routine at 0xb007beac writes 0
    to the master's locks, then the master re-takes them and gets 0);
  - in the diagnostic window a non-zero write sets the lock and the copy behaves as a plain
    test-and-set bit (the "semaphore ram as a small memory" test, 0xb005e300).
- GUESS: a non-zero write in the normal window is a take through the Sync Bus that succeeds if
  the lock is free ([sbcc.asm:21-23](../sys/sbcc.asm#L21), [sbcc.asm:427-430](../sys/sbcc.asm#L427)).
  Ty suspects it "does something to try to take the lock".
- Modelling choice: simultaneous attempts never collide. A lock's copies, one for each SBCC, are one
  quadword (`sync_locks`), and a take is one `lock cmpxchg` of it, so with a thread per CPU the
  first to get there wins, without the device lock ([sbcc.asm:14-19](../sys/sbcc.asm#L14),
  [cpu-threads.md](cpu-threads.md) "The hardware's locks"); on one host thread the CPUs run in
  quanta one after another, so it is the CPU that runs first. Ty's description ("success = no other
  SBCC tried at the same moment") allows both to lose; unknown.

### Registers (0x1e400000 + offset)

`struct sbcc` from clover2.h (lines 69-114): "the processor does 32 bit cycles to the SBCC, but
only the low order 16 bits of the data is significant". Values are kept in their 16-bit logical
form and converted at access ([sbcc.asm:94-122](../sys/sbcc.asm#L94)):

- IP7 family (`BOARD_SBCC_SPLIT` = 1): logical = {d[23:16], d[7:0]}; reads return the high byte
  in d[23:16], the low byte in d[7:0], zeros elsewhere. This is clover2.h's
  `IP517_TO_IP79(m) = ((m << 8) & 0xff0000) | (m & 0xff)`. Ty: the split applies to every SBCC
  register on IP7, IP13 and IP15; IP5, IP9 (less certain) and IP17 use d[15:0].
- The IP17 has `BOARD_SBCC_SPLIT` = 0 (`board_t.sbcc_split`): d[15:0]. Its source, besides Ty:
  IRIX's IP17 kernel clears `splitregs` in mlreset, and its intr and sendintr then read 0xbe4000d8
  and 0xbe4000fe as IP5 does ([sys/boards/ip17.inc](../sys/boards/ip17.inc)).
- The write's byte enables are ignored: the whole word is converted.

| Offset | Register | Read | Write |
|---|---|---|---|
| 0x00 + 4 id (id 0-13) | `level[id]` | value | stored; outputs recomputed |
| 0x38, 0x3c | fill | unknown | unknown |
| 0x40 + 4 id (id 0-13) | `status[id]` | the last status byte from id; **clears id's bit in idintpending**, recomputes | stored |
| 0x78, 0x7c | fill | unknown | unknown |
| 0x80 | `elevel` (id E, VME) | value; **clears eintpending and idintpending bit E (14)**, recomputes | stored; recompute |
| 0xa0 | `flevel` (id F, VME) | value; **clears fintpending and idintpending bit F (15)**, recomputes | stored; recompute |
| 0xb0 | `overrun` | value | stored |
| 0xc0 | `id` | value, initialised to the MP Bus ID | stored |
| 0xc4 / 0xc8 | `eintenable` / `eintpending` | value | stored; recompute |
| 0xcc / 0xd0 | `fintenable` / `fintpending` | value | stored; recompute |
| 0xd4 | `idintenable` | value | stored; recompute |
| 0xd8 | `idintpending` | the 16 bits as stored; bit F (15) is also set by the IO board's interrupts | stored (all 16 bits); recompute |
| 0xfc | `intxmit` | value written with the busy bit (15) clear | stored with busy clear; sends if bit 15 was set |
| other offsets < 0x100 | fill | unknown (0, logged) | unknown (logged) |

Evidence for the read side effects ([sbcc.asm:37-42](../sys/sbcc.asm#L37)): reading `status[id]`
clears id's pending bit and reading `elevel` clears eintpending - "the PROM's diagnostic checks
that"; reading `flevel` acknowledges an IO-board interrupt (the PROM tests fintpending after
seeing idintpending bit F, then reads flevel, 0xbfc067a4). All fitted to the PROM, not
documented. `overrun` as "bit id set when an interrupt arrives while the previous one is still
pending" is a GUESS.

idintpending's bits E / F are stored like the others (2026-11-14): the IP17 ide's bus 2 (SBC
registers, 0xa0115f70) writes idintpending and reads it back, which failed while they were
derived from eintpending / fintpending. An IO-board interrupt sets bit F, and reading `flevel`
clears it, as the PROM (0xbfc067a4) and IRIX 5.3's IO interrupt routine (unix.IP15 0x8000538c,
fintpending then flevel) expect; reading `elevel` clears bit E. GUESS beyond those uses. The bit
order of the masks (bit n = id n, in logical form) follows clover2.h's `INTMASK_ID0` 0x0001 ...
and its note that IP5 values are "more coherent" and converted with `IP517_TO_IP79` for IP7.

### Interrupt levels

Level bits: bit k of a level register selects SBCC output level k, k = 0-4 (clover2.h
`SBCC_LEVELBIT3/4/5/7/8` = 0x01/0x02/0x04/0x08/0x10). The names are the Cause bits those levels
reach on R3000 boards (IP3, IP4, IP5, IP7, IP8, skipping the FPU's IP6); this resolution comes
from Ty's 2018 wiring notes and matches the pin table in [cpu-board.md](cpu-board.md#interrupts).
On the IP17 levels 0-4 reach R4000 pins 0-4 ([ip17.md](ip17.md)).

`sbcc_recompute` ([sbcc.asm:131-161](../sys/sbcc.asm#L131)):

```
out = OR over id 0..15 with (idintpending & idintenable) bit id set: level[id]
    | (eintpending & eintenable ? elevel : 0)
    | (fintpending & fintenable ? flevel : 0)
out &= 0x1f
```

(`level[14]` and `level[15]` are `elevel` and `flevel`.) `out` replaces the SBCC bits 4:0 of
`node_t.isrc` and the pins are recomputed. Levels 0-4 are ORed onto Int0, Int1, Int2, Int4 and
Int5 with the other board sources. More than one bit per level register is allowed by the model;
whether the hardware allows it is unknown.

IRIX's use (Ty's 2018 notes): level 0 for IO board E/F interrupts (VME included) and Venice
(RealityEngine) FIFO / DMA / video; level 1 for the other graphics boards; level 2 for
multi-CPU "doaction" interrupts with status byte 0xab; 3 and 4 not stated.

### Sending: `intxmit`

Logical layout (clover2.h `intxmit1_s` for IP5; `intxmit2_s` for IP7 is the same 16 bits in the
split lanes):

| Bit | Field |
|---|---|
| 15 | busy (enable/busy) |
| 14:13 | unused |
| 12 | ot, destination type: 0 `SINGLE`, 1 `GROUP` |
| 11:8 | destid |
| 7:0 | status |

The bit positions assume the MIPS compiler allocates bitfields MSB first (inference in Ty's
notes). A write with bit 15 set sends at once ([sbcc.asm:504-553](../sys/sbcc.asm#L504)); busy
always reads back 0. The source id of the message is the sender's MP Bus ID (`node_t.id`). The
RealityEngine's messages come under ids the guest gives its MPG: IRIX's are 9 to 13, and 4 to 8 for
a second pipe, which CPUs 4 to 7 have too ([re-pipes.md](re-pipes.md#the-machine)).

- **SINGLE**: destid < `g_ncpus` delivers to that CPU; any other destid is dropped (logged if
  tracing).
- **GROUP**: destid is a mask of groups (clover2.h `GROUP0` 0x4, `GROUP1` 0x8). The message goes
  to every CPU whose group bit is set, **the sender included**. GUESS: CPUs 0-3 are GROUP0 and
  4-7 GROUP1 ([sbcc.asm:61-65](../sys/sbcc.asm#L61)). Fitted to ide's group interrupt test (mp
  19, 0xb007cfc0), which sends 0x9c55 (GROUP, destid 0xc) from the master and each slave and
  expects every other CPU to see it in idintpending / status[sender].

Delivery (`sbcc_deliver`, [sbcc.asm:164-175](../sys/sbcc.asm#L164)): status[source] = status byte
(source ids 0-13 only); if the source's idintpending bit is already set, set its overrun bit; set
the pending bit; recompute the target's outputs.

Every send is logged when `TRACE_SBCC` (`-t`) or `TRACE_UNKNOWN` (the default) is on.

## Emulator interface

| Function | Contract |
|---|---|
| `void sbcc_init(node_t *)` | From `node_init`: `sbcc_t.id` = MP Bus ID. Everything else starts at 0 (the node is zeroed). |
| `u32 sbcc_read(node_t *, u32 pa)` | Window read, returns the bus value. Called by `node.asm lr_sbcc` for any pa in 0x1e000000-0x1effffff. |
| `void sbcc_write(node_t *, u32 pa, u32 data, u32 be)` | Window write (`be` used only for the unknown-access log). |
| `u32 sbcc_take(node_t *, u32 pa)`, `void sbcc_free(node_t *, u32 pa)` | A lock read, and 0 written to one, in the normal window, from any thread with no lock held. `sbcc_read` and `sbcc_write` use them; with a thread per CPU `sys/mt.asm` calls them itself. |
| `void sbcc_send(u32 source_id, u32 cpu, u32 status)` | A Sync Bus interrupt from a device that isn't a CPU, SINGLE to one CPU, as `intxmit` would send it; a CPU number >= `g_ncpus` is dropped. Caller: `sys/mpg.asm` (RealityEngine GEF, ODMA, vertical retrace and IDMA interrupts; source id, CPU and status from the guest's interrupt configuration words). |
| `void sbcc_io_irq(node_t *, u32 level)` | The IO board in slot F interrupts this CPU: levels 1-7 (VME IRQ 1-7) set fintpending bit L; level 0 and IO3's levels 8-10 (SCSI0, SCSI1, ENET) all set bit 0; every level also sets idintpending bit F ([sbcc.asm:191-206](../sys/sbcc.asm#L191)). Caller: `sys/ioboard.asm`, routing by the destination CPU in the IO interrupt vector. |

Shared state: the locks' copies (`sync_locks`) are every CPU's, changed in one locked instruction or
one store (`sbcc_take`, `sbcc_free`); the target's interrupt state is written by the sender's
`intxmit`. On one host thread that needs no locking, and a target sees a message when it next runs
(its pins update at once through `r3k_set_pins`). With a thread per CPU the registers' accesses hold
the device lock, the locks' don't, and a message to a CPU on another thread posts that CPU's pins,
which its own thread gives to the core before its next quantum (`node_update_pins`, `mt_pins`:
[cpu-threads.md](cpu-threads.md)).

The IO-board mapping is a GUESS beyond the PROM and ide: clover2.h only calls fintpending "VME
interrupt pending for id F"; ide's SCSI interrupt test (io 10, 0xb008285c: SETMASK 0x100, then
fintpending & 1) waits for bit 0 through vector 0 and through vector 8. Nothing sets eintpending
(no IO board in slot E).

## Open questions

1. **intxmit source id** is the node's MP Bus ID, not the `id` register. Writing `id` changes what
   reads back and nothing else. Whether the hardware sends with the register's value is unknown.
2. **Two gates for an IO-board interrupt.** `sbcc_io_irq` sets both fintpending's bit and
   idintpending bit F, so flevel is raised through either `fintpending & fintenable` or
   idintpending bit F with idintenable bit F (and likewise E). Which enables the hardware applies
   to ids E / F, and whether idintenable gates them at all, is unknown.
3. **busy reads 0 immediately**: there is no Sync Bus timing; software that polls busy never
   waits.
4. **Overrun** semantics are a GUESS; it is never cleared except by a write.
5. **Group membership** (0-3 GROUP0, 4-7 GROUP1) and the sender hearing its own GROUP message are
   GUESSES fitted to ide mp 19.
6. **Non-zero writes in the normal lock window** are a GUESS (a take). What a write of 0 does to a
   lock this SBCC doesn't hold: the model frees it everywhere (fits mp 15).
7. **Simultaneous lock attempts** can't happen in the model; on hardware both may lose.
8. **Register reads and writes outside the struct** (0x1e400100-0x1ebfffff) and the fill words
   are unknown; the model returns 0 and logs.
9. **Status for ids 14/15**: `sbcc_deliver` doesn't store a status byte for sources E/F (there is
   no `status[14..15]` in the struct), but a non-CPU `sbcc_send` with source 14 or 15 would still
   set idintpending bit 14/15 directly.
10. **Every intxmit send is logged by default** (`TRACE_UNKNOWN` is on unless `-q`), so an MP IRIX
    run fills the log with IPIs until the 100000-line limit; possibly intended as "rare", but IPIs
    aren't rare under IRIX.
11. Not modelled: the Sync Bus arbiter and timing; IP5 / IP9 (no such board is built; the IP17's
    d[15:0] lanes are); VME through slot E.

## Sources

- [sys/sbcc.asm](../sys/sbcc.asm): the whole model.
- [sys/sys.inc](../sys/sys.inc): `sbcc_t` ([sys.inc:344-357](../sys/sys.inc#L344)), the
  interface ([sys.inc:566-569](../sys/sys.inc#L566)).
- [sys/boards/ip7family.inc](../sys/boards/ip7family.inc), [ip17.inc](../sys/boards/ip17.inc):
  `BOARD_SBCC_SPLIT` (data lanes).
- [sys/node.asm](../sys/node.asm) `lr_sbcc` / `lw_sbcc`: the 0x1e000000-0x1effffff window.
- IRIX 5.3's headers: `sys/clover2.h` (`struct sbcc`, level bits, destination types,
  `IP517_TO_IP79`), `sys/IP5.h` (lock addresses and counts).
- Related: [cpu-board.md](cpu-board.md) (interrupt pins, decode), [ioboard.md](ioboard.md) (IO3
  interrupt delivery), [re-mpg.md](re-mpg.md) (RealityEngine interrupts), [system.md](system.md),
  [ip17.md](ip17.md).
