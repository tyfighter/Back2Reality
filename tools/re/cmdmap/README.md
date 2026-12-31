# tools/re/cmdmap: the command map's static inputs

What [cmdmap.py](../cmdmap.py) `docs` merges with the traces' logs (`build/re/cmdlog/`) to write
the generated pages in [docs/re/](../../../docs/re/README.md).

| File | What it is | Made from |
|---|---|---|
| `libGLcore.scan.json` | OpenGL's FIFO stores, function by function: the commands (tag, words, `~` when a branch falls inside the run) and the calls | [fifoscan.py](../fifoscan.py) over an IDA listing ([ida/idadis.py](../ida/idadis.py)) of Ty's `libGLcore_IP7RE.idb`, a copy |
| `libgl.scan.json` | IRIS GL's | the same, a new IDA database of `libgl.so` |
| `re.so.scan.json` | The X server's RE module's | the same, `re.so` |
| `gfxinit.scan.json` | gfxinit's (the privileged commands) | the same, `gfxinit` |
| `libGLcore.structs.json` | Ty's names for the user FIFO's tags: `venice_fifo_t` alone, its named 8-byte-aligned members (what `cmdmap.py` `ty_names` reads) | [ida/idastructs.py](../ida/idastructs.py) over the same copy of `libGLcore_IP7RE.idb` |
| `cp_sgi_names.json` | SGI's names for the CP's commands, by tag: RealityEngine2's `gl/fcg_xcpcmds.h` (IRIX 6.0's `gl_dev`) through RE2's numbering, for IRIX 5.3's tags at the same numbers: INFERRED | `build/re/ucode_versions/cp15_sgi_names.json` (2026-11-27, the microcode report's Appendix A) |
| `ge_sgi_names.json` | SGI's names for the GE commands of IRIX 5.3's base `ge.u` (build ge12; its SHA-256 is in the file, and `cmdmap.py` uses the names only when `build/re/ucode/ge.u` is that file): IRIX 6.0's `gecmds.h`, carried to that build by matched routines: INFERRED | `build/re/ucode_versions/ge.json` (2026-11-27, Appendix B) |
| `gef_sgi_names.json` | SGI's names for the GE's MPG-side registers (`ge_g.h`'s `G_*`, `ge_mpg.h`'s `MPG_*`, and `ge_gef.h`'s `GEF_ENDPKT` 0x74 and `GEF_OUTCTL` 0x72) and the GEF output's conversion codes (`ge_gef.h`, `PASS` 0x00 to `F0p12A` 0x1F) | IRIX 6.0's VENICE headers (copies in `build/re/ucode_versions/include_VENICE_1101386936/`, not in git), read by a script on 2026-11-30 |

The four scans and the names were made on 2026-11-30 with IDA 8.3 (`idat.exe`, the MIPS
big-endian processor for the new databases) from IRIX 5.3's base files, as inst kept them on
`build/re/usr_full_p0.img` under `/var/inst/patchbase/usr/` ([docs/re/README.md](../../../docs/re/README.md)
"Regenerating" has the steps):

| Binary | Bytes | SHA-256 |
|---|---|---|
| `gfx/arch/IP7RE/libGLcore.so` | 2,147,580 | `1877137b1d54c82f564d3acfe9222046ec8d27aac11a2d207fbeb66e793c4ff7` |
| `gfx/arch/IP7RE/libgl.so` | 1,910,116 | `72ae03bc306878a624bbff43535b57db72f2faa65791c4d593fa1dde26c7fd57` |
| `lib/X11/dyDDX/re.so` | 1,373,968 | `c111c90b0d1d0339bc208dcc8e9c871ed0b743cbe2a899df40250e564fbb95df` |
| `gfx/gfxinit` | 178,376 | `524c75008943e9fb7d6db74ae65414573661561f78acc222ef2f78375de91e54` |
| Ty's `libGLcore_IP7RE.idb` (saved 2026-10-28; not in the repository) | 9,988,117 | `f44a5c1a66834322fbac8cd4296dcc975de9e75ec12cb15eeed61f42f42d4ad1` |

Written with them, the pages came out byte for byte as the first scans had made them.
