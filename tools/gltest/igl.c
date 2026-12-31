/*
 * igl.c: the RealityEngine's IRIS GL as a program sees it (docs/re-tests.md).  For IRIX 5.3
 * and 6.2 (tools/gltest/build.sh builds it on 6.2 for both, as MIPS I).
 *
 *   igl [-l] [NAME...]      run every test (or those named), each in a 64 x 64 cell of one
 *                           512 x 384 single-buffered RGB window at the screen's top left, then
 *                           the colour-map tests in a second window beside it; -l lists them
 *
 * As ogl.c: each test draws in its own cell (viewport and scrmask), finish()es, reads the cell back
 * (lrectread: ABGR words; rectread: colour indexes in the colour-map window) and prints one line:
 *
 *   T NAME crc=XXXXXXXX n=PIXELS [what it read or was answered]
 *
 * crc: CRC-32 of what was read; n: lrectread's count (4096 unless the cell was obscured).  IRIS GL
 * has no error queue: its errors go to stderr, which the runs send to the same file.  "I " lines
 * say what the program found (gversion, getgdesc, getgconfig), "S NAME skipped: why" when the
 * machine lacks what a test needs.  Nothing here knows the right answers: venice JIT (SGI's
 * microcode) and venice HLE are compared with each other, and with the IRIS GL manuals by eye.
 *
 * Between tests every mode a test may change is put back (reset()): IRIS GL has no attribute
 * stack that covers them all.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <math.h>
#include <gl/gl.h>

#define CW 64                     /* a cell */
#define NCOL 8
#define NROW 6
#define WW (CW * NCOL)
#define WH (CW * NROW)

static long zmin, zmax, have_stencil, have_acbuf, have_alpha;
static long rgbwin, ciwin;
static unsigned long rbuf[CW * CW * 4];
static Colorindex cibuf[CW * CW];
static float dummy[32];
static Matrix ident = { { 1, 0, 0, 0 }, { 0, 1, 0, 0 }, { 0, 0, 1, 0 }, { 0, 0, 0, 1 } };

/* ---- CRC-32 (IEEE), as zlib's */
static unsigned long crctab[256];
static void crcinit(void)
{
    unsigned long c; int n, k;
    for (n = 0; n < 256; n++) {
        for (c = n, k = 0; k < 8; k++) c = c & 1 ? 0xedb88320UL ^ (c >> 1) : c >> 1;
        crctab[n] = c;
    }
}
static unsigned long crc32(const unsigned char *p, long n)
{
    unsigned long c = 0xffffffffUL;
    while (n--) c = crctab[(c ^ *p++) & 0xff] ^ (c >> 8);
    return c ^ 0xffffffffUL;
}

static char line[16384];
static void say(const char *fmt, double v)
{
    if (strlen(line) < sizeof line - 40) sprintf(line + strlen(line), fmt, v);
}
static void sayi(const char *fmt, long v)
{
    if (strlen(line) < sizeof line - 40) sprintf(line + strlen(line), fmt, v);
}

/* ---- cells */
static int cx, cy;                /* the current cell's corner, window coordinates (bottom left) */

static void pixreset(long size)
{
    pixmode(PM_SHIFT, 0); pixmode(PM_EXPAND, 0); pixmode(PM_ADD24, 0); pixmode(PM_SIZE, size);
    pixmode(PM_OFFSET, 0); pixmode(PM_STRIDE, 0); pixmode(PM_TTOB, 0);
    rectzoom(1.0, 1.0);
    readsource(SRC_AUTO);
}

static void reset(void)           /* every mode a test may change, as IRIS GL starts them */
{
    cpack(0xffffffff);
    zbuffer(FALSE); zfunction(ZF_LEQUAL); zwritemask(0xffffffff); lsetdepth(zmin, zmax);
    wmpack(0xffffffff);
    blendfunction(BF_ONE, BF_ZERO); afunction(0, AF_ALWAYS); logicop(LO_SRC);
    if (have_stencil) { stencil(FALSE, 0, SF_ALWAYS, 0xff, ST_KEEP, ST_KEEP, ST_KEEP); swritemask(0xffffffff); }
    shademodel(GOURAUD); concave(FALSE); backface(FALSE); frontface(FALSE); polymode(PYM_FILL);
    linewidth(1); setlinestyle(0); lsrepeat(1); resetls(TRUE); setpattern(0); pntsize(1);
    pntsmooth(SMP_OFF); linesmooth(SML_OFF); polysmooth(PYSM_OFF); subpixel(FALSE);
    depthcue(FALSE); fogvertex(FG_OFF, dummy);
    lmbind(MATERIAL, 0); lmbind(BACKMATERIAL, 0); lmbind(LIGHT0, 0); lmbind(LIGHT1, 0); lmbind(LMODEL, 0);
    lmcolor(LMC_COLOR); nmode(NAUTO);
    texbind(TX_TEXTURE_0, 0); tevbind(TV_ENV0, 0);
    texgen(TX_S, TG_OFF, dummy); texgen(TX_T, TG_OFF, dummy);
    clipplane(0, CP_OFF, dummy);
    font(0); dither(DT_ON);
    pixreset(32);
}

static void cell(int c, unsigned long bg)
{
    cx = (c % NCOL) * CW; cy = (c / NCOL) * CW;
    viewport(cx, cx + CW - 1, cy, cy + CW - 1);
    scrmask(cx, cx + CW - 1, cy, cy + CW - 1);
    czclear(bg, zmax);
    if (have_stencil) sclear(0);
    ortho(-1.0, 1.0, -1.0, 1.0, -1.0, 1.0);
    loadmatrix(ident);
}

static void done(const char *name)
{
    long n;
    pixreset(32);
    finish();
    memset(rbuf, 0, sizeof rbuf);
    n = lrectread(cx, cy, cx + CW - 1, cy + CW - 1, rbuf);
    printf("T %s crc=%08lx n=%ld%s\n", name, crc32((unsigned char *)rbuf, CW * CW * 4), n, line);
    fflush(stdout);
    line[0] = 0;
    reset();
}

/* ---- things to draw */
static void vtx(float x, float y, float z) { float v[3]; v[0] = x; v[1] = y; v[2] = z; v3f(v); }
static void nrm(float x, float y, float z) { float v[3]; v[0] = x; v[1] = y; v[2] = z; n3f(v); }
static void tx2(float s, float t) { float v[2]; v[0] = s; v[1] = t; t2f(v); }

static void tri(float s)          /* a smooth triangle, s its size, z from -0.5 to 0.5 */
{
    bgnpolygon();
    cpack(0xff0000ff); vtx(-s, -s, 0.0);
    cpack(0xff00ff00); vtx(s, -s, 0.5);
    cpack(0xffff0000); vtx(0.0, s, -0.5);
    endpolygon();
}

static void grid(int lit)         /* 7 x 7 vertices as triangle meshes; normals of a dome when lit */
{
    int i, j, k; float x, y, nx, ny;
    for (j = 0; j < 6; j++) {
        bgntmesh();
        for (i = 0; i < 7; i++) for (k = 1; k >= 0; k--) {
            x = -0.9 + 0.3 * i; y = -0.9 + 0.3 * (j + k);
            if (lit) { nx = 0.7 * x; ny = 0.7 * y; nrm(nx, ny, sqrt(1.0 - nx * nx - ny * ny)); }
            else cpack(0xff000000 | (unsigned long)(i * 40) | (unsigned long)(j * 50) << 8 | (unsigned long)(k * 200) << 16);
            vtx(x, y, 0.0);
        }
        endtmesh();
    }
}

static float mat1[] = { DIFFUSE, 0.8, 0.6, 0.2, SPECULAR, 1.0, 1.0, 1.0, SHININESS, 30.0, AMBIENT, 0.2, 0.2, 0.2,
                        LMNULL };
