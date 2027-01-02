#
# build.ps1 - assemble and link everything into .\build
#
#   .\build.ps1            build
#   .\build.ps1 -Test      build, then run the directed test suite on both core builds, and the
#                          Python reference model's check of it
#   .\build.ps1 -Clean     remove what it made first, and nothing else that is in .\build
#   .\build.ps1 -NoEmu     skip the system emulator, b2r.exe (a running one has it locked)
#   .\build.ps1 -Aot DUMP  also the profiling builds b2r_aot.exe and getest_aot.exe, with the
#                          GE code of DUMP (b2r -j) as a static image (tools/re/geaot.py)
#   .\build.ps1 -AotDll DUMP  also that image as build\geaot_NAME.dll (NAME = DUMP's), with its PDB
#                          and geaot_NAME_ida.py, for IDA (docs/re-ge.md "The GE code in IDA")
#   .\build.ps1 -Check     also build\getest_chk.exe, raster.asm's kept plane-table decode and its
#                          decoded textures checked at every use (RASTER_CHECK; tools\re\texchk.py)
#
# Two builds of the R3000 core and its test runner, differing in the partial word store behaviour
# (r3k.inc, R3K_PSTORE), which is fixed when the core is assembled:
#   build\r3ktest.exe       partial stores invalidate the cache line (Power Series; default)
#   build\r3ktest_rmw.exe   2-cycle read-modify-write (Personal IRIS, Indigo): -dR3K_PSTORE_RMW
#
# The programs a regression runs are linked a second time, into build\inproc\*.dll, which
# tools/re/regress.py calls in its own process (test/inproc.asm, tools/re/inproc.py).
#
# Tool locations are the ones on this machine; override with $env:NASM / $env:LINK / $env:SDKLIB /
# $env:CLANGCL / $env:VULKAN_SDK.
#
param([switch]$Test, [switch]$Clean, [switch]$NoEmu, [string]$Aot = "", [string]$AotDll = "",
      [switch]$Check)

$ErrorActionPreference = "Stop"
$root  = $PSScriptRoot
$out   = Join-Path $root "build"
$nasm  = if ($env:NASM)   { $env:NASM }   else { "C:\bin\nasm\v3.02\nasm.exe" }
$link  = if ($env:LINK)   { $env:LINK }   else { "C:\Program Files\Microsoft Visual Studio\18\Professional\VC\Tools\MSVC\14.51.36231\bin\Hostx64\x64\link.exe" }
$sdk   = if ($env:SDKLIB) { $env:SDKLIB } else { "C:\Program Files (x86)\Windows Kits\10\Lib\10.0.26100.0\um\x64" }
$rc    = if ($env:RC)     { $env:RC }     else { "C:\Program Files (x86)\Windows Kits\10\bin\10.0.26100.0\x64\rc.exe" }
$clang = if ($env:CLANGCL) { $env:CLANGCL } else { "C:\Program Files\Microsoft Visual Studio\18\Professional\VC\Tools\Llvm\x64\bin\clang-cl.exe" }

# -Clean removes only what this script makes.  .\build also has what no build can make again: the
# machines' disks, the recordings that the tests replay, the scripts of past work (build\README.txt).
if ($Clean) {
    foreach ($d in @("bench", "emu", "gfx", "inproc", "r10k", "r3k", "r4k", "repipe", "rmw", "tests")) {
        $dir = Join-Path $out $d
        if (Test-Path $dir) { Remove-Item -Recurse -Force $dir }
    }
    Get-ChildItem $out -File -ErrorAction SilentlyContinue | Where-Object {
        $_.Extension -in ".exe", ".dll", ".pdb", ".map" -or $_.Name -like "geaot_*_ida.py" } | Remove-Item -Force
}
New-Item -ItemType Directory -Force $out | Out-Null
New-Item -ItemType Directory -Force (Join-Path $out "tests") | Out-Null

