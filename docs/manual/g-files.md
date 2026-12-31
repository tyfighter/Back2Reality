# Appendix G. Files and Environment Variables

<!-- ix files: list of all; directories; environment variables: list of all -->
This appendix lists the files that belong to RealityEngine graphics, and the environment variables
that influence its software. It contains these sections:

* [“Programs”](#programs)
* [“Microcode and Video Formats”](#microcode-and-video-formats)
* [“Libraries and Server Modules”](#libraries-and-server-modules)
* [“Files of the Kernel”](#files-of-the-kernel)
* [“Configuration Files”](#configuration-files)
* [“Environment Variables”](#environment-variables)

The installation program copies only the files that fit the hardware of the system. The tables give
the names of all of them. The directories of the diagnostics are described in [Table
18-2](18-diagnostics.md#tab-diag-dirs).

## Programs

[Table G-1](#tab-file-programs) lists the programs that set up and control the graphics hardware.

<!-- table w=165,* wide tight -->
<a id="tab-file-programs"></a>**Table G-1** Programs

| File | Function |
|---|---|
| */usr/gfx/gfxinit* | Loads the microcode, the gate arrays, and a video format; see [Chapter 13, “Microcode Images and Initialization”](13-microcode.md) |
| */usr/gfx/gfxinfo* | Prints a description of the graphics boards; a link to **gfxinit** |
| */usr/gfx/setmon* | Selects a video format; see [Chapter 12, “Video Formats”](12-video.md) |
| */usr/gfx/startgfx*, */usr/gfx/stopgfx* | Start and stop the window system |
| */usr/gfx/hyperpipeinfo* | Prints the arrangement of a hyperpipe (IRIX 6.5) |
| */usr/gfx/ucode/flashprom* | Writes the EEPROM of the geometry board; see [Chapter 13, “Microcode Images and Initialization”](13-microcode.md) |
| */usr/gfx/ucode/dg2prom* | Writes the EEPROM of the display generator |
| */usr/gfx/ucode/RE/vs2/vs2prom* | Writes the EEPROM of the Multi-Channel Option |
| */usr/gfx/ucode/RE/vs2/vs2addrset* | Sets the VME address of the Multi-Channel Option (IRIX 5.1) |
| */usr/sbin/gamma* | Loads the gamma table |
| */usr/sbin/mcogamma* | Loads the gamma table of one channel of the Multi-Channel Option |
| */usr/sbin/vout* | Panel for the low-resolution video output, or for the Multi-Channel Option |
| */usr/sbin/vofc* | Compiler for video formats (IRIX 4.0.5 through 5.1). Later releases divide it into the programs **voftui**, **vofcvt**, **dg2rules**, **linetypes**, and **dg2pp** |

## Microcode and Video Formats

<!-- ix /usr/gfx/ucode/RE directory; .mcs files -->
The files in [Table G-2](#tab-file-ucode) are in the directory */usr/gfx/ucode/RE*. [Chapter 13,
“Microcode Images and Initialization”](13-microcode.md) describes their contents and [Chapter 12,
“Video Formats”](12-video.md) the video formats.

<!-- table w=165,60,* wide tight -->
<a id="tab-file-ucode"></a>**Table G-2** Files in */usr/gfx/ucode/RE*

| File | Systems | Contents |
|---|---|---|
| *cp.u*, *ge.u* | MP Bus | Microcode of the Command Processor and of the Geometry Engines |
| *fcg_cp.u*, *fcg_ge.u* | Onyx | Same |
| *fcg.u* | Onyx | Table of the command mapper |
| *GE8prom.u*, *GE10prom.u* | MP Bus; Onyx | Image of the EEPROM on the geometry board |
| *dg2/xilinx/di_cntl.mcs* | All | Gate array of the DI controller |
| *dg2/xilinx/di_cntl_testConfig.mcs* | All | Same, for the test of the video bus |
| *dg2/xilinx/vdrc.mcs*, *vdrc_p0.mcs* | All | Gate array VDRC; the second one for the first revision of the board |
| *dg2/xilinx/vof.mcs*, *vif.mcs*, *vfc.mcs* | All | Gate arrays VOF, VIF, and VFC |
| *dg2/xilinx/dummy3000.mcs* | All | Configuration without a function, for tests† |
| *dg2/vof* | All | Video formats |
| *vs2/xilinx/vs2_vif.mcs*, *vs2_vof.mcs* | All | Gate arrays of the Multi-Channel Option |
| *vs2/vof/1rm*, *2rm*, *4rm* | All | Combinations of formats for the Multi-Channel Option, by the number of raster memory boards |
| *vx2/vof* | All | Formats of the video multiplexer for a hyperpipe |

## Libraries and Server Modules

<!-- ix libgd; feed.h header file; libgl_s -->
In [Table G-3](#tab-file-libs), *BOARD* stands for the directory of the processor board: *IP7RE*,
*IP17REC*, *IP19REV*, *IP21RET*, or *IP25RES*, and the same names followed by 32 or 64 for programs
with the n32 and the 64-bit interface. [Chapter 17, “The X Server and the Graphics
Libraries”](17-libraries.md) describes the libraries.

<!-- table w=165,* wide tight -->
<a id="tab-file-libs"></a>**Table G-3** Libraries and Modules

| File | Contents |
|---|---|
| */usr/gfx/arch/BOARD/libgl.so* | IRIS GL |
| */usr/gfx/arch/BOARD/libGL.so*, *libGLcore.so* | OpenGL |
| */usr/gfx/arch/BOARD/libgd.so* | IRIS GL with checks, for finding errors in programs (development option) |
| */usr/gfx/arch/BOARD/libgl_s* | IRIS GL as a static shared library, for programs of IRIX 4 (IRIX 5.3) |
| */usr/gfx/arch/BOARD/gl/feed.h* | Definitions for feedback, which depend on the hardware (development option) |
| */usr/lib/libgl.so*, *libGL.so*, *libGLcore.so* | Symbolic links to the libraries for this system |
| */usr/lib/X11/dyDDX/re.so*, *rec.so*, *rev.so*, *ret.so*, *res.so* | Module of the X server for RealityEngine graphics |
| */usr/lib/X11/dyDDX/glx.so* | GLX extension of the X server |

## Files of the Kernel

<!-- ix venice.a; master.d file; gfx.sm; VECTOR line; lboot; header files: kernel -->
[Table G-4](#tab-file-kernel) lists the files from which the kernel is built. The program **lboot**
reads the file *gfx.sm*, tests every address that it names for a graphics board, and links the
driver only if it finds one.

<!-- table w=165,* wide tight -->
<a id="tab-file-kernel"></a>**Table G-4** Files of the Kernel

| File | Contents |
|---|---|
| */var/sysgen/boot/venice.a* | The driver, compiled for the processor board. */var/sysgen/boot* leads to the directory of the board in */usr/cpu/sysgen* |
| */var/sysgen/boot/gfx.o*, *gfxs.a*, *rrm.o* | The device-independent part of the graphics driver |
| */var/sysgen/master.d/venice* | Description of the driver for **lboot** |
| */var/sysgen/system/gfx.sm* | A `VECTOR` line for each place where a pipe can be |
| */usr/include/sys/venice.h* | Definitions for the driver and the boards (through IRIX 6.2) |
| */usr/include/sys/venice_mpg.h*, *venice_fcg.h* | Definitions for the two host interfaces (IRIX 5.0 through 6.2) |
| */usr/include/sys/gfx.h*, *rrm.h* | Interface of the graphics driver to programs |
| */usr/include/sys/EVEREST/fchip.h* | Registers of the F chip |
| */dev/graphics* | Device through which a process attaches to a pipe; see [Chapter 16, “The Kernel Driver”](16-driver.md) |
| */dev/opengl* | Device of the OpenGL library† |

## Configuration Files

[Table G-5](#tab-file-config) lists the files with settings and records.

<!-- table w=165,* wide tight -->
<a id="tab-file-config"></a>**Table G-5** Configuration Files and Logs

| File | Contents |
|---|---|
| */etc/config/windowsystem* | `on` if the window system is started with the system; set with **chkconfig** |
| */etc/config/system.glGammaVal* | Gamma value for the X server; without the file, 1.7 is used |
| */etc/config/gfxinit.options* | Options for **gfxinit** (IRIX 6.5) |
| */usr/lib/X11/xdm/Xservers* | One line for each X server that *xdm* starts. The option **-boards** tells the server which pipes it uses |
| */var/adm/SYSLOG* | System log, which contains the messages of the driver |

The selected video format is not in a file. **setmon -x** writes it to the EEPROM of the display
generator, so that the PROM can use it before the system is running.

## Environment Variables

<!-- ix DPOT_VAL variable; VENICE_SINGLE_GE variable; DG2_SKIP variable -->
[Table G-6](#tab-env) lists the environment variables that the software for RealityEngine graphics
reads. Most of them are meant for tests.

<!-- table w=138,72,* wide tight -->
<a id="tab-env"></a>**Table G-6** Environment Variables

| Variable | Read By | Effect |
|---|---|---|
| `DG2_SKIP` | **gfxinit** | Leaves the display generator as it is |
| `DGLSERVER`, `DGLTYPE`, `DGLTSOCKET`, `DGLBUFSIZE`, `DGLDEBUG`, `DGLLOCAL` | IRIS GL | Server and transport for remote rendering |
| `DPOT_VAL` | **gfxinit** | Position of the digital potentiometers of the display generator, 0 through 100 |
| `GL_GRROOT` | **gfxinit**, IRIS GL, **ide** | A directory that is put before */usr/gfx/ucode* in the names of files |
| `GLDEBUG` | OpenGL | Prints information about the visuals and about errors† |
| `GLERRORABORT` | OpenGL | An OpenGL error ends the program† |
| `GLFORCEZBITS` | OpenGL | Number of bits of the depth buffer in the software renderer |
| `GLRES` | IRIS GL | X resources, added to those of the program |
| `GLVENICE_SIMULATE` | OpenGL | The software renderer draws instead of the pipe† |
| `IDE_DEBUG_LEVEL`, `IDE_GE_ID` | **ide** | Defaults for the options **-D** and **-g** of the tests |
| `IDE_LOG` | **ide** | Name of the log file |
| `IDE_NUM_RMS`, `IDE_NUM_DGS` | **ide** | Number of raster memory boards and display generators |
| `IDE_SHORT_MSG` | **ide** | Short messages† |
| `PIPE` | **ide** | Number of the pipe |
| `PRODUCT_ID` | Test scripts | Directory of the diagnostics for this system: `RE`, `REV`, `RET`, or `RES` |
| `RE_ENABLE_DITHERCMD` | IRIS GL | **dither()** sends its command |
| `RE_FOG_MODE` | IRIS GL, OpenGL | Another method for fog; see [“Environment Variables”](17-libraries.md#environment-variables) |
| `VEN_X_LIMIT_MAIN_CID`, `VEN_X_LIMIT_OVERLAY_CID`, `VEN_X_LIMIT_MAIN_DID`, `VEN_X_LIMIT_OVERLAY_DID` | X server | Number of clip IDs and display IDs that the server uses (IRIX 6.5)† |
| `VEN_X_NO_PRIMED_CMAP` | X server | Color maps are not loaded in advance (IRIX 6.5)† |
| `VENICE_BUFFERS` | IRIS GL | **gconfig()** prints the sizes and places of the buffers in the pixel |
| `VENICE_GE_DEBUG`, `VENICE_NO_RESET`, `VENICE_PRINT_CRCS`, `VENICE_PRINT_TIMES`, `VENICE_SHOW_VOFS`, `VENICE_SKIP_DGINIT`, `VENICE_SKIP_IB_CRCS` | **ide** | See [Table 18-7](18-diagnostics.md#tab-diag-env) |
| `VENICE_GL_PIPE_TRAP` | IRIS GL | Name of a file for the commands that would go to the pipe† |
| `VENICE_SINGLE_GE` | **gfxinit** | Uses only the first Geometry Engine |
| `VSPAN` | **gfxinit**, **ide** | Number of Fragment Generators to be used: 5, 10 or 20 |