static float mat2[] = { DIFFUSE, 0.2, 0.4, 0.9, EMISSION, 0.1, 0.0, 0.0, ALPHA, 0.6, LMNULL };
static float light1[] = { LCOLOR, 1.0, 1.0, 1.0, POSITION, 0.3, 0.5, 1.0, 0.0, LMNULL };
static float spot1[] = { LCOLOR, 1.0, 1.0, 0.5, POSITION, 0.2, 0.1, 1.2, 1.0, SPOTDIRECTION, -0.1, 0.0, -1.0,
                         SPOTLIGHT, 8.0, 35.0, LMNULL };
static float model1[] = { AMBIENT, 0.1, 0.1, 0.1, LOCALVIEWER, 1.0, TWOSIDE, 1.0, ATTENUATION, 1.0, 0.5, LMNULL };
static float model2[] = { AMBIENT, 0.2, 0.2, 0.2, LOCALVIEWER, 0.0, TWOSIDE, 0.0, LMNULL };

static void lights(void)
{
    lmdef(DEFMATERIAL, 1, 0, mat1); lmdef(DEFMATERIAL, 2, 0, mat2);
    lmdef(DEFLIGHT, 1, 0, light1); lmdef(DEFLIGHT, 2, 0, spot1);
    lmdef(DEFLMODEL, 1, 0, model1); lmdef(DEFLMODEL, 2, 0, model2);
}

/* a texture: 16 x 16 ABGR words */
static unsigned long tex[16 * 16];
static void texinit(void)
{
    int x, y;
    for (y = 0; y < 16; y++) for (x = 0; x < 16; x++) {
        int on = ((x >> 1) ^ (y >> 1)) & 1;
        tex[y * 16 + x] = 0xc0000000UL | (unsigned long)(on ? 30 : 220) << 16 | (unsigned long)(x * 16) << 8 |
                          (on ? 240 : 20);
    }
}

static void texquad(float x0, float y0, float x1, float y1, float s)
{
    bgnpolygon();
    tx2(0, 0); vtx(x0, y0, 0); tx2(s, 0); vtx(x1, y0, 0); tx2(s, s); vtx(x1, y1, 0); tx2(0, s); vtx(x0, y1, 0);
    endpolygon();
}

/* ======================================================================== RGB window tests */

static void t_smoke(int c) { cell(c, 0xff000000); tri(0.9); done("smoke"); }

static const Coord star[10][2] = {
    { 0.0, 0.9 }, { -0.205725, 0.283156 }, { -0.855951, 0.278115 }, { -0.332870, -0.108156 },
    { -0.529007, -0.728115 }, { 0.0, -0.35 }, { 0.529007, -0.728115 }, { 0.332870, -0.108156 },
    { 0.855951, 0.278115 }, { 0.205725, 0.283156 } };

static void concavetest(int c, Boolean on, const char *name)   /* concave() (not carried out by the HLE) */
{
    int i;
    cell(c, 0xff000000);
    concave(on);
    bgnpolygon();
    for (i = 0; i < 10; i++) { cpack(0xff000000 | (unsigned long)(i * 25) << 8 | (255 - i * 20)); v2f(star[i]); }
    endpolygon();
    cpack(0xffffffff);
    polf2(10, star);                /* the old-style form too, scaled down */
    concave(FALSE);
    done(name);
}
static void t_concave(int c) { concavetest(c, TRUE, "concave"); }
static void t_convex(int c) { concavetest(c, FALSE, "concave_off"); }

static void t_oldpoly(int c)        /* old-style polygons, boxes and moves (u.lo 52) */
{
    static const Coord p[5][2] = { { -0.9, -0.9 }, { -0.2, -0.9 }, { -0.1, -0.4 }, { -0.5, -0.1 }, { -0.9, -0.4 } };
    static const Coord q[4][2] = { { 0.1, -0.9 }, { 0.9, -0.9 }, { 0.9, -0.1 }, { 0.1, -0.1 } };
    cell(c, 0xff000000);
    cpack(0xff0080ff); polf2(5, p);
    cpack(0xffffffff); poly2(5, p);
    cpack(0xff00ff00); poly2(4, q);
    cpack(0xffff00ff); rectf(-0.9, 0.1, -0.1, 0.9);
    cpack(0xffffff00); rect(-0.8, 0.2, -0.2, 0.8);
    cpack(0xff808080); sboxf(0.1, 0.1, 0.5, 0.5);
    cpack(0xff00ffff); sbox(0.2, 0.2, 0.9, 0.9);
    cpack(0xffff8000); pmv2(0.6, 0.2); pdr2(0.9, 0.3); pdr2(0.7, 0.6); pclos();
    cpack(0xffffffff); move2(-1.0, 0.0); draw2(1.0, 0.05); draw2(0.0, 1.0);
    done("oldpoly");
}

static void t_circles(int c)        /* circ, circf, arc, arcf */
{
    cell(c, 0xff000000);
    cpack(0xff00ffff); circ(-0.5, -0.5, 0.4);
    cpack(0xffff00ff); circf(0.5, -0.5, 0.35);
    cpack(0xffffff00); arc(-0.5, 0.5, 0.4, 150, 2400);
    cpack(0xff4080ff); arcf(0.5, 0.5, 0.4, 450, 3150);
    done("circles");
}

static Matrix bezier = { { -1, 3, -3, 1 }, { 3, -6, 3, 0 }, { -3, 3, 0, 0 }, { 1, 0, 0, 0 } };
static Matrix bspline = { { -1.0 / 6, 3.0 / 6, -3.0 / 6, 1.0 / 6 }, { 3.0 / 6, -6.0 / 6, 3.0 / 6, 0 },
                          { -3.0 / 6, 0, 3.0 / 6, 0 }, { 1.0 / 6, 4.0 / 6, 1.0 / 6, 0 } };
static Matrix cardinal = { { -0.5, 1.5, -1.5, 0.5 }, { 1, -2.5, 2, -0.5 }, { -0.5, 0, 0.5, 0 }, { 0, 1, 0, 0 } };

static void t_curves(int c)         /* defbasis, crv, crvn, rcrv (not carried out by the HLE) */
{
    static const Coord g[4][3] = { { -0.9, -0.9, 0 }, { -0.6, 0.9, 0 }, { 0.6, -0.9, 0 }, { 0.9, 0.9, 0 } };
    static const Coord gn[6][3] = { { -0.9, 0.0, 0 }, { -0.6, 0.8, 0 }, { -0.2, -0.5, 0 }, { 0.2, 0.7, 0 }, { 0.6, -0.8, 0 },
                              { 0.9, 0.2, 0 } };
    static const Coord gr[4][4] = { { -0.9, 0.5, 0, 1 }, { -0.3, 0.9, 0, 2 }, { 0.3, 0.1, 0, 0.5 }, { 0.9, 0.6, 0, 1 } };
    cell(c, 0xff000000);
    defbasis(1, bezier); defbasis(2, bspline); defbasis(3, cardinal);
    cpack(0xff00ffff); curvebasis(1); curveprecision(16); crv(g);
    cpack(0xffff00ff); curvebasis(2); curveprecision(8); crvn(6, gn);
    cpack(0xffffff00); curvebasis(3); curveprecision(12); rcrv(gr);
    done("curves");
}

static void t_patch(int c)          /* patchbasis, patchcurves, patch */
{
    Matrix gx, gy, gz; int i, j;
    for (i = 0; i < 4; i++) for (j = 0; j < 4; j++) {
        gx[i][j] = -0.9 + 0.6 * j; gy[i][j] = -0.9 + 0.6 * i;
        gz[i][j] = ((i == 1 || i == 2) && (j == 1 || j == 2)) ? 0.8 : 0.0;
    }
    cell(c, 0xff000000);
    defbasis(1, bezier);
    rot(25.0, 'x');
    cpack(0xff80ff80); patchbasis(1, 1); patchprecision(8, 8); patchcurves(5, 4); patch(gx, gy, gz);
    done("patch");
}