$inc = @("-I$root\r3k\", "-I$root\r4k\", "-I$root\r10k\", "-I$root\sys\", "-I$root\test\", "-I$root\gfx\", "-I$root\host\", "-I$root\ui\")

# Every executable is linked as a release build: the project builds and debugs in release mode
# at all times (Ty, 2026-12-08).  /debug writes the PDB; /incremental:no keeps link.exe from
# linking incrementally, which /debug turns on by default.  An incremental relink keeps the
# earlier layout, puts what changed where there is room and pads, so a build's code placement
# depended on the builds before it, and an A/B of two builds compared their link histories as
# well.
$lflags = @("/nologo", "/subsystem:console", "/entry:main", "/nodefaultlib", "/largeaddressaware",
            "/debug", "/incremental:no")
# The small tables that the linker gathers from many modules go into .rdata, and the code for a CPU
# without AVX-512 (sys\hostcpu.inc) behind the other code: a section of its own takes up to 551 bytes
# more of the file.
$lflags += "/merge:.v3text=.text"
$lflags += "cpufx", "kjt", "kjd", "kol", "marray", "pinit", "parray", "gjt", "cjt" | ForEach-Object { "/merge:.$_=.rdata" }

function Assemble($src, $obj, $defs) {
    & $nasm -f win64 -g -Werror=all --before "cpu noevex" @inc @defs -o $obj $src
    if ($LASTEXITCODE -ne 0) { throw "nasm failed: $src" }
}

# Which host CPU a program runs on (docs/host-cpu.md): every program and every DLL with code for more than one
# has hostcpu.obj.  "cpu noevex" above: an instruction that needs AVX-512 is an error outside the code that
# hostcpu.inc marks as AVX-512's.
$emudir = Join-Path $out "emu"
New-Item -ItemType Directory -Force $emudir | Out-Null
$hostcpu = Join-Path $emudir "hostcpu.obj"
Assemble (Join-Path $root "sys\hostcpu.asm") $hostcpu @()
$ptrs = Join-Path $emudir "ptrs.obj"                 # (it calls ptrs_start: the tables of sys\ptrs.inc)
Assemble (Join-Path $root "sys\ptrs.asm") $ptrs @()
$hostcpu = @($hostcpu, $ptrs)

# ── the CPUs' core (docs/r4k.md) ────────────────────────────────────────────────────────────────
# One for the R4000, the R10000 and the R3000: r4k_core says which of them a run has (r4k\r4k.inc).  The
# caches that the R10000 and the R3000 have of their own are in r10k\ and r3k\, and r3k\r3kfast.asm is
# the R3000 boards' way to it (docs/fast-core.md).  It has no board knowledge.
$r3kdir = Join-Path $out "r3k"
$r4kdir = Join-Path $out "r4k"
New-Item -ItemType Directory -Force $r3kdir, $r4kdir | Out-Null
$coreobjs = @()
foreach ($src in @("r4k\r4k.asm", "r4k\r4kdec.asm", "r4k\r4kmmu.asm", "r4k\r4kfpu.asm", "r4k\r4kcache.asm",
                   "r4k\r4kjit.asm", "r10k\r10kcache.asm", "r3k\r3kcache.asm")) {
    $obj = Join-Path $r4kdir ([IO.Path]::GetFileNameWithoutExtension($src) + ".obj")
    Assemble (Join-Path $root $src) $obj @()
    $coreobjs += $obj
}
$fastobj = Join-Path $r3kdir "r3kfast.obj"
Assemble (Join-Path $root "r3k\r3kfast.asm") $fastobj @()

# ── the R3000's test programs, once per build ───────────────────────────────────────────────────
$builds = @(
    @{ Dir = $r3kdir;                   Exe = "r3ktest.exe";     Defs = @() },
    @{ Dir = (Join-Path $out "rmw");    Exe = "r3ktest_rmw.exe"; Defs = @("-dR3K_PSTORE_RMW") }
)
foreach ($b in $builds) {
    New-Item -ItemType Directory -Force $b.Dir | Out-Null
    $objs = @()
    foreach ($src in @("r3k\r3k_decode.asm", "r3k\r3k.asm", "sys\testbus.asm", "test\runner.asm")) {
        $path = Join-Path $root $src
        if (-not (Test-Path $path)) { continue }
        $obj = Join-Path $b.Dir ([IO.Path]::GetFileNameWithoutExtension($src) + ".obj")
        Assemble $path $obj $b.Defs
        $objs += $obj
    }
    $exe = Join-Path $out $b.Exe
    & $link @lflags `
        "/out:$exe" @objs @coreobjs $fastobj $hostcpu "$sdk\kernel32.lib"
    if ($LASTEXITCODE -ne 0) { throw "link failed" }
}

# ── the R4000's and the R10000's ────────────────────────────────────────────────────────────────
# build\r4ktest.exe and build\r10ktest.exe run the .r4kt test images (test\r4k\runner4.asm;
# test\r4k\README.md for the images and the reference model; -J with the page JIT, r4k\r4kjit.asm; -I
# with IRIX 6.5's refills done natively, sys\irixr4k.asm and sys\irixr10k.asm).
$irixobjs = @()
foreach ($m in @("irixr4k", "irixr10k")) {
    Assemble (Join-Path $root "sys\$m.asm") (Join-Path $r4kdir "$m.obj") @()
    $irixobjs += Join-Path $r4kdir "$m.obj"
}
foreach ($b in @(@{ Exe = "r4ktest"; Defs = @() }, @{ Exe = "r10ktest"; Defs = @("-dTEST_R10K") })) {
    $obj = Join-Path $r4kdir "$($b.Exe).obj"
    Assemble (Join-Path $root "test\r4k\runner4.asm") $obj $b.Defs
    & $link @lflags "/out:$(Join-Path $out "$($b.Exe).exe")" $obj @irixobjs @coreobjs `
        (Join-Path $r3kdir "r3k_decode.obj") $hostcpu "$sdk\kernel32.lib"
    if ($LASTEXITCODE -ne 0) { throw "link failed: $($b.Exe).exe" }
}

# ── the RealityEngine graphics (gfx\): shaders, the modules, gfxview.exe and getest.exe ─────────
# GLSL compute shaders -> SPIR-V with the Vulkan SDK's tools by gfx\shrink.py, which keeps them
# small; gfx\vk.asm incbins them from build\gfx (NAME.comp -> NAME.spv; venice HLE's GL pipeline's
# gl.vert / gl.frag -> gl_vert.spv / gl_frag.spv), each once: what differs from a run or a pipeline
# to the next, the frame buffer's size for one, is specialization constants (gfx\layout.py SPEC).
# The compilers run at once.  tools\re\spvsame.py says whether two versions do the same.  The
# gfx modules don't depend on the board, so they are assembled once and linked into b2r.exe.
# gfxview.exe draws a GE output stream file (tools\re\repipe --rast) and getest.exe runs the i860
# JIT (with -t, the whole pipe) - the checks against the reference model.  sys\log.asm is here for
# those two (b2r.exe has its own); geaot_none.asm is the empty profiling image.
$vksdk = if ($env:VULKAN_SDK) { $env:VULKAN_SDK } else { "C:\src\VulkanSDK\1.4.363.0" }
$gfxout = Join-Path $out "gfx"
New-Item -ItemType Directory -Force $gfxout | Out-Null
# gfx\layout.py's table writes build\gfx\layout.inc (gfx.inc includes it) and layout.glsl (the
# shaders'): the frame buffer's bands, the bins buffer and the draw list's records, named once
& python -I -X utf8 (Join-Path $root "gfx\layout.py") $gfxout
if ($LASTEXITCODE -ne 0) { throw "layout.py failed" }
$shaders = foreach ($sh in Get-ChildItem (Join-Path $root "gfx\shaders\*"), (Join-Path $root "ui\*") -Include *.comp, *.vert, *.frag) {
    $name = if ($sh.Extension -eq ".comp") { $sh.BaseName } else { $sh.Name.Replace(".", "_") }
    $p = Start-Process -FilePath python -NoNewWindow -PassThru -ArgumentList `
        "-I -X utf8 `"$root\gfx\shrink.py`" `"$($sh.FullName)`" `"$(Join-Path $gfxout "$name.spv")`" `"-I$gfxout`""
    $null = $p.Handle                             # (Windows PowerShell gives an exit code only so)
    @{ Name = $sh.Name; P = $p }
}
foreach ($s in $shaders) {
    $s.P.WaitForExit()
    if ($s.P.ExitCode -ne 0) { throw "shrink.py failed: $($s.Name)" }
}
$gfxinc = @("-I$root\gfx\", "-I$gfxout\")
foreach ($src in @("gfx\raster.asm", "gfx\gef.asm", "gfx\vk.asm", "gfx\screen.asm", "gfx\vof.asm", "gfx\capture.asm", "gfx\i860jit.asm", "gfx\cp.asm", "gfx\pipe.asm", "gfx\hle.asm", "gfx\hlex.asm", "gfx\hlegl.asm", "gfx\pstat.asm", "gfx\gework.asm", "gfx\vkthread.asm", "gfx\pipes.asm",
                   "gfx\gfxview.asm", "gfx\test\getest.asm", "sys\log.asm", "sys\logf.asm", "gfx\geaot_none.asm",
                   "sys\osutil.asm", "sys\mem.asm", "sys\ptrs.asm", "sys\wtext.asm")) {
    Assemble (Join-Path $root $src) (Join-Path $gfxout ([IO.Path]::GetFileNameWithoutExtension($src) + ".obj")) $gfxinc
}
# gef.asm again for the GEs on threads of their own (its header): gefw.obj
Assemble (Join-Path $root "gfx\gef.asm") (Join-Path $gfxout "gefw.obj") ($gfxinc + @("-dGEF_W"))
function GfxObj($name) { Join-Path $gfxout "$name.obj" }
$gfxmods = @((GfxObj "pipes"), (GfxObj "raster"), (GfxObj "gef"), (GfxObj "vk"), (GfxObj "screen"), (GfxObj "vof"), (GfxObj "capture"), (GfxObj "i860jit"), (GfxObj "cp"), (GfxObj "pipe"), (GfxObj "hle"), (GfxObj "hlex"), (GfxObj "hlegl"), (GfxObj "pstat"), (GfxObj "gework"), (GfxObj "vkthread"), (GfxObj "gefw"),
              (GfxObj "geaot_none"), (GfxObj "osutil"), (GfxObj "mem"))
& $link @lflags `
    "/out:$(Join-Path $out 'gfxview.exe')" (GfxObj "raster") (GfxObj "gef") (GfxObj "vk") (GfxObj "screen") (GfxObj "vof") (GfxObj "capture") (GfxObj "gfxview") (GfxObj "log") (GfxObj "logf") (GfxObj "pstat") (GfxObj "vkthread") (GfxObj "pipes") `
    (GfxObj "osutil") (GfxObj "mem") $hostcpu "$sdk\kernel32.lib" "$sdk\user32.lib" "$sdk\dwmapi.lib" "$vksdk\Lib\vulkan-1.lib"
if ($LASTEXITCODE -ne 0) { throw "link failed: gfxview.exe" }
& $link @lflags `
    "/out:$(Join-Path $out 'getest.exe')" (GfxObj "i860jit") (GfxObj "cp") (GfxObj "pipe") (GfxObj "hle") (GfxObj "hlex") (GfxObj "hlegl") (GfxObj "pstat") (GfxObj "getest") (GfxObj "gework") (GfxObj "gefw") (GfxObj "pipes") `
    (GfxObj "log") (GfxObj "logf") (GfxObj "raster") (GfxObj "vof") (GfxObj "gef") (GfxObj "geaot_none") `
    (GfxObj "osutil") (GfxObj "mem") $hostcpu "$sdk\kernel32.lib" "$sdk\bcrypt.lib"
if ($LASTEXITCODE -ne 0) { throw "link failed: getest.exe" }
# A test library has no start: its modules' arrays are in its own data (-dMEM_STATIC, sys\mem.inc),
# and memory is an allocation of Windows' for each thing (test\plainmem.asm, in sys\mem.asm's place).
# One with texts in UTF-16 (sys\wtext.inc) or tables of addresses (sys\ptrs.inc) has what makes them as its
# entry point.
$libinc = @("-dMEM_STATIC") + $gfxinc
Assemble (Join-Path $root "test\plainmem.asm") (GfxObj "plainmem") @()
# memtest.dll: the emulator's memory itself (sys\mem.asm), for test\memtest.py; -Test runs it
Assemble (Join-Path $root "test\memtest.asm") (GfxObj "memtest") @()
$exports = @("mem_start", "mem_get", "mem_take", "mem_commit", "mem_give", "more_arrays", "no_arrays", "g_real,DATA",
             "g_fail,DATA", "g_arrays,DATA", "g_arrays_n,DATA", "g_mem_base,DATA", "g_mem_end,DATA", "g_mem_n,DATA",
             "g_mem_tab,DATA", "g_blk_n,DATA", "g_blk_tab,DATA") | ForEach-Object { "/export:$_" }
& $link /nologo /dll /noentry /nodefaultlib /debug /incremental:no /noimplib /noexp @exports `
    "/out:$(Join-Path $out 'memtest.dll')" (GfxObj "memtest") (GfxObj "mem") (GfxObj "logf") $ptrs "$sdk\kernel32.lib"
if ($LASTEXITCODE -ne 0) { throw "link failed: memtest.dll" }
# irixcurtest.exe: sys\irixcur.asm's search and formula on a made-up guest RAM (IRIX 5.3's and
# 6.2's venice_data among decoys); -Test runs it
Assemble (Join-Path $root "sys\irixcur.asm") (GfxObj "irixcur_test") $libinc
Assemble (Join-Path $root "test\irixcurtest.asm") (GfxObj "irixcurtest") @()
& $link @lflags `
    "/out:$(Join-Path $out 'irixcurtest.exe')" (GfxObj "irixcurtest") (GfxObj "irixcur_test") (GfxObj "logf") "$sdk\kernel32.lib"
if ($LASTEXITCODE -ne 0) { throw "link failed: irixcurtest.exe" }
# mousetest.exe: sys\mouse.asm's host mode and sys\irixptr.asm (the guest's pointer put where the
# host's cursor is) against a simulated IRIX: its DUART, blocks, idevPtrInfo and X server; -Test runs it
Assemble (Join-Path $root "sys\mouse.asm") (GfxObj "mouse_test") $libinc
Assemble (Join-Path $root "sys\irixptr.asm") (GfxObj "irixptr_test") $libinc
Assemble (Join-Path $root "test\mousetest.asm") (GfxObj "mousetest") @()
& $link @lflags `
    "/out:$(Join-Path $out 'mousetest.exe')" (GfxObj "mousetest") (GfxObj "mouse_test") (GfxObj "irixptr_test") (GfxObj "logf") (GfxObj "ptrs") "$sdk\kernel32.lib"
if ($LASTEXITCODE -ne 0) { throw "link failed: mousetest.exe" }
# cdromtest.exe: a CD-ROM drive whose disc comes and goes (sys\scsidev.asm), and folders made CD
# images (host\iso9660.asm), for test\cdromtest.py to check; -Test runs it
Assemble (Join-Path $root "sys\scsidev.asm") (GfxObj "scsidev_test") $libinc
Assemble (Join-Path $root "host\iso9660.asm") (GfxObj "iso9660_test") $libinc
Assemble (Join-Path $root "host\irixfile.asm") (GfxObj "irixfile_test") $libinc
Assemble (Join-Path $root "test\cdromtest.asm") (GfxObj "cdromtest") @()
& $link @lflags `
    "/out:$(Join-Path $out 'cdromtest.exe')" (GfxObj "cdromtest") (GfxObj "scsidev_test") (GfxObj "iso9660_test") (GfxObj "irixfile_test") (GfxObj "osutil") (GfxObj "plainmem") $ptrs "$sdk\kernel32.lib"
if ($LASTEXITCODE -ne 0) { throw "link failed: cdromtest.exe" }
# naptest.dll: whether an IP17's guest works or only waits (sys\ip17.asm ip17_after), for
# test\naptest.py, which plays the R4000's runs; -Test runs it
Assemble (Join-Path $root "sys\ip17.asm") (GfxObj "ip17_test") (@("-dBOARD_IP17", "-dCRIMSONTEST") + $libinc)
Assemble (Join-Path $root "test\naptest.asm") (GfxObj "naptest") @()
$exports = @("ip17_after", "nap_at,DATA", "g_idle_active,DATA", "g_ram,DATA", "g_ram_size,DATA") | ForEach-Object { "/export:$_" }
& $link /nologo /dll /noentry /nodefaultlib /debug /incremental:no /noimplib /noexp @exports `
    "/out:$(Join-Path $out 'naptest.dll')" (GfxObj "naptest") (GfxObj "ip17_test") (GfxObj "logf")
if ($LASTEXITCODE -ne 0) { throw "link failed: naptest.dll" }
# crimsontest.dll: the Crimson's drawing words through its CPU's queue and one at a time (sys\ip17.asm
# "Posted stores", sys\mpg.asm mpg_p3way_n), the GEs' stores the other way (sys\mpg.asm oq_put), and the
# fixes of IRIX 6.2's kernel (sys\irixfix.asm), for test\crimsontest.py, which plays the CPU, the GEs and
# the kernel; -Test runs it
Assemble (Join-Path $root "sys\mpg.asm") (GfxObj "mpg_test") (@("-dCRIMSONTEST") + $libinc)
Assemble (Join-Path $root "sys\irixfix.asm") (GfxObj "irixfix17_test") (@("-dBOARD_IP17") + $libinc)
Assemble (Join-Path $root "test\crimsontest.asm") (GfxObj "crimsontest") $libinc
$exports = @("play", "ip17_posts", "g_log,DATA", "g_log_n,DATA", "g_bad,DATA", "crimson_at,DATA", "mpg_places,DATA", "g_pipes,DATA",
             "g_ps,DATA", "p3way,DATA", "p3way_sel,DATA", "engines", "os_vfree", "g_ram,DATA", "g_ram_size,DATA",
             "g_kernel,DATA", "ip17_irixfix_board", "g_kfix_off,DATA", "g_written,DATA") | ForEach-Object { "/export:$_" }
& $link /nologo /dll /entry:ptrs_start /nodefaultlib /debug /incremental:no /noimplib /noexp @exports `
    "/out:$(Join-Path $out 'crimsontest.dll')" (GfxObj "crimsontest") (GfxObj "ip17_test") (GfxObj "mpg_test") (GfxObj "irixfix17_test") (GfxObj "logf") (GfxObj "ptrs") (GfxObj "osutil") (GfxObj "plainmem") "$sdk\kernel32.lib"
if ($LASTEXITCODE -ne 0) { throw "link failed: crimsontest.dll" }
# onyxtest.dll: the Onyx's boards (sys\ip19.asm, io4.asm, s1scsi.asm, epcnet.asm, aso.asm, asoser.asm,
# sysctlr.asm, fcg.asm), the clock (sys\ds1216.asm) and IRIX 6.5's fix (sys\irixfix.asm), for
# test\onyxtest.py, which plays the CPUs, the disks, the wire, the sound's and the serial ports' other
# ends and the graphics pipe; -Test runs it
$onyxmods = @("ip19", "io4", "s1scsi", "epcnet", "aso", "asoser", "sysctlr", "fcg", "irixfix")
foreach ($m in $onyxmods) { Assemble (Join-Path $root "sys\$m.asm") (GfxObj "${m}_test") (@("-dBOARD_IP19", "-dONYXTEST") + $libinc) }
Assemble (Join-Path $root "sys\ds1216.asm") (GfxObj "ds1216_test") $libinc
Assemble (Join-Path $root "test\onyxtest.asm") (GfxObj "onyxtest") $libinc
$exports = @("node_bus_read=ip19_node_bus_read", "node_bus_write=ip19_node_bus_write", "node_tick=ip19_node_tick",
             "node_init=ip19_node_init", "ip19_setup", "ip19_int", "ip19_rtc", "ip19_due", "ip19_run", "ip19_dma_in", "ip19_dma_out",
             "io4_reset", "io4_tick_all", "io4_due", "io4_map", "epc_line", "io4_flash_load", "io4_duart_rx", "fcg_reset",
             "fcg_retrace", "fcg_overrun", "fcg_gef_int", "fcg_odma", "fcg_pk_config", "fcg_pk_pixel", "sc_reset", "rtc_init",
             "g_calls,DATA", "g_names,DATA", "g_places,DATA", "g_arrays,DATA", "g_arrays_end,DATA", "g_crooked,DATA",
             "g_io4_nvram,DATA", "g_node,DATA",
             "g_ram,DATA", "g_prom,DATA", "g_r4k_ctx,DATA", "g_dev_now,DATA", "g_pipes,DATA", "g_sx,DATA",
             "lance_idprom,DATA", "g_npipes,DATA", "g_ncpus,DATA", "mt_works,DATA", "g_ram_size,DATA", "g_prom_mask,DATA", "g_cpu_hz,DATA",
             "g_dev_host,DATA", "g_fcg,DATA", "g_pipe_nge,DATA", "g_trace,DATA", "g_quit,DATA", "g_idle_active,DATA", "g_idle_off,DATA", "g_skip_hold,DATA", "g_family,DATA",
             "mt19_bus_read", "mt19_bus_write", "wg_hand", "wg_flush", "mt_pins=ip19_mt_pins", "posts_cpu", "posts_int", "g_mt,DATA",
             "mt19_woke", "mt19_find", "cues_none", "park_cue", "g_parked,DATA", "ip19_irixfix_kernel", "g_kfix_off,DATA",
             "g_net_on,DATA", "g_net_taken,DATA", "g_net_unwanted,DATA",
             "g_aso,DATA", "asoser_plug,DATA", "g_snd_trim,DATA", "g_gain,DATA", "cpu_init") | ForEach-Object { "/export:$_" }
& $link /nologo /dll /entry:ptrs_start /nodefaultlib /debug /incremental:no /noimplib /noexp @exports `
    "/out:$(Join-Path $out 'onyxtest.dll')" (GfxObj "onyxtest") (GfxObj "ds1216_test") (GfxObj "logf") @($onyxmods | ForEach-Object { GfxObj "${_}_test" }) $hostcpu "$sdk\kernel32.lib"
if ($LASTEXITCODE -ne 0) { throw "link failed: onyxtest.dll" }
# linktest.dll: B2R's own machine on the guest's Ethernet (host\link.asm), for test\linktest.py,
# which plays the guest; -Test runs it
Assemble (Join-Path $root "host\link.asm") (GfxObj "link_test") $libinc
Assemble (Join-Path $root "test\linktest.asm") (GfxObj "linktest") @()
$exports = @("link_tx", "link_alien", "link_tick", "link_rx_peek", "link_rx_pop", "link_rx_drop", "link_open",
             "link_put", "link_get", "link_shut", "link_close", "link_wait", "link_udp", "link_answer", "link_wake",
             "link_pending", "g_dev_now,DATA") | ForEach-Object { "/export:$_" }
& $link /nologo /dll /noentry /nodefaultlib /debug /incremental:no /noimplib /noexp @exports `
    "/out:$(Join-Path $out 'linktest.dll')" (GfxObj "linktest") (GfxObj "link_test") (GfxObj "osutil") (GfxObj "plainmem") $ptrs "$sdk\kernel32.lib"
if ($LASTEXITCODE -ne 0) { throw "link failed: linktest.dll" }
# copytest.dll: files into IRIX and out of it (host\copy.asm), for test\copytest.py, which plays
# IRIX; -Test runs it
Assemble (Join-Path $root "host\copy.asm") (GfxObj "copy_test") $libinc
Assemble (Join-Path $root "test\copytest.asm") (GfxObj "copytest") @()
$exports = @("copy_new", "copy_queue", "copy_answer", "copy_stop", "copy_tick", "copy_name", "os_vfree", "g_calls,DATA",
             "g_places,DATA", "g_rtc_date,DATA", "g_rtc_years,DATA") | ForEach-Object { "/export:$_" }
& $link /nologo /dll /entry:wtext_start /nodefaultlib /debug /incremental:no /noimplib /noexp @exports `
    "/out:$(Join-Path $out 'copytest.dll')" (GfxObj "copytest") (GfxObj "copy_test") (GfxObj "irixfile_test") (GfxObj "osutil") (GfxObj "ptrs") (GfxObj "wtext") (GfxObj "plainmem") "$sdk\kernel32.lib" "$sdk\user32.lib"
if ($LASTEXITCODE -ne 0) { throw "link failed: copytest.dll" }
# sharetest.dll: the folders that Windows and IRIX both use (host\share.asm) and their file server
# (host\nfs.asm), for test\sharetest.py, which plays IRIX's client; -Test runs it
foreach ($m in "share", "nfs") { Assemble (Join-Path $root "host\$m.asm") (GfxObj "${m}_test") $libinc }
Assemble (Join-Path $root "test\sharetest.asm") (GfxObj "sharetest") $libinc
$exports = @("nfs_call", "nfs_report", "share_init", "share_add", "share_drop", "share_tick", "share_enter", "share_leave",
             "share_idle", "drop_new", "drop_add", "drop_used", "drop_taken", "stage_seen", "if_stored", "if_shown", "if_device", "g_slow,DATA",
             "g_shares_ptr,DATA", "g_text,DATA", "g_text_n,DATA", "g_places,DATA", "g_volume,DATA", "g_real,DATA",
             "g_other,DATA", "g_set,DATA") | ForEach-Object { "/export:$_" }
& $link /nologo /dll /entry:ptrs_start /nodefaultlib /debug /incremental:no /noimplib /noexp @exports `
    "/out:$(Join-Path $out 'sharetest.dll')" (GfxObj "sharetest") (GfxObj "share_test") (GfxObj "nfs_test") (GfxObj "irixfile_test") (GfxObj "osutil") (GfxObj "ptrs") (GfxObj "plainmem") "$sdk\kernel32.lib" "$sdk\user32.lib" "$sdk\ntdll.lib"
if ($LASTEXITCODE -ne 0) { throw "link failed: sharetest.dll" }
# droptest.dll: files dropped on a place in IRIX (host\drop.asm, host\xclient.asm), for
# test\droptest.py, which plays IRIX's X server and its desktop; -Test runs it
foreach ($m in "drop", "xclient") { Assemble (Join-Path $root "host\$m.asm") (GfxObj "${m}_test") $libinc }
Assemble (Join-Path $root "test\droptest.asm") (GfxObj "droptest") $libinc
$exports = @("drop_files", "drop_tick", "g_calls,DATA", "g_places,DATA", "g_real,DATA", "g_now,DATA", "g_fail,DATA",
             "g_blocks,DATA", "g_nothread,DATA", "g_nomutex,DATA", "g_mutexes,DATA", "g_handles,DATA",
             "g_crooked,DATA", "g_mounted,DATA") | ForEach-Object { "/export:$_" }
& $link /nologo /dll /entry:wtext_start /nodefaultlib /debug /incremental:no /noimplib /noexp @exports `
    "/out:$(Join-Path $out 'droptest.dll')" (GfxObj "droptest") (GfxObj "drop_test") (GfxObj "xclient_test") (GfxObj "osutil") (GfxObj "ptrs") (GfxObj "wtext") (GfxObj "plainmem") "$sdk\kernel32.lib"
if ($LASTEXITCODE -ne 0) { throw "link failed: droptest.dll" }
# dragouttest.dll: files dragged out of the window (host\dragout.asm, host\xclient.asm), for
# test\dragouttest.py, which plays IRIX, the window, Windows' drag and drop and the person; -Test
# runs it
Assemble (Join-Path $root "host\dragout.asm") (GfxObj "dragout_test") $libinc
Assemble (Join-Path $root "test\dragouttest.asm") (GfxObj "dragouttest") $libinc
$exports = @("out_push", "out_request", "os_valloc", "os_vfree", "g_calls,DATA", "g_names,DATA", "g_places,DATA",
             "g_real,DATA", "g_fail,DATA", "g_blocks,DATA", "g_crooked,DATA", "g_windows,DATA",
             "g_scr_press,DATA") | ForEach-Object { "/export:$_" }
& $link /nologo /dll /entry:wtext_start /nodefaultlib /debug /incremental:no /noimplib /noexp @exports `
    "/out:$(Join-Path $out 'dragouttest.dll')" (GfxObj "dragouttest") (GfxObj "dragout_test") (GfxObj "xclient_test") (GfxObj "irixfile_test") (GfxObj "osutil") (GfxObj "ptrs") (GfxObj "wtext") (GfxObj "plainmem") "$sdk\kernel32.lib"
if ($LASTEXITCODE -ne 0) { throw "link failed: dragouttest.dll" }
# screentest.dll: the window with the mouse and the keyboard (gfx\screen.asm), for
# test\screentest.py, which plays Windows, the person and the guest; -Test runs it
Assemble (Join-Path $root "test\screentest.asm") (GfxObj "screentest") $libinc
Assemble (Join-Path $root "gfx\screen.asm") (GfxObj "screen_test") $libinc
$exports = @("call_it", "screen_init", "scr_layout", "scr_leave", "scr_return", "scr_let_go", "scr_keep",
             "scr_place", "scr_want", "sized", "spot", "g_scr_popup,DATA", "owned", "scr_own", "g_scr_home,DATA",
             "scr_pump", "close_asked", "g_scr_close,DATA", "g_vk_closed,DATA",
             "scr_over", "scr_pressed", "out_told", "g_calls,DATA", "g_names,DATA", "g_places,DATA",
             "g_crooked,DATA", "g_spoilt,DATA", "g_pipes,DATA", "g_npipes,DATA", "g_scr_out,DATA",
             "g_scr_press,DATA", "g_ms_ring,DATA", "g_ms_head,DATA", "g_ms_tail,DATA", "g_ms_host,DATA",
             "g_ms_hpos,DATA", "g_ms_rdx,DATA", "g_ms_rdy,DATA", "g_ms_wall,DATA", "g_kb_ring,DATA",
             "g_ms_bx,DATA", "g_ms_by,DATA", "g_ms_pipe,DATA", "g_ms_warp,DATA", "g_ms_hot,DATA", "g_ms_hot_ok,DATA",
             "g_ms_wseq,DATA",
             "g_kb_head,DATA", "g_kb_tail,DATA", "g_cur_blank,DATA",
             "g_host_cursor,DATA", "g_vk_none,DATA", "g_vk_quiet,DATA", "g_windows,DATA") | ForEach-Object { "/export:$_" }
& $link /nologo /dll /entry:ptrs_start /nodefaultlib /debug /incremental:no /noimplib /noexp @exports `
    "/out:$(Join-Path $out 'screentest.dll')" (GfxObj "screentest") (GfxObj "screen_test") (GfxObj "ptrs")
if ($LASTEXITCODE -ne 0) { throw "link failed: screentest.dll" }
# soundtest.dll: the Audio/Serial Option's sound on its way to Windows (host\sound.asm), for
# test\soundtest.py, which plays Windows, the outputs, the time and the board; -Test runs it
Assemble (Join-Path $root "test\soundtest.asm") (GfxObj "soundtest") @("-dMEM_STATIC", "-I", "$root\test\", "-I", "$root\host\")
$exports = @("snd_open", "snd_close", "snd_format", "snd_words", "snd_running", "gain", "call_mx",
             "g_calls,DATA", "g_names,DATA", "g_crooked,DATA", "g_com,DATA", "g_thunks,DATA",
             "g_snd_trim,DATA", "g_snd_out,DATA", "runouts,DATA", "slower,DATA", "margin,DATA",
             "target,DATA", "level,DATA", "r_put,DATA", "r_get,DATA", "d_rate,DATA", "d_period,DATA",
             "d_excl,DATA", "d_form,DATA", "started,DATA", "g_snd_playing,DATA") | ForEach-Object { "/export:$_" }
& $link /nologo /dll /entry:ptrs_start /nodefaultlib /debug /incremental:no /noimplib /noexp @exports `
    "/out:$(Join-Path $out 'soundtest.dll')" (GfxObj "soundtest") (GfxObj "ptrs")
if ($LASTEXITCODE -ne 0) { throw "link failed: soundtest.dll" }
# serialtest.dll: what its serial ports lead to (host\serial.asm), for test\serialtest.py, which plays
# Windows with a COM port and the program at a pipe's other end; -Test runs it
Assemble (Join-Path $root "test\serialtest.asm") (GfxObj "serialtest") @("-dMEM_STATIC", "-I", "$root\test\", "-I", "$root\host\")
$exports = @("ser_open", "ser_read", "ser_room", "ser_put", "ser_kick", "ser_set", "ser_lines", "ser_state",
             "g_calls,DATA", "g_names,DATA", "g_crooked,DATA", "asoser_plug,DATA") | ForEach-Object { "/export:$_" }
& $link /nologo /dll /noentry /nodefaultlib /debug /incremental:no /noimplib /noexp @exports `
    "/out:$(Join-Path $out 'serialtest.dll')" (GfxObj "serialtest") $ptrs
if ($LASTEXITCODE -ne 0) { throw "link failed: serialtest.dll" }
# nettest.dll: the Ethernet on the computer's network (host\net.asm), for test\nettest.py, which plays
# Windows with its adapters, Npcap, the time and the board; -Test runs it
Assemble (Join-Path $root "test\nettest.asm") (GfxObj "nettest") @("-dMEM_STATIC", "-I", "$root\test\", "-I", "$root\host\")
$exports = @("net_open", "net_filter", "net_tx", "net_tx_room", "net_tx_kick", "net_rx_peek", "net_rx_pop", "net_report",
             "net_crc", "g_calls,DATA", "g_names,DATA", "g_crooked,DATA", "g_pcap,DATA") | ForEach-Object { "/export:$_" }
& $link /nologo /dll /entry:ptrs_start /nodefaultlib /debug /incremental:no /noimplib /noexp @exports `
    "/out:$(Join-Path $out 'nettest.dll')" (GfxObj "nettest") (GfxObj "logf") (GfxObj "ptrs")
if ($LASTEXITCODE -ne 0) { throw "link failed: nettest.dll" }
# uitest.dll: the menus "Copy files", "Shared folders" and "Desktop size", their dialogs, and the
# question before a window closes (host\copyui.asm, shareui.asm, sizeui.asm, control.asm, dialog.asm)
# with the copies, the folders and the pipes' video formats behind them, for test\uitest.py, which
# plays IRIX and the person; run by hand
foreach ($m in "copyui", "shareui", "sizeui", "control", "dialog") { Assemble (Join-Path $root "host\$m.asm") (GfxObj "${m}_test") $libinc }
Assemble (Join-Path $root "test\uitest.asm") (GfxObj "uitest") $libinc
$exports = @("copy_new", "copy_queue", "copy_answer", "copy_stop", "copy_tick", "copy_name", "os_vfree", "ctl_init", "ctl_start",
             "ctl_tick", "new_pipe", "g_pipes,DATA", "g_npipes,DATA", "g_scr_popup,DATA",
             "g_ctl_hwnd,DATA", "g_scr_menu,DATA", "g_scr_syscmd,DATA", "g_scr_drop,DATA", "g_calls,DATA",
             "g_scr_close,DATA", "g_vk_closed,DATA", "g_vk_quiet,DATA", "g_up,DATA",
             "g_places,DATA", "g_rtc_date,DATA", "g_rtc_years,DATA", "g_mounted,DATA", "g_hit,DATA", "g_hit_win,DATA", "g_home,DATA",
             "share_init", "drop_tick") | ForEach-Object { "/export:$_" }
& $link /nologo /dll /entry:wtext_start /nodefaultlib /debug /incremental:no /noimplib /noexp @exports `
    "/out:$(Join-Path $out 'uitest.dll')" (GfxObj "uitest") (GfxObj "copyui_test") (GfxObj "shareui_test") (GfxObj "sizeui_test") (GfxObj "vof") (GfxObj "pipes") (GfxObj "control_test") (GfxObj "dialog_test") (GfxObj "drop_test") (GfxObj "xclient_test") (GfxObj "copy_test") (GfxObj "share_test") (GfxObj "irixfile_test") (GfxObj "osutil") (GfxObj "ptrs") (GfxObj "wtext") (GfxObj "plainmem") "$sdk\kernel32.lib" "$sdk\user32.lib" "$sdk\ntdll.lib"
if ($LASTEXITCODE -ne 0) { throw "link failed: uitest.dll" }

# The reference model in C (tools\re\repipe): repipe.exe replays an MPG trace through the CP and
# GEs, rerast.exe draws a raster stream; the regression's oracles (tools\re\regress.py).
# clang-cl, for unsigned __int128; no fused multiply-adds, so the doubles stay exact.
$rp = Join-Path $out "repipe"
New-Item -ItemType Directory -Force $rp | Out-Null
$rpsrc = "$root\tools\re\repipe"
$rpflags = @("/nologo", "/O2", "/W3", "/clang:-ffp-contract=off", "-D_CRT_SECURE_NO_WARNINGS")
& $clang @rpflags "$rpsrc\pipe.c" "$rpsrc\cp.c" "$rpsrc\ge.c" "$rpsrc\i860.c" "$rpsrc\gefconv.c" "$rpsrc\util.c" `
    "$rpsrc\cmdlog.c" "/Fe:$(Join-Path $out 'repipe.exe')" "/Fo:$rp\"
if ($LASTEXITCODE -ne 0) { throw "build failed: repipe.exe" }
& $clang @rpflags "$rpsrc\raster.c" "$rpsrc\gefconv.c" "$rpsrc\util.c" "/Fe:$(Join-Path $out 'rerast.exe')" "/Fo:$rp\"
if ($LASTEXITCODE -ne 0) { throw "build failed: rerast.exe" }
# tracescan.exe finds things in an MPG trace at disk speed, with no replay (docs/tools.md).
& $clang @rpflags "$root\tools\re\tracescan.c" "/Fe:$(Join-Path $out 'tracescan.exe')" "/Fo:$rp\"
if ($LASTEXITCODE -ne 0) { throw "build failed: tracescan.exe" }
# rastcmp.exe compares two raster streams word for word, whichever form each is in (docs/tools.md).
& $clang @rpflags "-I$root\tools\re\repipe" "$root\tools\re\rastcmp.c" "$root\tools\re\repipe\gefconv.c" "$root\tools\re\repipe\util.c" "/Fe:$(Join-Path $out 'rastcmp.exe')" "/Fo:$rp\"
if ($LASTEXITCODE -ne 0) { throw "build failed: rastcmp.exe" }
# primhash.exe hashes what venice HLE's draw records draw, however they are joined (tools\re\joinchk.py).
& $clang @rpflags "$root\tools\re\primhash.c" "/Fe:$(Join-Path $out 'primhash.exe')" "/Fo:$rp\"
if ($LASTEXITCODE -ne 0) { throw "build failed: primhash.exe" }

# ── the same programs as DLLs: the regression, in one process (tools\re\inproc.py) ───────────────
# The regression runs them hundreds of times, in its own process, every drawing of them on one
# Vulkan device (Ty, 2026-12-10).  build\inproc\NAME.dll is NAME.exe's objects with test\inproc.asm,
# which stands in for what a program gets from its process; the C programs' with tools\re\inproc.c,
# forced into their sources by inproc.h.  native.dll is the Python tools' own (tools\re\native.c).
$ip = Join-Path $out "inproc"
New-Item -ItemType Directory -Force $ip | Out-Null
$dflags = @("/nologo", "/dll", "/noentry", "/nodefaultlib", "/largeaddressaware", "/debug", "/incremental:no",
            "/noimplib", "/noexp", "/export:inproc_run")
Assemble (Join-Path $root "test\inproc.asm") (GfxObj "inproc") @()
Assemble (Join-Path $root "test\inproc.asm") (GfxObj "inproc_view") @("-dVIEWER")
& $link @dflags "/out:$ip\getest.dll" (GfxObj "inproc") (GfxObj "i860jit") (GfxObj "cp") (GfxObj "pipe") (GfxObj "hle") (GfxObj "hlex") (GfxObj "hlegl") (GfxObj "pstat") (GfxObj "getest") (GfxObj "gework") (GfxObj "gefw") (GfxObj "pipes") `
    (GfxObj "log") (GfxObj "logf") (GfxObj "raster") (GfxObj "vof") (GfxObj "gef") (GfxObj "geaot_none") `
    (GfxObj "osutil") (GfxObj "mem") $hostcpu "$sdk\kernel32.lib" "$sdk\bcrypt.lib"
if ($LASTEXITCODE -ne 0) { throw "link failed: getest.dll" }
& $link @dflags /export:vk_dev /export:vk_dev_end /export:vk_obj_end "/out:$ip\gfxview.dll" (GfxObj "inproc_view") `
    (GfxObj "raster") (GfxObj "gef") (GfxObj "vk") (GfxObj "screen") (GfxObj "vof") (GfxObj "capture") (GfxObj "gfxview") (GfxObj "log") (GfxObj "logf") (GfxObj "pstat") (GfxObj "vkthread") (GfxObj "pipes") `
    (GfxObj "osutil") (GfxObj "mem") $hostcpu "$sdk\kernel32.lib" "$sdk\user32.lib" "$sdk\dwmapi.lib" "$vksdk\Lib\vulkan-1.lib"
if ($LASTEXITCODE -ne 0) { throw "link failed: gfxview.dll" }
foreach ($b in $builds) {
    $objs = @("r3k_decode", "r3k", "testbus", "runner") | ForEach-Object { Join-Path $b.Dir "$_.obj" }
    & $link @dflags "/out:$ip\$([IO.Path]::GetFileNameWithoutExtension($b.Exe)).dll" (GfxObj "inproc") @objs @coreobjs $fastobj $hostcpu "$sdk\kernel32.lib"
    if ($LASTEXITCODE -ne 0) { throw "link failed: $($b.Exe)'s DLL" }
}
$rpdll = Join-Path $rp "dll"
New-Item -ItemType Directory -Force $rpdll | Out-Null
$rptail = @("/Fo:$rpdll\", "/link", "/noimplib", "/noexp")
& $clang @rpflags /c "$root\tools\re\inproc.c" "/Fo:$rpdll\inproc.obj"
if ($LASTEXITCODE -ne 0) { throw "build failed: inproc.c" }
foreach ($t in @(@("repipe", @("pipe", "cp", "ge", "i860", "gefconv", "util", "cmdlog")), @("rerast", @("raster", "gefconv", "util")))) {
    $srcs = $t[1] | ForEach-Object { "$rpsrc\$_.c" }
    & $clang @rpflags /LD "/FI$root\tools\re\inproc.h" @srcs "$rpdll\inproc.obj" "/Fe:$ip\$($t[0]).dll" @rptail
    if ($LASTEXITCODE -ne 0) { throw "build failed: $($t[0]).dll" }
}
& $clang @rpflags /LD "/FI$root\tools\re\inproc.h" "$root\tools\re\tracescan.c" "$rpdll\inproc.obj" "/Fe:$ip\tracescan.dll" @rptail
if ($LASTEXITCODE -ne 0) { throw "build failed: tracescan.dll" }
& $clang @rpflags /LD /arch:AVX2 "$root\tools\re\native.c" "/Fe:$ip\native.dll" @rptail "$sdk\bcrypt.lib"
if ($LASTEXITCODE -ne 0) { throw "build failed: native.dll" }

# ── the GE code for IDA (-AotDll DUMP): the same image as a DLL ──────────────────────────────────
# geaot.py dll writes build\gfx\geaot_NAME.asm (the blocks as translated, no counters), .def (every
# block exported by name) and _ida.py (the i860 units' text and the ge_t / helper names, run in
# IDA).  Linked on its own: no entry point, no imports; /incremental:no so the exports are the
# blocks themselves, not thunks to them.  build\geaot_NAME.dll, .pdb and _ida.py.
if ($AotDll) {
    $nm = "geaot_" + [IO.Path]::GetFileNameWithoutExtension($AotDll)
    $dllasm = Join-Path $gfxout "$nm.asm"
    & python (Join-Path $root "tools\re\geaot.py") dll $AotDll $dllasm
    if ($LASTEXITCODE -ne 0) { throw "geaot.py failed" }
    Assemble $dllasm (GfxObj $nm) $gfxinc
    & $link /nologo /dll /noentry /nodefaultlib /incremental:no /noimplib /noexp /debug /machine:x64 `
        "/def:$(Join-Path $gfxout "$nm.def")" "/out:$(Join-Path $out "$nm.dll")" (GfxObj $nm)
    if ($LASTEXITCODE -ne 0) { throw "link failed: $nm.dll" }
    Copy-Item (Join-Path $gfxout "${nm}_ida.py") (Join-Path $out "${nm}_ida.py")
}

# ── the checking build (-Check): build\getest_chk.exe ───────────────────────────────────────────
# raster.asm assembled with RASTER_CHECK: the plane table's decode, kept until an input changes
# (tab_dec's td_ok), is made again at every use and compared, a difference logged as stale (an
# input written without clearing td_ok).  And gfx\test\texchk.c looks at each texture's decode and at
# what each draw gets (docs/re-raster.md "Which textures stay decoded").  getest -t through it runs a
# trace's fills and primitives with the checks on (docs/re-raster.md "The plane table's decode");
# tools\re\texchk.py runs traces and says which had an error.
if ($Check) {
    $chkflags = @("/nologo", "/O2", "/W3", "/c", "/GS-", "/clang:-ffreestanding", "/clang:-fno-builtin", "/clang:-mno-stack-arg-probe")
    & $clang @chkflags "$root\gfx\test\texchk.c" "/Fo:$(GfxObj 'texchk')"
    if ($LASTEXITCODE -ne 0) { throw "build failed: texchk.obj" }
    Assemble (Join-Path $root "gfx\raster.asm") (GfxObj "raster_chk") ($gfxinc + @("-dRASTER_CHECK"))
    & $link @lflags `
        "/out:$(Join-Path $out 'getest_chk.exe')" (GfxObj "i860jit") (GfxObj "cp") (GfxObj "pipe") (GfxObj "hle") (GfxObj "hlex") (GfxObj "hlegl") (GfxObj "pstat") (GfxObj "getest") (GfxObj "gework") (GfxObj "gefw") (GfxObj "pipes") `
        (GfxObj "log") (GfxObj "logf") (GfxObj "raster_chk") (GfxObj "texchk") (GfxObj "vof") (GfxObj "gef") (GfxObj "geaot_none") `
        (GfxObj "osutil") (GfxObj "mem") $hostcpu "$sdk\kernel32.lib" "$sdk\bcrypt.lib"
    if ($LASTEXITCODE -ne 0) { throw "link failed: getest_chk.exe" }
}

# ── the emulator: build\b2r.exe, every machine in one executable ─────────────────────────────────
# --system says which (sys\machine.asm; docs/system.md).  Two kinds of module (sys\sys.inc):
#   - a board's own, assembled with -dBOARD_<name> into build\emu\<board>: the board's constants are
#     immediates there, and sys.inc's BOARD_PFX block gives their entry points the board's prefix
#     (ip17_node_bus_read).  The IP17 has ip17.asm, and irixfix.asm's IP17 half; the IP19 ip19.asm,
#     its IO4 board (io4.asm, s1scsi.asm, epcnet.asm, fcg.asm), its system controller (sysctlr.asm)
#     and irixfix.asm's IP19 half; the IP25 its description alone (ip25.asm): the IP19's modules
#     serve it too, and ask at run time.  The IP7, IP13 and IP15 have a description each
#     (psboard.asm) and one module for the three, node.asm and l2.asm, among the shared ones;
#   - the shared ones, assembled once with no board into build\emu: they read the run's machine
#     (g_board and the rest, sys\machine.asm), and reach the board through machine.asm's thunks.
# The CPUs' core above serves them all, and beside it the R3000's accurate one (its default build, with
# the invalidating partial store).  /map: tools/r4kprof.py names -z's samples outside the JIT's memory
# from it.
$boardmods = @(
    @{ Board = "IP7";  Mods = @("sys\psboard.asm") },
    @{ Board = "IP13"; Mods = @("sys\psboard.asm") },
    @{ Board = "IP15"; Mods = @("sys\psboard.asm") },
    @{ Board = "IP17"; Mods = @("sys\ip17.asm", "sys\irixfix.asm") },
    @{ Board = "IP19"; Mods = @("sys\ip19.asm", "sys\io4.asm", "sys\s1scsi.asm", "sys\epcnet.asm", "sys\sysctlr.asm",
                                "sys\fcg.asm", "sys\aso.asm", "sys\asoser.asm", "sys\irixfix.asm") },
    @{ Board = "IP25"; Mods = @("sys\ip25.asm") }
)
$sharedmods = @("sys\machine.asm", "sys\node.asm", "sys\l2.asm", "sys\i8254.asm", "sys\scn2681.asm", "sys\sbcc.asm", "sys\ioboard.asm",
                "sys\ds1216.asm", "sys\wd33c93.asm", "sys\scsidev.asm", "sys\log.asm", "sys\logf.asm", "sys\wtext.asm", "sys\idle.asm",
                "sys\fxidle.asm", "sys\mpg.asm", "sys\mouse.asm", "sys\kbd.asm", "sys\mt.asm",
                "sys\irixfix.asm", "sys\irixcur.asm", "sys\irixptr.asm", "sys\lance.asm", "host\net.asm",
                "host\link.asm", "host\irixfile.asm", "host\iso9660.asm", "host\dialog.asm", "host\media.asm",
                "host\copy.asm", "host\copyui.asm", "host\share.asm", "host\nfs.asm", "host\shareui.asm", "host\sizeui.asm",
                "host\serial.asm", "host\sound.asm", "host\control.asm", "host\xclient.asm", "host\drop.asm", "host\dragout.asm",
                "host\r4kprof.asm", "host\page.asm", "gfx\vkload.asm", "host\b2r.asm")
$emuobjs = @($hostcpu, (Join-Path $r3kdir "r3k_decode.obj"), (Join-Path $r3kdir "r3k.obj")) + $coreobjs + $fastobj + $irixobjs
if (-not $NoEmu -or $Aot) {
    foreach ($b in $boardmods) {
        $dir = Join-Path $emudir $b.Board.ToLower()
        New-Item -ItemType Directory -Force $dir | Out-Null
        foreach ($src in $b.Mods) {
            $obj = Join-Path $dir ([IO.Path]::GetFileNameWithoutExtension($src) + ".obj")
            Assemble (Join-Path $root $src) $obj (@("-dBOARD_$($b.Board)") + $gfxinc)
            $emuobjs += $obj
        }
    }
    foreach ($src in $sharedmods) {
        $obj = Join-Path $emudir ([IO.Path]::GetFileNameWithoutExtension($src) + ".obj")
        Assemble (Join-Path $root $src) $obj $gfxinc
        $emuobjs += $obj
    }
    # The interface (ui\, docs/interface.md), which b2r.exe shows when it is started without
    # options.  vulkan-1.dll is loaded when it is first needed (gfx\vkload.asm), so that a PC without it can
    # be told so.
    $dir = Join-Path $emudir "ui"
    New-Item -ItemType Directory -Force $dir | Out-Null
    foreach ($src in Get-ChildItem (Join-Path $root "ui") -Filter *.asm) {
        $obj = Join-Path $dir ($src.BaseName + ".obj")
        Assemble $src.FullName $obj $gfxinc
        $emuobjs += $obj
    }
}
if (-not $NoEmu) {
    # its icon, its version, and how Windows is to run it
    (Get-Content (Join-Path $root "host\version.inc")) -match "^%define" -replace "^%", "#" -replace ";.*" | Set-Content (Join-Path $emudir "version.h")
    $res = Join-Path $emudir "b2r.res"
    & $rc /nologo /i $emudir /fo $res (Join-Path $root "host\b2r.rc")
    if ($LASTEXITCODE -ne 0) { throw "rc failed: b2r.rc" }
    # At the 16 MiB before the emulator's memory (sys\mem.asm MEM_BASE), so that all that changes in
    # a run is in one piece of addresses, and at the same ones each time.  /fixed:no: Windows may put
    # it somewhere else all the same, where that place is taken or its settings want it (nothing has
    # to be changed for it then: no address stands in the program in full, sys\ptrs.inc).  /opt:ref
    # leaves out what only the tests and the tools call (sys\short.inc FOR_TOOLS).
    & $link @lflags /opt:ref /base:0xFFFFF000000 /dynamicbase:no /fixed:no `
        "/map:$(Join-Path $out 'b2r.map')" `
        "/out:$(Join-Path $out 'b2r.exe')" @emuobjs @gfxmods $res "$sdk\kernel32.lib" "$sdk\user32.lib" "$sdk\ntdll.lib" "$sdk\dwmapi.lib" "$sdk\advapi32.lib"
    if ($LASTEXITCODE -ne 0) { throw "link failed: b2r.exe" }
    # what each module gained or lost against main (docs\size.md "What a build says")
    & python -I -X utf8 (Join-Path $root "tools\sizes.py")
    if ($LASTEXITCODE -ne 0) { throw "sizes.py failed" }
}

# ── the profiling builds (-Aot DUMP): the GE code as a static image ────────────────────────────
# tools/re/geaot.py turns a run's translations (b2r -j DUMP) into build\gfx\geaot.asm: a symbol
# per block, a source line per i860 instruction (IDA's listing of ge.u for the text) and an
# execution counter per block.  Linked in geaot_none.obj's place, a profiler sees the GE code by
# name (docs/re-ge.md "Profiling the GEs"): b2r_aot.exe, every machine as b2r.exe.
if ($Aot) {
    $aotasm = Join-Path $gfxout "geaot.asm"
    & python (Join-Path $root "tools\re\geaot.py") image $Aot $aotasm
    if ($LASTEXITCODE -ne 0) { throw "geaot.py failed" }
    Assemble $aotasm (GfxObj "geaot") $gfxinc
    $aotmods = $gfxmods | ForEach-Object { if ($_ -eq (GfxObj "geaot_none")) { GfxObj "geaot" } else { $_ } }
    & $link @lflags `
        "/out:$(Join-Path $out 'b2r_aot.exe')" @emuobjs @aotmods "$sdk\kernel32.lib" "$sdk\user32.lib" "$sdk\ntdll.lib" "$sdk\dwmapi.lib" "$sdk\advapi32.lib"
    if ($LASTEXITCODE -ne 0) { throw "link failed: b2r_aot.exe" }
    & $link @lflags `
        "/out:$(Join-Path $out 'getest_aot.exe')" (GfxObj "i860jit") (GfxObj "cp") (GfxObj "pipe") (GfxObj "hle") (GfxObj "hlex") (GfxObj "hlegl") (GfxObj "pstat") (GfxObj "getest") (GfxObj "gework") (GfxObj "gefw") (GfxObj "pipes") `
        (GfxObj "log") (GfxObj "logf") (GfxObj "raster") (GfxObj "vof") (GfxObj "gef") (GfxObj "geaot") `
        (GfxObj "osutil") (GfxObj "mem") $hostcpu "$sdk\kernel32.lib" "$sdk\bcrypt.lib"
    if ($LASTEXITCODE -ne 0) { throw "link failed: getest_aot.exe" }
}

# ── directed test images (NASM -f bin) ───────────────────────────────────────────────────────────
Remove-Item (Join-Path $out "tests\*.r3kt") -ErrorAction SilentlyContinue   # no stale images
foreach ($t in Get-ChildItem (Join-Path $root "test\cases") -Filter *.s -ErrorAction SilentlyContinue) {
    $img = Join-Path $out ("tests\" + $t.BaseName + ".r3kt")
    & $nasm -f bin @inc -o $img $t.FullName
    if ($LASTEXITCODE -ne 0) { throw "nasm failed: $($t.Name)" }
}

# ── benchmark images (they only have to halt; r3ktest reports the speed) ─────────────────────────
New-Item -ItemType Directory -Force (Join-Path $out "bench") | Out-Null
foreach ($t in Get-ChildItem (Join-Path $root "test\bench") -Filter *.s -ErrorAction SilentlyContinue) {
    $img = Join-Path $out ("bench\" + $t.BaseName + ".r3kt")
    & $nasm -f bin @inc -o $img $t.FullName
    if ($LASTEXITCODE -ne 0) { throw "nasm failed: $($t.Name)" }
}

if ($Test) {
    # The directed tests on both builds, then the reference model's independent check of the
    # same images as each build.  Images whose expectations are for one build are skipped by the
    # other.
    $images = Get-ChildItem "$out\tests\*.r3kt" | ForEach-Object { $_.FullName }
    foreach ($b in $builds) {
        & (Join-Path $out $b.Exe) -q "$out\tests"
        if ($LASTEXITCODE -ne 0) { throw "directed tests failed: $($b.Exe)" }
    }
    foreach ($p in "inval", "rmw") {
        & python (Join-Path $root "test\gen\refmodel.py") check --pstore $p @images
        if ($LASTEXITCODE -ne 0) { throw "the reference model ($p) disagrees with the directed tests" }
    }
    & (Join-Path $out "irixcurtest.exe")
    if ($LASTEXITCODE -ne 0) { throw "irixcurtest: $LASTEXITCODE checks failed" }
    & (Join-Path $out "mousetest.exe")
    if ($LASTEXITCODE -ne 0) { throw "mousetest: $LASTEXITCODE checks failed" }
    & python -I -X utf8 (Join-Path $root "test\memtest.py") (Join-Path $out "memtest.dll")
    if ($LASTEXITCODE -ne 0) { throw "memtest failed" }
    & python -I -X utf8 (Join-Path $root "test\cdromtest.py") (Join-Path $out "cdromtest.exe")
    if ($LASTEXITCODE -ne 0) { throw "cdromtest failed" }
    & python -I -X utf8 (Join-Path $root "test\naptest.py") (Join-Path $out "naptest.dll")
    if ($LASTEXITCODE -ne 0) { throw "naptest failed" }
    & python -I -X utf8 (Join-Path $root "test\crimsontest.py") (Join-Path $out "crimsontest.dll")
    if ($LASTEXITCODE -ne 0) { throw "crimsontest failed" }
    & python -I -X utf8 (Join-Path $root "test\onyxtest.py") (Join-Path $out "onyxtest.dll")
    if ($LASTEXITCODE -ne 0) { throw "onyxtest failed" }
    & python -I -X utf8 (Join-Path $root "test\linktest.py") (Join-Path $out "linktest.dll")
    if ($LASTEXITCODE -ne 0) { throw "linktest failed" }
    & python -I -X utf8 (Join-Path $root "test\copytest.py") (Join-Path $out "copytest.dll")
    if ($LASTEXITCODE -ne 0) { throw "copytest failed" }
    & python -I -X utf8 (Join-Path $root "test\sharetest.py") (Join-Path $out "sharetest.dll")
    if ($LASTEXITCODE -ne 0) { throw "sharetest failed" }
    & python -I -X utf8 (Join-Path $root "test\droptest.py") (Join-Path $out "droptest.dll")
    if ($LASTEXITCODE -ne 0) { throw "droptest failed" }
    & python -I -X utf8 (Join-Path $root "test\dragouttest.py") (Join-Path $out "dragouttest.dll")
    if ($LASTEXITCODE -ne 0) { throw "dragouttest failed" }
    & python -I -X utf8 (Join-Path $root "test\screentest.py") (Join-Path $out "screentest.dll")
    if ($LASTEXITCODE -ne 0) { throw "screentest failed" }
    & python -I -X utf8 (Join-Path $root "test\soundtest.py") (Join-Path $out "soundtest.dll")
    if ($LASTEXITCODE -ne 0) { throw "soundtest failed" }
    & python -I -X utf8 (Join-Path $root "test\serialtest.py") (Join-Path $out "serialtest.dll")
    if ($LASTEXITCODE -ne 0) { throw "serialtest failed" }
    & python -I -X utf8 (Join-Path $root "test\nettest.py") (Join-Path $out "nettest.dll")
    if ($LASTEXITCODE -ne 0) { throw "nettest failed" }
}
