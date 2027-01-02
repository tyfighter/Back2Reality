#!/bin/sh
# tools/gltest/build.sh: run inside IRIX 6.2 (the Crimson's master disk, MIPSpro 7.3), from the
# directory the transfer disk was unpacked in (tools/gltest/build62.txt does it).  Builds the
# RealityEngine test programs for both machines into out/: o32, MIPS I (-32 -mips1), which the
# 4D/480's R3000 and the Crimson's R4400 both run.  tools/gltest/libcheck.py then checks each
# program's dynamic needs against IRIX 5.3's libraries.
#
# Each program is linked twice: by cc as usual, then again by the same ld command (cc -v prints
# it) with IRIX 5.3's crt1.o and crtn.o (crt53/, mkdisk.sh) in place of /usr/lib's.  IRIX 6.2's
# are MIPS II (it never ran on an R3000), and ld marks the program with the highest instruction set
# among its objects, so the first link is a MIPS II program even when everything else is -mips1
# (2026-12-03, `file`: our 109 objects plain, 6.2's crt1.o, crtn.o and libraries mips-2).
#
#   GLperf   SPEC OPC's GLperf 3.1.2 (John Spitzer, SGI, 1996: C:\src\glperf, unchanged), built as
#            its makefile's "sgi" configuration but for -32 -mips1, no -O (what it sends to the
#            pipe doesn't depend on that), its generators run as ./NAME (P=./: root's PATH has no
#            "."), and only FULL_COLOR_PATHS and FULL_TEXTURE_PATHS (RGBA colours; 1D and 3D
#            textures).  The copy has libaux's aux.c and aux.h as _aux.c and _aux.h (Windows
#            reserves the name aux): they are copied back to their own names here.  -Xcpluscomm:
#            MakeTab.c, as the 2000 Linux port left it, has C++ comments, which the o32 front end
#            (cfe) refuses without it.
#
#   ogl, igl ogl.c and igl.c (this directory): OpenGL and IRIS GL tests whose answers a program
#            sees (readbacks, feedback and selection buffers, queries, errors), one 64 x 64 cell
#            each.
#
#   texmem, texmemi
#            texmem.c (this directory), OpenGL's and (-DIGL) IRIS GL's: more textures than an
#            RM4's memory holds, each read back (2026-12-12, the RM5 checks).
#
#   pbuf     pbuf.c (this directory): pixel buffers, for IRIX 6.5.22 (-ignore_unresolved: it calls a
#            routine of OpenGL 1.1's that IRIX 6.2's library lacks).
#
# sh build.sh [NAME...] builds those named (GLperf, ogl, igl, texmem, texmemi, pbuf), all without one.
# Each step's output goes to stdout (build62.txt sends it to build.log); exit status 0 when every
# program was built and relinked.
T=`pwd`
mkdir -p out
rc=0
WHAT="$*"                    # (IRIX's /bin/sh is a Bourne shell: no ${*:-...})
[ -n "$WHAT" ] || WHAT="GLperf ogl igl texmem texmemi pbuf"

# link53 OUT ARGS...: cc -32 -mips1 -v -o OUT ARGS, then its ld command again with crt53's files
link53() {
  o=$1; shift
  cc -32 -mips1 -v -o $o "$@" > link_$o.log 2>&1 || { cat link_$o.log; return 1; }
  l=`grep '^/usr/lib/ld -elf ' link_$o.log`    # (not its "/usr/lib/ld phase time" line)
  [ -n "$l" ] || { echo "$o: no ld line in cc -v's output"; return 1; }
  l=`echo "$l" | sed -e "s,/usr/lib/crt1\.o,$T/crt53/crt1.o," -e "s,/usr/lib/crtn\.o,$T/crt53/crtn.o,"`
  echo "$l"
  eval "$l" && file $o
}

case " $WHAT " in *" GLperf "*)
echo "== GLperf `date`"
if cd $T/glperf; then
  cp libaux/_aux.c libaux/aux.c && cp libaux/_aux.h libaux/aux.h
  echo "# Nothing" > MakeAdd
  make P=./ MAKE=make LEX=lex YACC=yacc CC="cc -c" E= O=.o LINK=cc \
    CCFLAGS="-32 -mips1 -xgot -Xcpluscomm -DXWINDOWS" PATHS="-DFULL_COLOR_PATHS -DFULL_TEXTURE_PATHS" \
    AUX_DIR=libaux AUX_LIB=libaux.a ENV_C=EnvSGI.c INCLUDES="-Ilibaux -I/usr/include/GL" \
    LIBS="-L. -Llibaux -lperf -lm -laux -lGLU -lGL -lX11 -lXext" LFLAGS="-32 -mips1 -xgot -o " \
    GL_H=/usr/include/GL/gl.h GLU_H=/usr/include/GL/glu.h LEX_YY=lex.yy Y_TAB=y.tab \
    LEX_YACC="lex.yy.c y.tab.c y.tab.h" RM="rm -f" CP=cp LN=cp PERF_LIB=libperf.a \
    MAKELIB="ar rv " -f Makefile.unx GLperf
  if [ -f GLperf ] && link53 GLperf -xgot GLperf.o -L. -Llibaux -lperf -lm -laux -lGLU -lGL -lX11 -lXext
  then cp GLperf $T/out/; ls -l GLperf
  else echo "GLperf: not built"; rc=1
  fi
else
  echo "glperf: no source"; rc=1
fi ;;
esac

# ogl, igl, texmem and texmemi: this directory's own programs, OpenGL's and IRIS GL's.  -fullwarn:
# their mistakes should show here, not as a guest program misbehaving under the emulator.
for p in $WHAT; do
  [ $p = GLperf ] && continue
  echo "== $p `date`"
  cd $T
  src=$p.c; defs=
  case $p in
    ogl|texmem) libs="-lGL -lXext -lX11" ;;
    pbuf)       libs="-Wl,-ignore_unresolved -lGL -lXext -lX11" ;;
    texmemi)    libs="-lgl -lm"; src=texmem.c; defs=-DIGL ;;
    *)          libs="-lgl -lm" ;;
  esac
  if cc -32 -mips1 -fullwarn $defs -c -o $p.o $src && link53 $p $p.o $libs
  then cp $p out/; ls -l $p
  else echo "$p: not built"; rc=1
  fi
done

echo "== done `date`: rc $rc"
cd $T
ls -l out
exit $rc