static void t_nurbs(int c)          /* NURBS: a curve and a surface (libgl tessellates them) */
{
    static double knots[8] = { 0, 0, 0, 0, 1, 1, 1, 1 };
    static double ctl[4][3] = { { -0.9, -0.2, 0 }, { -0.3, 0.9, 0 }, { 0.3, -0.9, 0 }, { 0.9, 0.3, 0 } };
    static double sctl[4][4][3]; int i, j;
    for (i = 0; i < 4; i++) for (j = 0; j < 4; j++) {
        sctl[i][j][0] = -0.8 + 0.5 * j; sctl[i][j][1] = -0.8 + 0.5 * i;
        sctl[i][j][2] = ((i == 1 || i == 2) && (j == 1 || j == 2)) ? 0.7 : -0.2;
    }
    cell(c, 0xff000000);
    setnurbsproperty(N_PIXEL_TOLERANCE, 20.0);
    cpack(0xff4060c0);
    rot(20.0, 'x');
    bgnsurface();
    nurbssurface(8, knots, 8, knots, 3 * sizeof(double), 12 * sizeof(double), &sctl[0][0][0], 4, 4, N_V3D);
    endsurface();
    cpack(0xffffffff);
    bgncurve(); nurbscurve(8, knots, 3 * sizeof(double), &ctl[0][0], 4, N_V3D); endcurve();
    done("nurbs");
}

static void t_depthcue(int c)       /* RGB depth cueing (lRGBrange; not carried out by the HLE) */
{
    cell(c, 0xff000000);
    depthcue(TRUE);
    lRGBrange(255, 255, 0, 0, 40, 160, zmin, zmax);
    bgnpolygon(); vtx(-0.9, -0.9, 0.9); vtx(0.9, -0.9, -0.9); vtx(0.0, 0.9, 0.0); endpolygon();
    bgnline(); vtx(-0.9, 0.8, -0.9); vtx(0.9, 0.6, 0.9); endline();
    depthcue(FALSE);
    done("depthcue");
}

static void fogtest(int c, long mode, const char *name)   /* fogvertex: per vertex and per pixel */
{
    static float exp_[4] = { 0.6, 0.5, 0.5, 0.5 }, lin[5] = { 0.5, 6.0, 0.3, 0.4, 0.5 };
    cell(c, 0xff000000);
    perspective(900, 1.0, 0.1, 10.0);
    fogvertex(mode, mode == FG_VTX_EXP || mode == FG_PIX_EXP ? exp_ : lin);
    fogvertex(FG_ON, dummy);
    cpack(0xff0040ff);
    bgnpolygon(); vtx(-1.0, -1.0, -0.3); vtx(1.0, -1.0, -6.0); vtx(0.0, 1.0, -1.5); endpolygon();
    fogvertex(FG_OFF, dummy);
    done(name);
}
static void t_fogv(int c) { fogtest(c, FG_VTX_EXP, "fog_vtx_exp"); }
static void t_fogp(int c) { fogtest(c, FG_PIX_LIN, "fog_pix_lin"); }

static void t_light(int c)          /* materials, an infinite light, local viewer, two sides, attenuation */
{
    cell(c, 0xff000000);
    lights();
    lmbind(MATERIAL, 1); lmbind(BACKMATERIAL, 2); lmbind(LIGHT0, 1); lmbind(LMODEL, 1);
    grid(1);
    rot(180.0, 'y');                /* the same grid's back, smaller: BACKMATERIAL under TWOSIDE */
    scale(0.4, 0.4, 0.4);
    grid(1);
    done("light");
}

static void t_spot(int c)           /* a spotlight beside the infinite light */
{
    cell(c, 0xff000000);
    lights();
    lmbind(MATERIAL, 1); lmbind(LIGHT0, 1); lmbind(LIGHT1, 2); lmbind(LMODEL, 2);
    grid(1);
    done("spot");
}

static void t_lmcolor(int c)        /* lmcolor(LMC_AD) and LMC_EMISSION: cpack colours into the material */
{
    int i;
    cell(c, 0xff000000);
    lights();
    lmbind(MATERIAL, 1); lmbind(LIGHT0, 1); lmbind(LMODEL, 2);
    lmcolor(LMC_AD);
    grid(1);
    lmcolor(LMC_EMISSION);
    bgnpolygon();
    for (i = 0; i < 3; i++) {
        cpack(0xff000000 | 0x40UL << (8 * i)); nrm(0, 0, 1); vtx(-0.3 + 0.3 * i, 0.5 - 0.4 * (i & 1), 0.1);
    }
    endpolygon();
    lmcolor(LMC_COLOR);
    done("lmcolor");
}

static void t_nmode(int c)          /* a non-uniform scale with nmode NAUTO (left) and NNORMALIZE (right) */
{
    cell(c, 0xff000000);
    lights();
    lmbind(MATERIAL, 1); lmbind(LIGHT0, 1); lmbind(LMODEL, 2);
    pushmatrix(); translate(-0.5, 0.0, 0.0); scale(0.5, 1.6, 1.0); scale(0.6, 0.6, 0.6); grid(1); popmatrix();
    nmode(NNORMALIZE);
    pushmatrix(); translate(0.5, 0.0, 0.0); scale(0.5, 1.6, 1.0); scale(0.6, 0.6, 0.6); grid(1); popmatrix();
    done("nmode");
}

static unsigned long px[32 * 32];
static void pxinit(void)
{
    int x, y;
    for (y = 0; y < 32; y++) for (x = 0; x < 32; x++)
        px[y * 32 + x] = 0xc8000000UL | (unsigned long)(((x ^ y) & 4) ? 255 : 40) << 16 |
                         (unsigned long)(y * 8) << 8 | (unsigned long)(x * 8);
}

static void t_rectwrite(int c)      /* lrectwrite, plain and through rectzoom */
{
    cell(c, 0xff000000);
    lrectwrite(cx + 2, cy + 2, cx + 33, cy + 33, px);
    rectzoom(1.5, 2.0);
    lrectwrite(cx + 36, cy + 2, cx + 51, cy + 17, px);
    rectzoom(3.0, 1.0);
    lrectwrite(cx + 2, cy + 40, cx + 9, cy + 47, px);
    rectzoom(1.0, 1.0);
    done("rectwrite");
}

static void t_pixmode(int c)        /* pixmode: top to bottom, a stride, bitmaps expanded to two colours */
{
    static unsigned long bits[16]; int i;
    for (i = 0; i < 16; i++) bits[i] = 0xf0f0a5c3UL ^ ((unsigned long)i * 0x01010101UL);
    cell(c, 0xff000000);
    pixmode(PM_TTOB, 1);
    lrectwrite(cx + 2, cy + 2, cx + 25, cy + 25, px);
    pixmode(PM_TTOB, 0);
    pixmode(PM_STRIDE, 32);
    lrectwrite(cx + 30, cy + 2, cx + 45, cy + 17, px + 32 * 4 + 8);
    pixmode(PM_STRIDE, 0);
    pixmode(PM_SIZE, 1); pixmode(PM_EXPAND, 1); pixmode(PM_C0, 0xff400000); pixmode(PM_C1, 0xff00ffff);
    lrectwrite(cx + 2, cy + 40, cx + 33, cy + 55, bits);
    pixmode(PM_EXPAND, 0); pixmode(PM_SIZE, 32);
    done("pixmode");
}

static void t_rectcopy(int c)       /* rectcopy, plain and zoomed */
{
    cell(c, 0xff000000);
    cpack(0xff0000ff); rectf(-1.0, -1.0, -0.5, -0.5);
    cpack(0xff00ff00); rectf(-0.75, -0.75, -0.25, -0.6);
    rectcopy(cx, cy, cx + 15, cy + 15, cx + 32, cy);
    rectzoom(2.0, 1.5);
    rectcopy(cx, cy, cx + 15, cy + 15, cx, cy + 32);
    rectzoom(1.0, 1.0);
    done("rectcopy");
}

static void t_zread(int c)          /* the depth buffer read back (readsource SRC_ZBUFFER) */
{
    long n; int i;
    cell(c, 0xff000000);
    zbuffer(TRUE);
    tri(0.9);
    readsource(SRC_ZBUFFER);
    memset(rbuf, 0, sizeof rbuf);
    n = lrectread(cx, cy, cx + CW - 1, cy + CW - 1, rbuf);
    sayi(" zn=%ld", n);
    sayi(" z=%08lx", (long)crc32((unsigned char *)rbuf, CW * CW * 4));
    for (i = 0; i < 4; i++) sayi(" %08lx", (long)rbuf[(20 + 10 * i) * CW + 32]);
    readsource(SRC_AUTO);
    done("zread");
}

static void t_linestyle(int c)      /* deflinestyle, setlinestyle, lsrepeat, resetls */
{
    cell(c, 0xff000000);
    deflinestyle(1, 0xf0f0); deflinestyle(2, 0x3f0f);
    setlinestyle(1); lsrepeat(3);
    bgnline(); vtx(-0.9, -0.9, 0); vtx(0.9, -0.3, 0); vtx(-0.9, 0.2, 0); endline();
    setlinestyle(2); lsrepeat(1); resetls(FALSE);
    move2(-0.9, 0.4); draw2(0.0, 0.5); draw2(0.9, 0.4);
    move2(-0.9, 0.6); draw2(0.9, 0.9);
    resetls(TRUE); linewidth(3);
    bgnline(); vtx(-0.9, 0.0, 0); vtx(0.9, 0.1, 0); endline();
    done("linestyle");
}

static void t_pattern(int c)        /* defpattern, setpattern */
{
    static unsigned short pat[16]; int i;
    for (i = 0; i < 16; i++) pat[i] = (unsigned short)((0x5555 << (i & 1)) ^ (i * 0x0101));
    cell(c, 0xff000000);
    defpattern(1, 16, pat);
    setpattern(1);
    tri(0.95);
    setpattern(0);
    done("pattern");
}

static void t_wide(int c)           /* fractional widths and sizes, subpixel off then on */
{
    int sp;
    cell(c, 0xff000000);
    for (sp = 0; sp < 2; sp++) {
        subpixel(sp);
        linewidthf(3.5);
        cpack(sp ? 0xff00ffff : 0xffffffff);
        bgnline(); vtx(-0.9, -0.85 + sp, 0); vtx(0.9, -0.6 + sp, 0); endline();
        pntsizef(4.5);
        bgnpoint(); vtx(-0.6, -0.3 + sp, 0); vtx(-0.13, -0.27 + sp, 0); vtx(0.41, -0.22 + sp, 0); endpoint();
    }
    subpixel(FALSE);
    done("wide");
}

static void t_smooth(int c)         /* antialiased points, lines (end-corrected) and polygons */
{
    cell(c, 0xff000000);
    blendfunction(BF_SA, BF_MSA);
    linesmooth(SML_ON);
    bgnline(); vtx(-0.9, -0.9, 0); vtx(0.9, -0.5, 0); endline();
    linesmooth(SML_ON | SML_END_CORRECT); linewidth(2);
    bgnline(); vtx(-0.9, -0.4, 0); vtx(0.9, 0.0, 0); endline();
    linesmooth(SML_OFF); linewidth(1);
    pntsmooth(SMP_ON); pntsize(3);
    bgnpoint(); vtx(-0.5, 0.2, 0); vtx(0.27, 0.23, 0); endpoint();
    pntsmooth(SMP_OFF);
    blendfunction(BF_MIN_SA_MDA, BF_ONE);
    polysmooth(PYSM_ON);
    pushmatrix(); translate(0.0, 0.5, 0.0); scale(0.4, 0.4, 1.0); rot(13.0, 'z'); tri(0.9); popmatrix();
    polysmooth(PYSM_OFF);
    done("smooth");
}

static void t_blend(int c)          /* blendfunction's factors over stripes; the constant colour */
{
    static long f[6][2] = { { BF_SA, BF_MSA }, { BF_DC, BF_ZERO }, { BF_ONE, BF_ONE }, { BF_MDC, BF_SC },
                            { BF_DA, BF_MDA }, { BF_CA, BF_MCC } };
    int i;
    cell(c, 0xff000000);
    cpack(0xff2080ff); rectf(-1.0, -1.0, 0.0, 1.0);
    cpack(0x40ff8020); rectf(0.0, -1.0, 1.0, 1.0);
    for (i = 0; i < 6; i++) {
        if (f[i][0] == BF_CA && !getgdesc(GD_BLENDCOLOR)) continue;
        if (f[i][0] == BF_CA) blendcolor(0.25, 0.5, 0.75, 0.6);
        blendfunction(f[i][0], f[i][1]);
        cpack(0x8000ffff ^ ((unsigned long)i * 0x00203040UL));
        rectf(-0.9, -0.9 + 0.3 * i, 0.9, -0.75 + 0.3 * i);
    }
    blendfunction(BF_ONE, BF_ZERO);
    done("blend");
}

static void t_afunction(int c)      /* the alpha test */
{
    cell(c, 0xff000000);
    afunction(0x80, AF_GREATER);
    bgnpolygon();
    cpack(0x00ff0000); vtx(-0.9, -0.9, 0); cpack(0xffff0000); vtx(0.9, -0.9, 0);
    cpack(0xff00ff00); vtx(0.9, 0.9, 0); cpack(0x0000ff00); vtx(-0.9, 0.9, 0);
    endpolygon();
    afunction(0x40, AF_LEQUAL);
    cpack(0x30ffffff); rectf(-0.5, -0.5, 0.5, 0.5);
    done("afunction");
}

static void t_logicop(int c)        /* RGB logic ops */
{
    cell(c, 0xff000000);
    tri(1.0);
    logicop(LO_XOR); cpack(0xffffffff); rectf(-0.5, -0.9, 0.5, 0.9);
    logicop(LO_ANDR); cpack(0xff80c040); rectf(-0.9, -0.2, 0.9, 0.2);
    logicop(LO_NOR); cpack(0xff0f0f0f); rectf(-0.9, 0.5, 0.0, 0.9);
    logicop(LO_SRC);
    done("logicop");
}

static void t_stencil(int c)        /* stencil: a box written, then a triangle kept inside it */
{
    if (!have_stencil) { printf("S stencil skipped: no stencil planes\n"); return; }
    cell(c, 0xff000000);
    stencil(TRUE, 1, SF_ALWAYS, 0xff, ST_REPLACE, ST_REPLACE, ST_REPLACE);
    wmpack(0);
    rectf(-0.6, -0.6, 0.6, 0.6);
    wmpack(0xffffffff);
    stencil(TRUE, 1, SF_EQUAL, 0xff, ST_KEEP, ST_KEEP, ST_INCR);
    tri(0.95);
    stencil(TRUE, 2, SF_EQUAL, 0xff, ST_KEEP, ST_KEEP, ST_KEEP);
    cpack(0xffffffff); rectf(-1.0, -0.1, 1.0, 0.1);
    stencil(FALSE, 0, SF_ALWAYS, 0xff, ST_KEEP, ST_KEEP, ST_KEEP);
    done("stencil");
}

static void t_masks(int c)          /* wmpack, RGBwritemask, zwritemask */
{
    cell(c, 0xff404040);
    wmpack(0xff00ff00); cpack(0xffffffff); rectf(-0.9, -0.9, 0.0, 0.0);
    RGBwritemask(0xff, 0x00, 0x0f); cpack(0xffffffff); rectf(0.0, -0.9, 0.9, 0.0);
    wmpack(0xffffffff);
    zbuffer(TRUE); zwritemask(0);
    cpack(0xff0000ff); rectf(-0.9, 0.1, 0.9, 0.9);
    zwritemask(0xffffffff);
    cpack(0xff00ff00); bgnpolygon(); vtx(-0.9, 0.1, 0.5); vtx(0.9, 0.1, 0.5); vtx(0.0, 0.9, -0.5); endpolygon();
    done("masks");
}

static void t_zfunction(int c)      /* zfunction's comparisons */
{
    static long f[4] = { ZF_GREATER, ZF_EQUAL, ZF_NOTEQUAL, ZF_ALWAYS };
    int i;
    cell(c, 0xff000000);
    zbuffer(TRUE);
    zfunction(ZF_LESS);
    tri(0.9);
    for (i = 0; i < 4; i++) {
        zfunction(f[i]);
        cpack(0xff000000 | 0x3f3f3fUL * (i + 1));
        bgnpolygon(); vtx(-1.0, -0.9 + 0.45 * i, 0.0); vtx(1.0, -0.9 + 0.45 * i, 0.0); vtx(1.0, -0.6 + 0.45 * i, 0.0);
        vtx(-1.0, -0.6 + 0.45 * i, 0.0); endpolygon();
    }
    done("zfunction");
}

static void t_acbuf(int c)          /* the accumulation buffer */
{
    if (!have_acbuf) { printf("S acbuf skipped: no accumulation buffer\n"); return; }
    cell(c, 0xff000000);
    acbuf(AC_CLEAR, 0.0);
    tri(0.9);
    acbuf(AC_ACCUMULATE, 0.5);
    cpack(0xff000000); clear();
    rot(90.0, 'z'); tri(0.7);
    acbuf(AC_ACCUMULATE, 0.5);
    acbuf(AC_MULT, 1.5);
    acbuf(AC_ADD, -0.05);
    acbuf(AC_RETURN, 1.0);
    done("acbuf");
}

static void t_texture(int c)        /* texdef2d, tevdef: modulate and decal, point and bilinear */
{
    static float tp1[] = { TX_MINFILTER, TX_POINT, TX_MAGFILTER, TX_POINT, TX_WRAP, TX_REPEAT, TX_NULL };
    static float tp2[] = { TX_MINFILTER, TX_BILINEAR, TX_MAGFILTER, TX_BILINEAR, TX_WRAP, TX_CLAMP, TX_NULL };
    static float tv1[] = { TV_MODULATE, TV_NULL }, tv2[] = { TV_DECAL, TV_NULL };
    cell(c, 0xff000000);
    texdef2d(1, 4, 16, 16, tex, 0, tp1); texdef2d(2, 4, 16, 16, tex, 0, tp2);
    tevdef(1, 0, tv1); tevdef(2, 0, tv2);
    texbind(TX_TEXTURE_0, 1); tevbind(TV_ENV0, 1);
    cpack(0xffffff80); texquad(-0.95, -0.95, -0.05, -0.05, 2.0);
    texbind(TX_TEXTURE_0, 2); tevbind(TV_ENV0, 2);
    texquad(0.05, -0.95, 0.95, -0.05, 1.4);
    tevbind(TV_ENV0, 1);
    bgnpolygon();
    cpack(0xff0000ff); tx2(0.0, 0.0); vtx(-0.9, 0.05, 0.0);
    cpack(0xff00ff00); tx2(1.0, 0.0); vtx(0.9, 0.05, 0.0);
    cpack(0xffff0000); tx2(0.5, 1.0); vtx(0.0, 0.95, 0.0);
    endpolygon();
    texbind(TX_TEXTURE_0, 0); tevbind(TV_ENV0, 0);
    done("texture");
}

static void t_texgen(int c)         /* texgen: TG_LINEAR (s), TG_CONTOUR (t); then TG_SPHEREMAP */
{
    static float tp[] = { TX_MINFILTER, TX_POINT, TX_MAGFILTER, TX_POINT, TX_WRAP, TX_REPEAT, TX_NULL };
    static float tv[] = { TV_DECAL, TV_NULL };
    static float sp[4] = { 2.0, 0.0, 0.0, 0.5 }, tq[4] = { 0.0, 3.0, 1.0, 0.0 };
    cell(c, 0xff000000);
    texdef2d(3, 4, 16, 16, tex, 0, tp); tevdef(3, 0, tv);
    texbind(TX_TEXTURE_0, 3); tevbind(TV_ENV0, 3);
    rot(20.0, 'z');
    texgen(TX_S, TG_LINEAR, sp); texgen(TX_T, TG_CONTOUR, tq);
    texgen(TX_S, TG_ON, dummy); texgen(TX_T, TG_ON, dummy);
    pushmatrix(); translate(0.0, -0.45, 0.0); scale(1.0, 0.5, 1.0); tri(0.9); popmatrix();
    texgen(TX_S, TG_SPHEREMAP, dummy); texgen(TX_T, TG_SPHEREMAP, dummy);
    texgen(TX_S, TG_ON, dummy); texgen(TX_T, TG_ON, dummy);
    pushmatrix(); translate(0.0, 0.45, 0.0); scale(0.9, 0.45, 1.0); grid(1); popmatrix();
    texgen(TX_S, TG_OFF, dummy); texgen(TX_T, TG_OFF, dummy);
    done("texgen");
}

static void t_texmag(int c)         /* TX_SHARPEN (left) and TX_BICUBIC (right) magnification */
{
    static float tp1[] = { TX_MINFILTER, TX_MIPMAP_TRILINEAR, TX_MAGFILTER, TX_SHARPEN, TX_NULL };
    static float tp2[] = { TX_MINFILTER, TX_BILINEAR, TX_MAGFILTER, TX_BICUBIC, TX_NULL };
    static float tv[] = { TV_DECAL, TV_NULL };
    cell(c, 0xff000000);
    texdef2d(4, 4, 16, 16, tex, 0, tp1); texdef2d(5, 4, 16, 16, tex, 0, tp2); tevdef(4, 0, tv);
    tevbind(TV_ENV0, 4);
    texbind(TX_TEXTURE_0, 4); texquad(-1.0, -1.0, 0.0, 1.0, 0.5);
    texbind(TX_TEXTURE_0, 5); texquad(0.0, -1.0, 1.0, 1.0, 0.5);
    texbind(TX_TEXTURE_0, 0); tevbind(TV_ENV0, 0);
    done("texmag");
}

static void t_clipplane(int c)      /* a user clip plane */
{
    static float eq[4] = { 1.0, 0.5, 0.0, 0.25 };
    cell(c, 0xff000000);
    rot(30.0, 'z');
    clipplane(0, CP_DEFINE, eq);
    loadmatrix(ident);
    clipplane(0, CP_ON, dummy);
    tri(0.9);
    clipplane(0, CP_OFF, dummy);
    done("clipplane");
}

static Fontchar fc[128];
static unsigned short raster[122];
static void fontinit(void)          /* font 1: 'A' 40 x 20, 'B' 12 x 12, 'C' 70 x 10 (wide glyphs) */
{
    int i;
    for (i = 0; i < 122; i++) raster[i] = (unsigned short)(0xa5c3 ^ (i * 0x1111) ^ (i << 7));
    fc['A'].offset = 0; fc['A'].w = 40; fc['A'].h = 20; fc['A'].xoff = 0; fc['A'].yoff = 0; fc['A'].width = 42;
    fc['B'].offset = 60; fc['B'].w = 12; fc['B'].h = 12; fc['B'].xoff = -1; fc['B'].yoff = 2; fc['B'].width = 14;
    fc['C'].offset = 72; fc['C'].w = 70; fc['C'].h = 10; fc['C'].xoff = 2; fc['C'].yoff = -3; fc['C'].width = 71;
    defrasterfont(1, 20, 128, fc, 122, raster);
}

static void t_font(int c)           /* charstr in the default font, then font 1's wide glyphs */
{
    short x, y;
    cell(c, 0xff000000);
    cpack(0xffffffff); cmov2(-0.95, -0.9); charstr("Ab1%");
    getcpos(&x, &y); sayi(" cpos=%ld", (long)x); sayi(",%ld", (long)y);
    font(1); cpack(0xff00ffff);
    cmov2(-0.95, -0.4); charstr("AB");
    cmov2(-0.95, 0.3); charstr("CA");
    getcpos(&x, &y); sayi(" cpos1=%ld", (long)x); sayi(",%ld", (long)y);
    sayi(" width=%ld", strwidth("ABC")); sayi(" height=%ld", getheight()); sayi(" desc=%ld", getdescender());
    font(0);
    done("font");
}

static void t_feedback(int c)       /* feedback buffers with passthrough, printed as words */
{
    static float fb[4096]; long n, i;
    cell(c, 0xff000000);
    memset(fb, 0, sizeof fb);
    feedback(fb, 2048);
    rot(15.0, 'z');
    tri(0.5);
    bgnpolygon(); cpack(0xff00ff00); vtx(-0.5, 0.5, 0.0); vtx(0.5, 0.5, 0.0); vtx(0.0, 1.5, 0.0); endpolygon();
    passthrough(0x1234);
    bgnline(); vtx(-2.0, 0.0, 0.0); vtx(0.5, 0.25, 0.0); endline();
    bgnpoint(); vtx(0.25, -0.25, 0.0); vtx(1.5, 0.0, 0.0); endpoint();
    move2(-0.3, -0.3); draw2(0.3, -0.2);
    cmov2(-0.25, 0.25); charstr("x");
    rectf(-0.2, -0.2, 0.1, 0.1);
    n = endfeedback(fb);
    sayi(" n=%ld", n);
    for (i = 0; i < n && i < 600; i++) sayi(" %08lx", (long)((unsigned long *)fb)[i]);
    loadmatrix(ident);
    tri(0.5);
    done("feedback");
}

static void t_select(int c)         /* gselect: names and hits */
{
    static short sb[256]; long hits, i;
    cell(c, 0xff000000);
    memset(sb, 0, sizeof sb);
    gselect(sb, 256);
    initnames();
    pushname(1); tri(0.5);
    loadname(2); rectf(1.5, 1.5, 2.5, 2.5);             /* outside: no hit */
    pushname(0x1234); bgnline(); vtx(-2.0, 0.0, 0.0); vtx(2.0, 0.1, 0.0); endline(); popname();
    loadname(3); bgnpoint(); vtx(0.9, 0.9, 0.0); endpoint();
    loadname(4); cmov2(0.0, 0.0); charstr("s");
    popname();
    hits = endselect(sb);
    sayi(" hits=%ld", hits);
    for (i = 0; i < 48; i++) sayi(" %ld", (long)sb[i]);
    tri(0.4);
    done("select");
}

static void t_bbox2(int c)          /* bbox2 culling in display lists: only the green box survives */
{
    cell(c, 0xff000000);
    makeobj(10); bbox2(4, 4, 5.0, 5.0, 6.0, 6.0); cpack(0xff0000ff); rectf(-0.9, -0.9, -0.1, -0.1); closeobj();
    makeobj(11); bbox2(4, 4, -1.0, -1.0, 1.0, 1.0); cpack(0xff00ff00); rectf(-0.8, 0.1, -0.1, 0.8); closeobj();
    makeobj(12); bbox2(100, 100, -0.5, -0.5, 0.5, 0.5); cpack(0xffff0000); rectf(0.1, 0.1, 0.9, 0.9); closeobj();
    callobj(10); callobj(11); callobj(12);
    delobj(10); delobj(11); delobj(12);
    done("bbox2");
}

static void t_dlist(int c)          /* display lists calling display lists, with transforms */
{
    cell(c, 0xff000000);
    makeobj(20); pushmatrix(); rot(30.0, 'z'); tri(0.5); popmatrix(); closeobj();
    makeobj(21); translate(-0.4, -0.4, 0.0); callobj(20); translate(0.8, 0.8, 0.0); scale(0.5, 0.5, 1.0); callobj(20);
    closeobj();
    callobj(21);
    delobj(20); delobj(21);
    done("dlist");
}

static void t_gets(int c)           /* answers: the graphics position, the matrices, the modes */
{
    Coord gx, gy, gz, gw; Matrix m; short sx, sy; int i, j;
    cell(c, 0xff000000);
    perspective(600, 1.0, 1.0, 5.0);
    translate(0.1, -0.2, -2.5); rot(30.0, 'x'); rot(-20.0, 'y');
    move(0.25, -0.5, 0.1);
    getgpos(&gx, &gy, &gz, &gw);
    say(" gpos=%.9g", gx); say(",%.9g", gy); say(",%.9g", gz); say(",%.9g", gw);
    getmatrix(m);
    for (i = 0; i < 4; i++) for (j = 0; j < 4; j++) say(" m=%.9g", m[i][j]);
    cmov(0.1, 0.2, 0.3); getcpos(&sx, &sy); sayi(" cpos=%ld", (long)sx); sayi(",%ld", (long)sy);
    linewidth(3); deflinestyle(5, 0x0ff0); setlinestyle(5); lsrepeat(2); backface(TRUE); shademodel(FLAT);
    sayi(" lwidth=%ld", getlwidth()); sayi(" lstyle=%ld", getlstyle()); sayi(" lsrepeat=%ld", getlsrepeat());
    sayi(" mmode=%ld", getmmode()); sayi(" backface=%ld", getbackface()); sayi(" sm=%ld", getsm());
    sayi(" dmode=%ld", getdisplaymode()); sayi(" planes=%ld", getplanes()); sayi(" zbuffer=%ld", (long)getzbuffer());
    sayi(" font=%ld", getfont());
    ortho(-1.0, 1.0, -1.0, 1.0, -1.0, 1.0); loadmatrix(ident);
    tri(0.6);
    done("gets");
}

static void whole(void)             /* window coordinates: (x, y) is the middle of pixel x, y */
{
    viewport(0, WW - 1, 0, WH - 1);
    ortho2(-0.5, WW - 0.5, -0.5, WH - 0.5);
}

static void saycpos(const char *fmt, int x0)    /* getcpos, from the window's column x0 and the cell's row 0 */
{
    short x, y; long ox, oy;
    getcpos(&x, &y); getorigin(&ox, &oy);
    sayi(fmt, x - ox - x0); sayi(",%ld", y - oy - cy);
}

static void t_readpixels(int c)     /* readRGB, readpixels and writeRGB along rows; getscrbox */
{
    static RGBvalue r[3 * CW]; static Colorindex ix[CW];
    long l, rt, bt, tp; int i;
    cell(c, 0xff000000);
    lrectwrite(cx + 2, cy + 2, cx + 33, cy + 33, px);
    whole();
    scrmask(cx + 1, cx + 60, cy + 3, cy + 50);
    getscrbox(&l, &rt, &bt, &tp);
    sayi(" box=%ld", l - cx); sayi(",%ld", rt - cx); sayi(",%ld", bt - cy); sayi(",%ld", tp - cy);
    scrmask(cx, cx + CW - 1, cy, cy + CW - 1);
    cmov2i(cx + 4, cy + 3);
    sayi(" rgb=%ld", readRGB(20, r, r + CW, r + 2 * CW));
    for (i = 0; i < 4; i++) { sayi(" %02lx", (long)r[i]); sayi("%02lx", (long)r[CW + i]); sayi("%02lx", (long)r[2 * CW + i]); }
    saycpos(" cpos=%ld", cx);
    sayi(" then=%ld", readRGB(10, r + 20, r + CW + 20, r + 2 * CW + 20));       /* (on from there) */
    sayi(" crc=%08lx", (long)crc32((unsigned char *)r, sizeof r));
    cmov2i(cx + 4, cy + 5);
    sayi(" red=%ld", readpixels(20, ix));
    sayi(" crc=%08lx", (long)crc32((unsigned char *)ix, sizeof ix));
    cmov2i(cx + 4, cy + 40); writeRGB(30, r, r + CW, r + 2 * CW);
    saycpos(" wrote=%ld", cx);
    cmov2i(WW - 8, cy + 3);                         /* up to the window's right edge, and on */
    sayi(" edge=%ld", readRGB(8, r, r + CW, r + 2 * CW)); sayi(",%ld", readRGB(8, r, r + CW, r + 2 * CW));
    cmov2i(-2, cy + 3);                             /* (outside the viewport: no position) */
    sayi(" out=%ld", readRGB(8, r, r + CW, r + 2 * CW));
    done("readpixels");
}

static void t_faces(int c)          /* backface and frontface on both windings */
{
    cell(c, 0xff000000);
    backface(TRUE);
    cpack(0xff0000ff); bgnpolygon(); vtx(-0.9, -0.9, 0); vtx(-0.1, -0.9, 0); vtx(-0.5, -0.1, 0); endpolygon();
    cpack(0xff00ff00); bgnpolygon(); vtx(0.1, -0.9, 0); vtx(0.5, -0.1, 0); vtx(0.9, -0.9, 0); endpolygon();
    backface(FALSE); frontface(TRUE);
    cpack(0xffff0000); bgnpolygon(); vtx(-0.9, 0.1, 0); vtx(-0.1, 0.1, 0); vtx(-0.5, 0.9, 0); endpolygon();
    cpack(0xffffff00); bgnpolygon(); vtx(0.1, 0.1, 0); vtx(0.5, 0.9, 0); vtx(0.9, 0.1, 0); endpolygon();
    frontface(FALSE);
    done("faces");
}

static void t_polymode(int c)       /* polymode: lines, points, hollow, fast lines */
{
    static long m[4] = { PYM_LINE, PYM_POINT, PYM_HOLLOW, PYM_LINE_FAST };
    int i;
    cell(c, 0xff000000);
    for (i = 0; i < 4; i++) {
        polymode(m[i]);
        pushmatrix(); translate(i & 1 ? 0.5 : -0.5, i & 2 ? 0.5 : -0.5, 0.0); scale(0.45, 0.45, 1.0); tri(0.9); popmatrix();
    }
    polymode(PYM_FILL);
    done("polymode");
}

static void t_scrmask(int c)        /* scrmask inside the viewport: clear() and drawing clipped to it */
{
    cell(c, 0xff000000);
    scrmask(cx + 10, cx + 50, cy + 5, cy + 40);
    cpack(0xff604020); clear();
    tri(0.95);
    scrmask(cx, cx + CW - 1, cy, cy + CW - 1);
    done("scrmask");
}

static void t_tmesh(int c)          /* triangle meshes with swaptmesh, quad strips, closed lines */
{
    int i;
    cell(c, 0xff000000);
    bgntmesh();
    for (i = 0; i < 8; i++) {
        cpack(0xff000000 | (unsigned long)(i * 30) | (unsigned long)(255 - i * 30) << 16);
        vtx(-0.9 + 0.25 * i, (i & 1) ? -0.3 : -0.9, 0.0);
        if (i == 4) swaptmesh();
    }
    endtmesh();
    bgnqstrip();
    for (i = 0; i < 8; i++) {
        cpack(0xff00ff00 ^ (unsigned long)(i * 0x102030)); vtx(-0.9 + 0.25 * (i >> 1), (i & 1) ? 0.4 : 0.0, 0.0);
    }
    endqstrip();
    cpack(0xffffffff);
    bgnclosedline(); vtx(-0.9, 0.5, 0); vtx(0.9, 0.55, 0); vtx(0.5, 0.95, 0); vtx(-0.6, 0.9, 0); endclosedline();
    done("tmesh");
}

static void t_overlay(int c)        /* the overlay planes: drawmode(OVERDRAW), read back from SRC_OVER */
{
    long n;
    if (getgdesc(GD_BITS_OVER_SNG_CMODE) < 2) {
        printf("S overlay skipped: %ld overlay planes\n", getgdesc(GD_BITS_OVER_SNG_CMODE));
        return;
    }
    cell(c, 0xff202020);
    tri(0.9);
    overlay(2); gconfig();
    drawmode(OVERDRAW);
    mapcolor(1, 255, 255, 0); mapcolor(2, 0, 255, 255); mapcolor(3, 255, 0, 255);
    viewport(cx, cx + CW - 1, cy, cy + CW - 1); scrmask(cx, cx + CW - 1, cy, cy + CW - 1);
    ortho(-1.0, 1.0, -1.0, 1.0, -1.0, 1.0); loadmatrix(ident);
    color(0); clear();
    color(1); rectf(-0.8, -0.8, 0.2, 0.2);
    color(2); rectf(-0.2, -0.2, 0.8, 0.8);
    color(3); bgnline(); vtx(-0.9, 0.9, 0); vtx(0.9, -0.9, 0); endline();
    readsource(SRC_OVER);
    pixmode(PM_SIZE, 16);
    memset(cibuf, 0, sizeof cibuf);
    n = rectread(cx, cy, cx + CW - 1, cy + CW - 1, cibuf);
    sayi(" on=%ld", n); sayi(" over=%08lx", (long)crc32((unsigned char *)cibuf, sizeof cibuf));
    drawmode(NORMALDRAW);
    done("overlay");
}

/* ======================================================================== colour-map window tests */

static void cireset(void)
{
    writemask(0xfff); logicop(LO_SRC); shademodel(GOURAUD); depthcue(FALSE); setpattern(0);
    lmbind(MATERIAL, 0); lmbind(LIGHT0, 0); lmbind(LMODEL, 0); zbuffer(FALSE);
    pixreset(16);
}

static void cicell(int c, Colorindex bg)
{
    cx = (c % NCOL) * CW; cy = (c / NCOL) * CW;
    viewport(cx, cx + CW - 1, cy, cy + CW - 1);
    scrmask(cx, cx + CW - 1, cy, cy + CW - 1);
    color(bg); clear();
    ortho(-1.0, 1.0, -1.0, 1.0, -1.0, 1.0);
    loadmatrix(ident);
}

static void cidone(const char *name)
{
    long n;
    pixreset(16);
    finish();
    memset(cibuf, 0, sizeof cibuf);
    n = rectread(cx, cy, cx + CW - 1, cy + CW - 1, cibuf);
    printf("T %s crc=%08lx n=%ld%s\n", name, crc32((unsigned char *)cibuf, sizeof cibuf), n, line);
    fflush(stdout);
    line[0] = 0;
    cireset();
}

static void ci_tests(void)
{
    static float cimat[] = { COLORINDEXES, 32.0, 40.0, 63.0, LMNULL };
    static Colorindex ix[16 * 16], row[16], si[4] = { 16, 47, 31, 60 };
    static const Coord sp[4][3] = { { -0.9, -0.9, 0 }, { 0.9, -0.9, 0 }, { 0.9, 0.9, 0 }, { -0.9, 0.9, 0 } };
    static unsigned short pat[16];
    int i;

    cicell(0, 7);                                   /* writemask */
    color(0x35); rectf(-0.9, -0.9, 0.9, 0.9);
    writemask(0x0f0); color(0xfaa); rectf(-0.5, -0.5, 0.5, 0.5); writemask(0xfff);
    cidone("ci_writemask");

    cicell(1, 0);                                   /* smooth indexes */
    bgnpolygon(); color(16); vtx(-0.9, -0.9, 0); color(47); vtx(0.9, -0.9, 0); color(31); vtx(0.0, 0.9, 0); endpolygon();
    cidone("ci_smooth");

    cicell(2, 0);                                   /* colour-index lighting (COLORINDEXES) */
    lights();
    lmdef(DEFMATERIAL, 3, 0, cimat);
    lmbind(MATERIAL, 3); lmbind(LIGHT0, 1); lmbind(LMODEL, 2);
    grid(1);
    cidone("ci_light");

    cicell(3, 0);                                   /* colour-index depth cueing (lshaderange) */
    depthcue(TRUE); lshaderange(16, 47, zmin, zmax);
    bgnpolygon(); vtx(-0.9, -0.9, 0.9); vtx(0.9, -0.9, -0.9); vtx(0.0, 0.9, 0.0); endpolygon();
    depthcue(FALSE);
    cidone("ci_depthcue");

    cicell(4, 0);                                   /* rectwrite of indexes: plain, shifted, zoomed */
    for (i = 0; i < 256; i++) ix[i] = (Colorindex)(i & 63);
    rectwrite(cx + 2, cy + 2, cx + 17, cy + 17, ix);
    pixmode(PM_SHIFT, 2);
    rectwrite(cx + 20, cy + 2, cx + 35, cy + 17, ix);
    pixmode(PM_SHIFT, 0);
    rectzoom(2.0, 1.5);
    rectwrite(cx + 2, cy + 22, cx + 17, cy + 37, ix);
    rectzoom(1.0, 1.0);
    cidone("ci_rectwrite");

    cicell(5, 3);                                   /* logic ops on indexes */
    logicop(LO_XOR); color(0x3c); rectf(-0.6, -0.9, 0.6, 0.9);
    logicop(LO_NAND); color(0x15); rectf(-0.9, -0.2, 0.9, 0.2);
    logicop(LO_SRC);
    cidone("ci_logicop");

    cicell(6, 0);                                   /* splf: a shaded old-style polygon */
    splf(4, sp, si);
    cidone("ci_splf");

    cicell(7, 0);                                   /* a pattern on indexes */
    for (i = 0; i < 16; i++) pat[i] = (unsigned short)(0x0ff0 >> (i & 3));
    defpattern(2, 16, pat); setpattern(2);
    color(50); rectf(-0.9, -0.9, 0.9, 0.9);
    setpattern(0);
    cidone("ci_pattern");

    cicell(8, 0);                                   /* readpixels and writepixels of indexes */
    rectwrite(cx + 2, cy + 2, cx + 17, cy + 17, ix);
    whole();
    cmov2i(cx + 4, cy + 3);
    sayi(" ci=%ld", readpixels(10, row));
    for (i = 0; i < 10; i++) sayi(" %ld", (long)row[i]);
    saycpos(" cpos=%ld", cx);
    cmov2i(cx + 4, cy + 40); writepixels(10, row);
    saycpos(" wrote=%ld", cx);
    cidone("ci_readpixels");
}

/* ======================================================================== the program */

struct test { const char *name; void (*f)(int); };
static const struct test tests[] = {
    { "smoke", t_smoke }, { "concave", t_concave }, { "concave_off", t_convex }, { "oldpoly", t_oldpoly },
    { "circles", t_circles }, { "curves", t_curves }, { "patch", t_patch }, { "nurbs", t_nurbs },
    { "depthcue", t_depthcue }, { "fog_vtx_exp", t_fogv }, { "fog_pix_lin", t_fogp }, { "light", t_light },
    { "spot", t_spot }, { "lmcolor", t_lmcolor }, { "nmode", t_nmode }, { "rectwrite", t_rectwrite },
    { "pixmode", t_pixmode }, { "rectcopy", t_rectcopy }, { "zread", t_zread }, { "linestyle", t_linestyle },
    { "pattern", t_pattern }, { "wide", t_wide }, { "smooth", t_smooth }, { "blend", t_blend },
    { "afunction", t_afunction }, { "logicop", t_logicop }, { "stencil", t_stencil }, { "masks", t_masks },
    { "zfunction", t_zfunction }, { "acbuf", t_acbuf }, { "texture", t_texture }, { "texgen", t_texgen },
    { "texmag", t_texmag }, { "clipplane", t_clipplane }, { "font", t_font }, { "feedback", t_feedback },
    { "select", t_select }, { "bbox2", t_bbox2 }, { "dlist", t_dlist }, { "gets", t_gets },
    { "readpixels", t_readpixels }, { "faces", t_faces },
    { "polymode", t_polymode }, { "scrmask", t_scrmask }, { "tmesh", t_tmesh },
    { "overlay", t_overlay },                       /* last: it reconfigures the window */
};
#define NTESTS ((int)(sizeof tests / sizeof tests[0]))

static long openwin(const char *title, int x, long ymax)
{
    noborder();
    prefposition(x, x + WW - 1, ymax - WH, ymax - 1);
    return winopen((char *)title);
}

int main(int argc, char **argv)
{
    int i, k, n = 0, any = 0, want[NTESTS], ci = 0;
    long ymax; char ver[16];
    for (i = 0; i < NTESTS; i++) want[i] = 0;
    for (k = 1; k < argc; k++) {
        if (!strcmp(argv[k], "-l")) {
            for (i = 0; i < NTESTS; i++) printf("%s\n", tests[i].name);
            printf("ci (the colour-map window's nine)\n");
            return 0;
        }
        if (!strcmp(argv[k], "ci")) { ci = any = 1; continue; }
        for (i = 0; i < NTESTS; i++) if (!strcmp(argv[k], tests[i].name)) want[i] = any = 1;
    }
    if (!any) ci = 1;
    crcinit(); texinit(); pxinit(); fontinit();
    foreground();
    ymax = getgdesc(GD_YPMAX);
    rgbwin = openwin("igl", 0, ymax);
    RGBmode(); singlebuffer();
    if (getgdesc(GD_BITS_STENCIL) > 0) stensize(getgdesc(GD_BITS_STENCIL) < 8 ? getgdesc(GD_BITS_STENCIL) : 8);
    if (getgdesc(GD_BITS_ACBUF) > 0) acsize(getgdesc(GD_BITS_ACBUF));
    gconfig();
    have_stencil = getgconfig(GC_BITS_STENCIL); have_acbuf = getgconfig(GC_BITS_ACBUF);
    have_alpha = getgconfig(GC_BITS_ALPHA);
    zmin = getgconfig(GC_ZMIN); zmax = getgconfig(GC_ZMAX);
    memset(ver, 0, sizeof ver); gversion(ver);
    printf("I gversion %s\n", ver);
    printf("I getgdesc xpmax %ld ypmax %ld zmin %ld zmax %ld red %ld alpha %ld z %ld stencil %ld acbuf %ld over %ld"
           " pup %ld under %ld cmode %ld texture %ld tex3d %ld fogv %ld fogp %ld blendcolor %ld polysmooth %ld\n",
           getgdesc(GD_XPMAX), ymax, getgdesc(GD_ZMIN), getgdesc(GD_ZMAX), getgdesc(GD_BITS_NORM_SNG_RED),
           getgdesc(GD_BITS_NORM_SNG_ALPHA), getgdesc(GD_BITS_NORM_ZBUFFER), getgdesc(GD_BITS_STENCIL),
           getgdesc(GD_BITS_ACBUF), getgdesc(GD_BITS_OVER_SNG_CMODE), getgdesc(GD_BITS_PUP_SNG_CMODE),
           getgdesc(GD_BITS_UNDR_SNG_CMODE), getgdesc(GD_BITS_NORM_SNG_CMODE), getgdesc(GD_TEXTURE),
           getgdesc(GD_TEXTURE_3D), getgdesc(GD_FOGVERTEX), getgdesc(GD_FOGPIXEL), getgdesc(GD_BLENDCOLOR),
           getgdesc(GD_POLYSMOOTH));
    printf("I getgconfig red %ld green %ld blue %ld alpha %ld z %ld zmin %ld zmax %ld stencil %ld acbuf %ld\n",
           getgconfig(GC_BITS_RED), getgconfig(GC_BITS_GREEN), getgconfig(GC_BITS_BLUE), have_alpha,
           getgconfig(GC_BITS_ZBUFFER), zmin, zmax, have_stencil, have_acbuf);
    fflush(stdout);
    mmode(MVIEWING);
    reset();
    viewport(0, WW - 1, 0, WH - 1); scrmask(0, WW - 1, 0, WH - 1);
    czclear(0xff000000, zmax);
    for (i = 0; i < NTESTS; i++) if (!any || want[i]) tests[i].f(n++);
    if (ci) {
        if (getgdesc(GD_BITS_NORM_SNG_CMODE) < 6)
            printf("S ci skipped: %ld colour-map planes\n", getgdesc(GD_BITS_NORM_SNG_CMODE));
        else {
            ciwin = openwin("iglci", WW + 8, ymax);
            cmode(); singlebuffer(); gconfig();
            for (i = 0; i < 64; i++) mapcolor(i, i * 4, (63 - i) * 4, (i * 37) & 255);
            printf("I ci planes %ld\n", getplanes());
            mmode(MVIEWING);
            zmin = getgconfig(GC_ZMIN); zmax = getgconfig(GC_ZMAX);
            cireset();
            ci_tests();
        }
    }
    printf("I done\n");                             /* (no finish() here: one a test, check.py's cuts) */
    fflush(stdout);
    if (getenv("GLTEST_HOLD")) sleep(atoi(getenv("GLTEST_HOLD")));    /* the windows kept up for a shot */
    return 0;
}
