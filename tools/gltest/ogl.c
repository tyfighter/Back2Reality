/*
 * ogl.c: the RealityEngine's OpenGL as a program sees it (docs/re-tests.md).  For IRIX 5.3 and 6.2
 * (OpenGL 1.0 and their EXT and SGIS extensions: tools/gltest/build.sh builds it on 6.2 for both).
 *
 *   ogl [-l] [NAME...]      run every test (or those named), each in a 64 x 64 cell of one
 *                           512 x 384 single-buffered window at the screen's top left; -l lists them
 *
 * Each test draws in its own cell (viewport and scissor), reads the cell back (glReadPixels, RGBA
 * bytes) and prints one line:
 *
 *   T NAME crc=XXXXXXXX err=CODES [what it read or was answered]
 *
 * crc: CRC-32 of the cell's 64 x 64 x 4 bytes; err: each error glGetError reported after the test
 * (0 none).  The cells stay on screen: the window's last frame holds every test's drawing, for the
 * frame compares (tools/gltest/check.py, which cuts the trace at each test's glFinish: one a test,
 * none other).  GLTEST_HOLD=N in the environment: N seconds more before exiting, the windows still
 * up (tools/gltest/live53.txt and live62.txt take a shot then).  Lines starting "I " say what the program found (the
 * visual, the strings); "S NAME skipped: why" when the machine lacks what a test needs.  Every
 * answer is printed as the library gave it, floats with %.9g, so two machines' runs compare word for
 * word.  Nothing here knows the right answers: the runs are compared with each other (venice JIT,
 * which runs SGI's microcode, against venice HLE) and with GL's rules by eye.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <X11/Xlib.h>
#include <X11/Xutil.h>
#include <GL/gl.h>
#include <GL/glx.h>

#define CW 64                     /* a cell */
#define NCOL 8
#define NROW 6
#define WW (CW * NCOL)
#define WH (CW * NROW)

static Display *dpy;
static Window win;
static GLXContext ctx;
static XVisualInfo *vis;
static const char *exts = "";
static int have_accum, have_stencil, have_alpha;
static unsigned char cellbuf[CW * CW * 4 * 4];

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
static unsigned long crc32(const unsigned char *p, int n)
{
    unsigned long c = 0xffffffffUL;
    while (n--) c = crctab[(c ^ *p++) & 0xff] ^ (c >> 8);
    return c ^ 0xffffffffUL;
}

static int ext(const char *name)
{
    const char *p = exts; int n = strlen(name);
    while ((p = strstr(p, name)) != 0) {
        if ((p == exts || p[-1] == ' ') && (p[n] == ' ' || p[n] == 0)) return 1;
        p += n;
    }
    return 0;
}

/* ---- cells */
static int cx, cy;                /* the current cell's corner, window coordinates */

static void cell(int c, float r, float g, float b)
{
    cx = (c % NCOL) * CW; cy = (c / NCOL) * CW;
    glViewport(cx, cy, CW, CW);
    glScissor(cx, cy, CW, CW);
    glEnable(GL_SCISSOR_TEST);
    glClearColor(r, g, b, 1.0);
    glClearDepth(1.0);
    glClearStencil(0);
    glClear(GL_COLOR_BUFFER_BIT | GL_DEPTH_BUFFER_BIT | (have_stencil ? GL_STENCIL_BUFFER_BIT : 0));
    glMatrixMode(GL_PROJECTION); glLoadIdentity();
    glOrtho(-1.0, 1.0, -1.0, 1.0, -1.0, 1.0);
    glMatrixMode(GL_MODELVIEW); glLoadIdentity();
}

/* the end of a test: its cell's CRC, then the errors (and the state put back) */
static char line[16384];
static void done(const char *name)
{
    char errs[128]; int e, n = 0;
    glFinish();                                     /* one finish per test: tools/gltest/check.py cuts there */
    glPixelStorei(GL_PACK_ALIGNMENT, 1);
    glReadPixels(cx, cy, CW, CW, GL_RGBA, GL_UNSIGNED_BYTE, cellbuf);
    errs[0] = 0;
    while ((e = glGetError()) != GL_NO_ERROR && n < 8) sprintf(errs + strlen(errs), "%s%04x", n++ ? "," : "", e);
    printf("T %s crc=%08lx err=%s%s\n", name, crc32(cellbuf, CW * CW * 4), n ? errs : "0", line);
    fflush(stdout);
    line[0] = 0;
    glPopAttrib();
    glPushAttrib(GL_ALL_ATTRIB_BITS);
}

static void say(const char *fmt, double v)          /* " v" appended to the test's line */
{
    if (strlen(line) < sizeof line - 40) sprintf(line + strlen(line), fmt, v);
}
static void sayi(const char *fmt, long v)
{
    if (strlen(line) < sizeof line - 40) sprintf(line + strlen(line), fmt, v);
}

static void tri(float s)                               /* a smooth triangle, s its size */
{
    glBegin(GL_TRIANGLES);
    glColor3f(1.0, 0.0, 0.0); glVertex3f(-s, -s, 0.0);
    glColor3f(0.0, 1.0, 0.0); glVertex3f(s, -s, 0.5);
    glColor3f(0.0, 0.0, 1.0); glVertex3f(0.0, s, -0.5);
    glEnd();
}

static void zquad(float x0, float y0, float x1, float y1, float z)
{
    glBegin(GL_QUADS);
    glVertex3f(x0, y0, z); glVertex3f(x1, y0, z); glVertex3f(x1, y1, z); glVertex3f(x0, y1, z);
    glEnd();
}

/* an image: w x h RGBA bytes of a pattern */
static unsigned char img[64 * 64 * 4];
static void pattern(int w, int h)
{
    int x, y;
    for (y = 0; y < h; y++) for (x = 0; x < w; x++) {
        unsigned char *p = img + 4 * (y * w + x);
        p[0] = x * 255 / (w - 1); p[1] = y * 255 / (h - 1); p[2] = ((x ^ y) & 4) ? 255 : 40; p[3] = 200;
    }
}

/* ======================================================================== the tests */

static void t_clear_mask(int c)     /* glClear under a colour mask (the HLE's GL result since 2026-12-04) */
{
    cell(c, 0.2, 0.4, 0.6);
    glColorMask(GL_TRUE, GL_FALSE, GL_TRUE, GL_FALSE);
    glClearColor(1.0, 1.0, 0.0, 1.0);
    glClear(GL_COLOR_BUFFER_BIT);
    glColorMask(GL_TRUE, GL_TRUE, GL_TRUE, GL_TRUE);
    done("clear_mask");
}

static void t_rect(int c)           /* glRect (u.lo 0A..., 2026-12-02) */
{
    cell(c, 0.0, 0.0, 0.0);
    glColor3f(1.0, 0.5, 0.25); glRectf(-0.75, -0.5, 0.5, 0.75);
    glColor3f(0.0, 0.5, 1.0); glRecti(0, 0, 1, 1);
    done("rect");
}

static void t_edgeflag(int c)       /* glEdgeFlag under GL_LINE (not carried out by the HLE) */
{
    cell(c, 0.0, 0.0, 0.0);
    glPolygonMode(GL_FRONT_AND_BACK, GL_LINE);
    glColor3f(1.0, 1.0, 1.0);
    glBegin(GL_POLYGON);
    glEdgeFlag(GL_TRUE); glVertex2f(-0.8, -0.8);
    glEdgeFlag(GL_FALSE); glVertex2f(0.8, -0.8);
    glEdgeFlag(GL_TRUE); glVertex2f(0.8, 0.8);
    glEdgeFlag(GL_FALSE); glVertex2f(-0.8, 0.8);
    glEnd();
    glEdgeFlag(GL_TRUE);
    done("edgeflag");
}

static void t_poffset(int c)        /* glPolygonOffsetEXT (u.hi 2B) */
{
    float z[4]; int i;
    if (!ext("GL_EXT_polygon_offset")) { printf("S poffset skipped: no GL_EXT_polygon_offset\n"); return; }
    cell(c, 0.0, 0.0, 0.0);
    glEnable(GL_DEPTH_TEST);
    glColor3f(0.0, 0.0, 1.0);
    glBegin(GL_TRIANGLES); glVertex3f(-1, -1, -0.5); glVertex3f(1, -1, 0.5); glVertex3f(0, 1, 0.0); glEnd();
    glPolygonOffsetEXT(1.0, 0.001);
    glEnable(GL_POLYGON_OFFSET_EXT);
    glColor3f(1.0, 1.0, 0.0);       /* the same triangle again: pushed back, so the depth test keeps blue */
    glBegin(GL_TRIANGLES); glVertex3f(-1, -1, -0.5); glVertex3f(1, -1, 0.5); glVertex3f(0, 1, 0.0); glEnd();
    glDisable(GL_POLYGON_OFFSET_EXT);
    glReadPixels(cx + 32, cy + 20, 4, 1, GL_DEPTH_COMPONENT, GL_FLOAT, z);
    for (i = 0; i < 4; i++) say(" z=%.9g", z[i]);
    done("poffset");
}

static void t_clipplane(int c)      /* a user clip plane, and glGetClipPlane (the HLE answers 0s) */
{
    GLdouble eq[4] = { 1.0, 0.5, 0.0, 0.25 }, got[4]; int i;
    cell(c, 0.0, 0.0, 0.0);
    glRotatef(30.0, 0.0, 0.0, 1.0);
    glClipPlane(GL_CLIP_PLANE0, eq);
    glLoadIdentity();
    glEnable(GL_CLIP_PLANE0);
    tri(0.9);
    glDisable(GL_CLIP_PLANE0);
    glGetClipPlane(GL_CLIP_PLANE0, got);
    for (i = 0; i < 4; i++) say(" %.9g", got[i]);
    done("clipplane");
}

static void t_stipple(int c)        /* glPolygonStipple and glGetPolygonStipple (the HLE answers 1s) */
{
    GLubyte pat[128], got[128]; int i;
    for (i = 0; i < 128; i++) pat[i] = (GLubyte)(i * 37 + (i >> 2));
    cell(c, 0.0, 0.0, 0.0);
    glPolygonStipple(pat);
    glEnable(GL_POLYGON_STIPPLE);
    tri(0.95);
    glDisable(GL_POLYGON_STIPPLE);
    memset(got, 0, sizeof got);
    glGetPolygonStipple(got);
    sayi(" get=%08lx", (long)crc32(got, 128));
    done("stipple");
}

static void t_linestipple(int c)    /* glLineStipple, factor 2, and a strip's continued pattern */
{
    cell(c, 0.0, 0.0, 0.0);
    glLineStipple(2, 0x0f3f);
    glEnable(GL_LINE_STIPPLE);
    glColor3f(1.0, 1.0, 1.0);
    glBegin(GL_LINE_STRIP); glVertex2f(-0.9, -0.9); glVertex2f(0.9, -0.3); glVertex2f(-0.9, 0.4); glVertex2f(0.8, 0.9); glEnd();
    glLineWidth(3.0);
    glBegin(GL_LINES); glVertex2f(-0.9, 0.0); glVertex2f(0.9, 0.1); glEnd();
    glLineWidth(1.0);
    glDisable(GL_LINE_STIPPLE);
    done("linestipple");
}

static void t_fog(int c, GLenum hint, const char *name)   /* fog with GL_FOG_HINT (the HLE keeps no hint) */
{
    float col[4] = { 0.5, 0.5, 0.5, 1.0 };
    cell(c, 0.0, 0.0, 0.0);
    glMatrixMode(GL_PROJECTION); glLoadIdentity(); glFrustum(-0.1, 0.1, -0.1, 0.1, 0.1, 10.0);
    glMatrixMode(GL_MODELVIEW);
    glEnable(GL_FOG);
    glFogi(GL_FOG_MODE, GL_EXP);
    glFogf(GL_FOG_DENSITY, 0.6);
    glFogfv(GL_FOG_COLOR, col);
    glHint(GL_FOG_HINT, hint);
    glColor3f(1.0, 0.2, 0.0);
    glBegin(GL_TRIANGLES); glVertex3f(-1, -1, -0.3); glVertex3f(1, -1, -6.0); glVertex3f(0, 1, -1.5); glEnd();
    glDisable(GL_FOG);
    done(name);
}

static void t_eval1(int c)          /* evaluators: glMap1, glEvalCoord1 (u.lo 76: the HLE's since 2026-12-04), glEvalMesh1 */
{
    GLfloat pts[4][3] = { { -0.9, -0.8, 0.0 }, { -0.3, 0.9, 0.0 }, { 0.3, -0.9, 0.0 }, { 0.9, 0.8, 0.0 } };
    int i;
    cell(c, 0.0, 0.0, 0.0);
    glMap1f(GL_MAP1_VERTEX_3, 0.0, 1.0, 3, 4, &pts[0][0]);
    glEnable(GL_MAP1_VERTEX_3);
    glColor3f(1.0, 1.0, 0.0);
    glBegin(GL_LINE_STRIP);
    for (i = 0; i <= 20; i++) glEvalCoord1f(i / 20.0);
    glEnd();
    glMapGrid1f(10, 0.0, 1.0);
    glTranslatef(0.0, -0.1, 0.0);
    glColor3f(0.0, 1.0, 1.0);
    glEvalMesh1(GL_POINT, 0, 10);
    glDisable(GL_MAP1_VERTEX_3);
    done("eval1");
}

static void t_eval2(int c)          /* a bicubic patch: glMap2, glEvalMesh2, colours mapped too */
{
    GLfloat p[4][4][3], col[2][2][4] = { { { 1, 0, 0, 1 }, { 0, 1, 0, 1 } }, { { 0, 0, 1, 1 }, { 1, 1, 1, 1 } } };
    int i, j;
    for (i = 0; i < 4; i++) for (j = 0; j < 4; j++) {
        p[i][j][0] = -0.9 + 0.6 * j; p[i][j][1] = -0.9 + 0.6 * i;
        p[i][j][2] = ((i == 1 || i == 2) && (j == 1 || j == 2)) ? 0.8 : 0.0;
    }
    cell(c, 0.0, 0.0, 0.0);
    glMap2f(GL_MAP2_VERTEX_3, 0, 1, 3, 4, 0, 1, 12, 4, &p[0][0][0]);
    glMap2f(GL_MAP2_COLOR_4, 0, 1, 4, 2, 0, 1, 8, 2, &col[0][0][0]);
    glEnable(GL_MAP2_VERTEX_3); glEnable(GL_MAP2_COLOR_4);
    glMapGrid2f(8, 0.0, 1.0, 8, 0.0, 1.0);
    glEvalMesh2(GL_FILL, 0, 8, 0, 8);
    glDisable(GL_MAP2_VERTEX_3); glDisable(GL_MAP2_COLOR_4);
    done("eval2");
}

static void t_copypixels(int c)     /* glCopyPixels of colour (u.hi 89: the HLE's since 2026-12-04), plain and zoomed */
{
    cell(c, 0.0, 0.0, 0.0);
    glColor3f(1.0, 0.0, 0.0); glRectf(-1.0, -1.0, -0.5, -0.5);
    glColor3f(0.0, 1.0, 0.0); glRectf(-0.75, -0.75, -0.25, -0.6);
    glRasterPos2f(0.0, -1.0);
    glCopyPixels(cx, cy, 16, 16, GL_COLOR);
    glPixelZoom(2.0, -1.5);
    glRasterPos2f(-1.0, 0.9);
    glCopyPixels(cx, cy, 16, 16, GL_COLOR);
    glPixelZoom(1.0, 1.0);
    done("copypixels");
}

static void t_copydepth(int c)      /* glCopyPixels of depth, then a depth-tested quad shows it */
{
    cell(c, 0.0, 0.0, 0.0);
    glEnable(GL_DEPTH_TEST);
    glColor3f(0.3, 0.3, 0.3);
    glBegin(GL_TRIANGLES); glVertex3f(-1, -1, -0.8); glVertex3f(0, -1, 0.8); glVertex3f(-1, 0, 0.0); glEnd();
    glRasterPos2f(0.0, 0.0);
    glCopyPixels(cx, cy, 32, 32, GL_DEPTH);
    glDepthFunc(GL_LESS);
    glColor3f(1.0, 1.0, 0.0);
    zquad(-1.0, -1.0, 1.0, 1.0, 0.0);
    done("copydepth");
}

static void t_drawstencil(int c)    /* glDrawPixels of stencil indexes (u.hi 8B) */
{
    GLubyte s[32 * 32]; GLubyte back[8]; int i;
    if (!have_stencil) { printf("S drawstencil skipped: no stencil\n"); return; }
    for (i = 0; i < 32 * 32; i++) s[i] = (GLubyte)(((i >> 5) ^ i) & 3);
    cell(c, 0.0, 0.0, 0.0);
    glRasterPos2f(-0.5, -0.5);
    glPixelStorei(GL_UNPACK_ALIGNMENT, 1);
    glDrawPixels(32, 32, GL_STENCIL_INDEX, GL_UNSIGNED_BYTE, s);
    glEnable(GL_STENCIL_TEST);
    glStencilFunc(GL_EQUAL, 1, 3);
    glColor3f(1.0, 0.0, 1.0); zquad(-1, -1, 1, 1, 0);
    glStencilFunc(GL_EQUAL, 2, 3);
    glColor3f(0.0, 1.0, 1.0); zquad(-1, -1, 1, 1, 0);
    glDisable(GL_STENCIL_TEST);
    glReadPixels(cx + 16, cy + 16, 8, 1, GL_STENCIL_INDEX, GL_UNSIGNED_BYTE, back);
    for (i = 0; i < 8; i++) sayi(" %ld", back[i]);
    done("drawstencil");
}

static void t_drawdepth(int c)      /* glDrawPixels of depth (float), then a depth-tested quad */
{
    GLfloat d[32 * 32]; int x, y;
    for (y = 0; y < 32; y++) for (x = 0; x < 32; x++) d[y * 32 + x] = (x + y) / 62.0;
    cell(c, 0.0, 0.0, 0.0);
    glEnable(GL_DEPTH_TEST);
    glDepthFunc(GL_ALWAYS);
    glRasterPos2f(-0.5, -0.5);
    glDrawPixels(32, 32, GL_DEPTH_COMPONENT, GL_FLOAT, d);
    glDepthFunc(GL_LESS);
    glColor3f(0.0, 1.0, 0.0); zquad(-1, -1, 1, 1, 0.0);
    done("drawdepth");
}

static void t_pixelmap(int c)       /* glPixelMap with MAP_COLOR (u.hi 95: the HLE's since 2026-12-04) */
{
    GLfloat r[16], g[4] = { 1.0, 0.0, 1.0, 0.0 }; int i;
    for (i = 0; i < 16; i++) r[i] = (15 - i) / 15.0;
    pattern(32, 32);
    cell(c, 0.0, 0.0, 0.0);
    glPixelMapfv(GL_PIXEL_MAP_R_TO_R, 16, r);
    glPixelMapfv(GL_PIXEL_MAP_G_TO_G, 4, g);
    glPixelTransferi(GL_MAP_COLOR, GL_TRUE);
    glRasterPos2f(-1.0, -1.0);
    glDrawPixels(32, 32, GL_RGBA, GL_UNSIGNED_BYTE, img);
    glPixelTransferi(GL_MAP_COLOR, GL_FALSE);
    glRasterPos2f(0.0, 0.0);
    glDrawPixels(32, 32, GL_RGBA, GL_UNSIGNED_BYTE, img);
    {
        GLfloat got[16]; glGetPixelMapfv(GL_PIXEL_MAP_R_TO_R, got);
        for (i = 0; i < 16; i += 5) say(" %.9g", got[i]);
    }
    done("pixelmap");
}

static void t_drawushort(int c)     /* glDrawPixels of unsigned shorts and of swapped bytes */
{
    GLushort s[16 * 16 * 4]; int i;
    for (i = 0; i < 16 * 16 * 4; i++) s[i] = (GLushort)(i * 2027u);
    cell(c, 0.0, 0.0, 0.0);
    glRasterPos2f(-1.0, -1.0);
    glDrawPixels(16, 16, GL_RGBA, GL_UNSIGNED_SHORT, s);
    glPixelStorei(GL_UNPACK_SWAP_BYTES, GL_TRUE);
    glRasterPos2f(0.0, 0.0);
    glDrawPixels(16, 16, GL_RGBA, GL_UNSIGNED_SHORT, s);
    glPixelStorei(GL_UNPACK_SWAP_BYTES, GL_FALSE);
    glRasterPos2f(-1.0, 0.0);
    glDrawPixels(16, 16, GL_LUMINANCE_ALPHA, GL_UNSIGNED_SHORT, s);
    done("drawushort");
}

static void t_drawfloat(int c)      /* the float path with the transfer's scales and biases (2026-12-03) */
{
    static GLfloat f[16 * 16 * 3]; int i;
    for (i = 0; i < 16 * 16 * 3; i++) f[i] = (i % 37) / 36.0;
    cell(c, 0.0, 0.0, 0.0);
    glPixelTransferf(GL_RED_SCALE, 0.5); glPixelTransferf(GL_GREEN_BIAS, 0.25);
    glRasterPos2f(-1.0, -1.0);
    glDrawPixels(16, 16, GL_RGB, GL_FLOAT, f);
    glPixelZoom(1.5, 2.0);
    glRasterPos2f(0.0, -0.5);
    glDrawPixels(16, 16, GL_RGB, GL_FLOAT, f);
    glPixelZoom(1.0, 1.0);
    glPixelTransferf(GL_RED_SCALE, 1.0); glPixelTransferf(GL_GREEN_BIAS, 0.0);
    done("drawfloat");
}

static void t_readformats(int c)    /* glReadPixels in other formats, of a known cell (their CRCs) */
{
    static unsigned char buf[CW * CW * 4 * 4];
    static const struct { GLenum f, t; int bytes; const char *n; } rf[] = {
        { GL_RGB, GL_UNSIGNED_BYTE, 3, "rgb_ub" }, { GL_RGBA, GL_UNSIGNED_SHORT, 8, "rgba_us" },
        { GL_LUMINANCE, GL_FLOAT, 4, "lum_f" }, { GL_ALPHA, GL_UNSIGNED_BYTE, 1, "a_ub" },
        { GL_RED, GL_UNSIGNED_INT, 4, "r_ui" }, { GL_LUMINANCE_ALPHA, GL_UNSIGNED_BYTE, 2, "la_ub" },
        { GL_ABGR_EXT, GL_UNSIGNED_BYTE, 4, "abgr_ub" }, { GL_DEPTH_COMPONENT, GL_UNSIGNED_INT, 4, "depth_ui" },
        { GL_RGBA, GL_FLOAT, 16, "rgba_f" } };
    int i;
    cell(c, 0.1, 0.2, 0.3);
    glEnable(GL_DEPTH_TEST);
    tri(0.9);
    glPixelStorei(GL_PACK_ALIGNMENT, 1);
    for (i = 0; i < (int)(sizeof rf / sizeof rf[0]); i++) {
        if (rf[i].f == GL_ABGR_EXT && !ext("GL_EXT_abgr")) continue;
        memset(buf, 0, sizeof buf);
        glReadPixels(cx, cy, CW, CW, rf[i].f, rf[i].t, buf);
        sprintf(line + strlen(line), " %s=%08lx", rf[i].n, crc32(buf, CW * CW * rf[i].bytes));
    }
    done("readformats");
}

static void t_accum(int c)          /* the accumulation buffer (ge.u's weights; in 6.2 the HLE's since 2026-12-04) */
{
    if (!have_accum) { printf("S accum skipped: no accumulation buffer\n"); return; }
    cell(c, 0.0, 0.0, 0.0);
    glClearAccum(0.1, 0.2, 0.3, 0.0);
    glClear(GL_ACCUM_BUFFER_BIT);
    tri(0.9);
    glAccum(GL_ACCUM, 0.5);
    glClear(GL_COLOR_BUFFER_BIT);
    glRotatef(90.0, 0, 0, 1); tri(0.7);
    glAccum(GL_ACCUM, 0.5);
    glAccum(GL_MULT, 1.5);
    glAccum(GL_ADD, -0.05);
    glAccum(GL_RETURN, 1.0);
    done("accum");
}

static void t_texgen(int c)         /* glTexGen's eye planes (2026-12-03) and glGetTexGen */
{
    static GLubyte tex[8 * 8 * 3]; GLfloat sp[4] = { 2.0, 0.0, 0.0, 0.5 }, tp[4] = { 0.0, 3.0, 1.0, 0.0 }, got[4]; int i;
    for (i = 0; i < 64; i++) { tex[3 * i] = ((i ^ (i >> 3)) & 1) * 255; tex[3 * i + 1] = 128; tex[3 * i + 2] = (i & 7) * 32; }
    cell(c, 0.0, 0.0, 0.0);
    glPixelStorei(GL_UNPACK_ALIGNMENT, 1);
    glTexImage2D(GL_TEXTURE_2D, 0, 3, 8, 8, 0, GL_RGB, GL_UNSIGNED_BYTE, tex);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_NEAREST);
    glTexEnvi(GL_TEXTURE_ENV, GL_TEXTURE_ENV_MODE, GL_DECAL);
    glRotatef(20.0, 0, 0, 1);
    glTexGeni(GL_S, GL_TEXTURE_GEN_MODE, GL_EYE_LINEAR); glTexGenfv(GL_S, GL_EYE_PLANE, sp);
    glTexGeni(GL_T, GL_TEXTURE_GEN_MODE, GL_OBJECT_LINEAR); glTexGenfv(GL_T, GL_OBJECT_PLANE, tp);
    glLoadIdentity();
    glEnable(GL_TEXTURE_GEN_S); glEnable(GL_TEXTURE_GEN_T); glEnable(GL_TEXTURE_2D);
    tri(0.9);
    glDisable(GL_TEXTURE_2D); glDisable(GL_TEXTURE_GEN_S); glDisable(GL_TEXTURE_GEN_T);
    glGetTexGenfv(GL_S, GL_EYE_PLANE, got);
    for (i = 0; i < 4; i++) say(" %.9g", got[i]);
    done("texgen");
}

static void t_tex3d(int c)          /* EXT_texture3D (both pipes since 2026-12-04: docs/re-raster.md) */
{
    static GLubyte t[8 * 8 * 8 * 4]; int i;
    if (!ext("GL_EXT_texture3D")) { printf("S tex3d skipped: no GL_EXT_texture3D\n"); return; }
    for (i = 0; i < 8 * 8 * 8; i++) {
        t[4 * i] = (i & 7) * 36; t[4 * i + 1] = ((i >> 3) & 7) * 36; t[4 * i + 2] = (i >> 6) * 36; t[4 * i + 3] = 255;
    }
    cell(c, 0.0, 0.0, 0.0);
    glPixelStorei(GL_UNPACK_ALIGNMENT, 1);
    glTexImage3DEXT(GL_TEXTURE_3D_EXT, 0, GL_RGBA, 8, 8, 8, 0, GL_RGBA, GL_UNSIGNED_BYTE, t);
    glTexParameteri(GL_TEXTURE_3D_EXT, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_3D_EXT, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
    glTexEnvi(GL_TEXTURE_ENV, GL_TEXTURE_ENV_MODE, GL_REPLACE_EXT);
    glEnable(GL_TEXTURE_3D_EXT);
    glBegin(GL_QUADS);
    glTexCoord3f(0, 0, 0.1); glVertex2f(-1, -1); glTexCoord3f(1, 0, 0.5); glVertex2f(0, -1);
    glTexCoord3f(1, 1, 0.9); glVertex2f(0, 0); glTexCoord3f(0, 1, 0.5); glVertex2f(-1, 0);
    glTexCoord3f(0, 0, 0.9); glVertex2f(0, 0); glTexCoord3f(1, 0, 0.9); glVertex2f(1, 0);
    glTexCoord3f(1, 1, 0.0); glVertex2f(1, 1); glTexCoord3f(0, 1, 0.0); glVertex2f(0, 1);
    glEnd();
    glDisable(GL_TEXTURE_3D_EXT);
    done("tex3d");
}

static GLubyte chk[16 * 16 * 3];
static void checker(int n)
{
    int x, y;
    for (y = 0; y < n; y++) for (x = 0; x < n; x++) {
        GLubyte *p = chk + 3 * (y * n + x);
        int on = ((x >> 1) ^ (y >> 1)) & 1;
        p[0] = on ? 240 : 20; p[1] = (GLubyte)(x * 16); p[2] = on ? 30 : 220;
    }
}

static void texquad(void)
{
    glBegin(GL_QUADS);
    glTexCoord2f(0, 0); glVertex2f(-1, -1); glTexCoord2f(1, 0); glVertex2f(1, -1);
    glTexCoord2f(1, 1); glVertex2f(1, 1); glTexCoord2f(0, 1); glVertex2f(-1, 1);
    glEnd();
}

static void t_magfilter(int c, GLenum f, const char *e, const char *name)  /* filter4 (bicubic), sharpen, detail */
{
    if (e && !ext(e)) { printf("S %s skipped: no %s\n", name, e); return; }
    checker(16);
    cell(c, 0.0, 0.0, 0.0);
    glPixelStorei(GL_UNPACK_ALIGNMENT, 1);
    glTexImage2D(GL_TEXTURE_2D, 0, 3, 16, 16, 0, GL_RGB, GL_UNSIGNED_BYTE, chk);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, f);
    glTexEnvi(GL_TEXTURE_ENV, GL_TEXTURE_ENV_MODE, GL_DECAL);
    glEnable(GL_TEXTURE_2D);
    texquad();
    glDisable(GL_TEXTURE_2D);
    done(name);
}

static void t_texobj(int c)         /* texture objects with parameters changed between binds (2026-12-03) */
{
    GLuint t[2];
    if (!ext("GL_EXT_texture_object")) { printf("S texobj skipped: no GL_EXT_texture_object\n"); return; }
    checker(16);
    cell(c, 0.0, 0.0, 0.0);
    glGenTexturesEXT(2, t);
    glPixelStorei(GL_UNPACK_ALIGNMENT, 1);
    glBindTextureEXT(GL_TEXTURE_2D, t[0]);
    glTexImage2D(GL_TEXTURE_2D, 0, 3, 16, 16, 0, GL_RGB, GL_UNSIGNED_BYTE, chk);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_NEAREST);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
    glBindTextureEXT(GL_TEXTURE_2D, t[1]);
    glTexImage2D(GL_TEXTURE_2D, 0, 3, 8, 8, 0, GL_RGB, GL_UNSIGNED_BYTE, chk);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP);
    glEnable(GL_TEXTURE_2D);
    glTexEnvi(GL_TEXTURE_ENV, GL_TEXTURE_ENV_MODE, GL_MODULATE);
    glColor3f(1.0, 1.0, 0.5);
    glBindTextureEXT(GL_TEXTURE_2D, t[0]);
    glBegin(GL_TRIANGLES);
    glTexCoord2f(0, 0); glVertex2f(-1, -1); glTexCoord2f(2, 0); glVertex2f(0.9, -1); glTexCoord2f(0, 2); glVertex2f(-1, 0.9);
    glEnd();
    glBindTextureEXT(GL_TEXTURE_2D, t[1]);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP);
    glBegin(GL_TRIANGLES);
    glTexCoord2f(1.5, 1.5); glVertex2f(1, 1); glTexCoord2f(-0.5, 1.5); glVertex2f(-0.9, 1);
    glTexCoord2f(1.5, -0.5); glVertex2f(1, -0.9);
    glEnd();
    glDisable(GL_TEXTURE_2D);
    glBindTextureEXT(GL_TEXTURE_2D, 0);
    glDeleteTexturesEXT(2, t);
    done("texobj");
}

static void t_varray(int c)         /* EXT_vertex_array: glDrawArraysEXT, glArrayElementEXT (not carried out) */
{
    static GLfloat v[8 * 3], col[8 * 4]; int i;
    if (!ext("GL_EXT_vertex_array")) { printf("S varray skipped: no GL_EXT_vertex_array\n"); return; }
    for (i = 0; i < 8; i++) {
        v[3 * i] = -0.9 + 0.25 * i; v[3 * i + 1] = (i & 1) ? 0.6 : -0.6; v[3 * i + 2] = 0.0;
        col[4 * i] = i / 7.0; col[4 * i + 1] = 1.0 - i / 7.0; col[4 * i + 2] = (i & 2) ? 1.0 : 0.0; col[4 * i + 3] = 1.0;
    }
    cell(c, 0.0, 0.0, 0.0);
    glVertexPointerEXT(3, GL_FLOAT, 0, 8, v);
    glColorPointerEXT(4, GL_FLOAT, 0, 8, col);
    glEnable(GL_VERTEX_ARRAY_EXT); glEnable(GL_COLOR_ARRAY_EXT);
    glDrawArraysEXT(GL_TRIANGLE_STRIP, 0, 8);
    glTranslatef(0.0, 0.2, 0.0);
    glBegin(GL_LINE_LOOP);
    for (i = 7; i >= 0; i -= 2) glArrayElementEXT(i);
    glEnd();
    glDisable(GL_VERTEX_ARRAY_EXT); glDisable(GL_COLOR_ARRAY_EXT);
    done("varray");
}

static void t_feedback(int c, GLenum type, int lit, const char *name)   /* feedback buffers, printed whole */
{
    static GLfloat fb[2048]; GLubyte bm[8] = { 0xff, 0x81, 0x81, 0x81, 0x81, 0x81, 0x81, 0xff };
    GLint n, i;
    cell(c, 0.0, 0.0, 0.0);
    glFeedbackBuffer(2048, type, fb);
    glRenderMode(GL_FEEDBACK);
    if (lit) {
        GLfloat pos[4] = { 0.3, 0.5, 1.0, 0.0 };
        glEnable(GL_LIGHTING); glEnable(GL_LIGHT0); glLightfv(GL_LIGHT0, GL_POSITION, pos);
        glNormal3f(0.0, 0.0, 1.0);
    }
    glRotatef(15.0, 0.3, 0.2, 1.0);
    glBegin(GL_TRIANGLES);
    glColor3f(1, 0, 0); glTexCoord2f(0, 0); glVertex3f(-0.5, -0.5, 0.1);
    glColor3f(0, 1, 0); glTexCoord2f(1, 0); glVertex3f(0.5, -0.5, 0.2);
    glColor3f(0, 0, 1); glTexCoord2f(0.5, 1); glVertex3f(0.0, 1.5, 0.3);    /* clipped at the top */
    glEnd();
    glPassThrough(42.5);
    glBegin(GL_LINES); glVertex2f(-2.0, 0.0); glVertex2f(0.5, 0.25); glEnd();
    glBegin(GL_POINTS); glVertex2f(0.25, -0.25); glVertex2f(1.5, 0.0); glEnd();
    glRasterPos2f(-0.25, 0.25);
    glBitmap(8, 8, 0, 0, 3, 2, bm);
    glDrawPixels(2, 2, GL_RGBA, GL_UNSIGNED_BYTE, img);
    glCopyPixels(cx, cy, 2, 2, GL_COLOR);
    glDisable(GL_LIGHTING); glDisable(GL_LIGHT0);
    n = glRenderMode(GL_RENDER);
    sayi(" n=%ld", (long)n);
    for (i = 0; i < n && i < 400; i++) say(" %.9g", fb[i]);
    tri(0.5);                                       /* (something in the cell) */
    done(name);
}

static void t_select(int c)         /* selection: names, hits, z min and max as 32-bit words */
{
    static GLuint sb[256]; GLint n, i;
    cell(c, 0.0, 0.0, 0.0);
    glSelectBuffer(256, sb);
    glRenderMode(GL_SELECT);
    glInitNames();
    glPushName(1);
    glBegin(GL_TRIANGLES); glVertex3f(-0.5, -0.5, 0.2); glVertex3f(0.5, -0.5, -0.4); glVertex3f(0, 0.5, 0.9); glEnd();
    glLoadName(2);
    glBegin(GL_TRIANGLES); glVertex3f(1.5, 1.5, 0); glVertex3f(2.5, 1.5, 0); glVertex3f(2, 2.5, 0); glEnd();   /* missed */
    glPushName(0x12345678);
    glBegin(GL_LINES); glVertex3f(-2, 0, -0.9); glVertex3f(2, 0.1, 0.9); glEnd();
    glPopName();
    glLoadName(3);
    glBegin(GL_POINTS); glVertex3f(0.9, 0.9, 0.5); glVertex3f(1.1, 0.0, 0.0); glEnd();
    glRectf(0.5, 0.5, 2.0, 2.0);
    glPopName();
    glLoadName(9);                                  /* an empty stack: GL_INVALID_OPERATION */
    sayi(" e1=%04lx", (long)glGetError());
    glPopName();                                    /* GL_STACK_UNDERFLOW */
    sayi(" e2=%04lx", (long)glGetError());
    n = glRenderMode(GL_RENDER);
    sayi(" hits=%ld", (long)n);
    for (i = 0; i < 64; i++) sayi(" %08lx", (long)sb[i]);
    tri(0.4);
    done("select");
}

static void t_errors(int c)         /* errors as the GEs and libGLcore raise them */
{
    int i;
    cell(c, 0.0, 0.0, 0.0);
    glClear(0x00000001); sayi(" clear=%04lx", (long)glGetError());
    glEnable(0x1234); sayi(" enable=%04lx", (long)glGetError());
    glLineWidth(-1.0); sayi(" width=%04lx", (long)glGetError());
    glMatrixMode(GL_MODELVIEW);
    for (i = 0; i < 40; i++) glPushMatrix();
    sayi(" push=%04lx", (long)glGetError());
    for (i = 0; i < 45; i++) glPopMatrix();
    sayi(" pop=%04lx", (long)glGetError());
    glLoadIdentity();
    glBegin(GL_TRIANGLES); glClear(GL_COLOR_BUFFER_BIT); glEnd();
    sayi(" inbegin=%04lx", (long)glGetError());
    glTexImage2D(GL_TEXTURE_2D, 0, 3, 7, 8, 0, GL_RGB, GL_UNSIGNED_BYTE, chk);
    sayi(" npot=%04lx", (long)glGetError());
    glAccum(GL_RETURN, 1.0); sayi(" accum=%04lx", (long)glGetError());
    glDrawPixels(4, 4, GL_RGBA, 0x1234, img); sayi(" dptype=%04lx", (long)glGetError());
    glColor3f(0.5, 0.5, 0.5); glRectf(-0.5, -0.5, 0.5, 0.5);
    done("errors");
}

static void t_gets(int c)           /* answers: the raster position (the GEs'), matrices, a light's position */
{
    GLfloat v[16], lp[4] = { 1.0, 2.0, 3.0, 1.0 }; GLint iv[4]; GLboolean b; int i;
    cell(c, 0.0, 0.0, 0.0);
    glMatrixMode(GL_PROJECTION); glLoadIdentity(); glFrustum(-1, 1, -1, 1, 1, 5);
    glMatrixMode(GL_MODELVIEW); glLoadIdentity(); glTranslatef(0.1, -0.2, -2.5); glRotatef(30.0, 1, 1, 0);
    glColor4f(0.25, 0.5, 0.75, 1.0); glTexCoord4f(0.5, 0.25, 0.125, 2.0);
    glRasterPos3f(0.25, -0.5, 0.1);
    glGetFloatv(GL_CURRENT_RASTER_POSITION, v); for (i = 0; i < 4; i++) say(" rp=%.9g", v[i]);
    glGetBooleanv(GL_CURRENT_RASTER_POSITION_VALID, &b); sayi(" valid=%ld", (long)b);
    glGetFloatv(GL_CURRENT_RASTER_DISTANCE, v); say(" dist=%.9g", v[0]);
    glGetFloatv(GL_CURRENT_RASTER_COLOR, v); for (i = 0; i < 4; i++) say(" rc=%.9g", v[i]);
    glGetFloatv(GL_CURRENT_RASTER_TEXTURE_COORDS, v); for (i = 0; i < 4; i++) say(" rt=%.9g", v[i]);
    glRasterPos3f(5.0, 0.0, 0.0);
    glGetBooleanv(GL_CURRENT_RASTER_POSITION_VALID, &b); sayi(" valid2=%ld", (long)b);
    glGetFloatv(GL_MODELVIEW_MATRIX, v); for (i = 0; i < 16; i++) say(" m=%.9g", v[i]);
    glLightfv(GL_LIGHT1, GL_POSITION, lp);
    glGetLightfv(GL_LIGHT1, GL_POSITION, v); for (i = 0; i < 4; i++) say(" lp=%.9g", v[i]);
    glGetIntegerv(GL_VIEWPORT, iv); for (i = 0; i < 4; i++) sayi(" vp=%ld", (long)iv[i]);
    glGetIntegerv(GL_MAX_LIGHTS, iv); sayi(" lights=%ld", (long)iv[0]);
    glGetIntegerv(GL_MAX_CLIP_PLANES, iv); sayi(" planes=%ld", (long)iv[0]);
    glGetIntegerv(GL_MAX_TEXTURE_SIZE, iv); sayi(" texsize=%ld", (long)iv[0]);
    glGetIntegerv(GL_MAX_NAME_STACK_DEPTH, iv); sayi(" names=%ld", (long)iv[0]);
    glGetIntegerv(GL_MAX_MODELVIEW_STACK_DEPTH, iv); sayi(" mvstack=%ld", (long)iv[0]);
    glMatrixMode(GL_PROJECTION); glLoadIdentity(); glOrtho(-1, 1, -1, 1, -1, 1);
    glMatrixMode(GL_MODELVIEW); glLoadIdentity();
    tri(0.6);
    done("gets");
}

static void t_histogram(int c)      /* EXT_histogram (venice HLE counts on IRIX 6.2: 2026-12-08) */
{
    static GLuint h[32 * 4]; GLushort mm[8]; int i;
    if (!ext("GL_EXT_histogram")) { printf("S histogram skipped: no GL_EXT_histogram\n"); return; }
    pattern(32, 32);
    cell(c, 0.0, 0.0, 0.0);
    glHistogramEXT(GL_HISTOGRAM_EXT, 32, GL_RGBA, GL_FALSE);
    glMinmaxEXT(GL_MINMAX_EXT, GL_RGBA, GL_FALSE);
    glEnable(GL_HISTOGRAM_EXT); glEnable(GL_MINMAX_EXT);
    glRasterPos2f(-0.5, -0.5);
    glDrawPixels(32, 32, GL_RGBA, GL_UNSIGNED_BYTE, img);
    glDisable(GL_HISTOGRAM_EXT); glDisable(GL_MINMAX_EXT);
    memset(h, 0, sizeof h); memset(mm, 0, sizeof mm);
    glGetHistogramEXT(GL_HISTOGRAM_EXT, GL_TRUE, GL_RGBA, GL_UNSIGNED_INT, h);
    glGetMinmaxEXT(GL_MINMAX_EXT, GL_TRUE, GL_RGBA, GL_UNSIGNED_SHORT, mm);
    for (i = 0; i < 32 * 4; i += 4) sayi(" %ld", (long)(h[i] + 1000 * h[i + 1]));
    for (i = 0; i < 8; i++) sayi(" mm=%ld", (long)mm[i]);
    done("histogram");
}

static void t_pushpop(int c)        /* glPushAttrib / glPopAttrib (2026-12-02) */
{
    cell(c, 0.0, 0.0, 0.0);
    glColor3f(1, 0, 0);
    glPushAttrib(GL_CURRENT_BIT | GL_POLYGON_BIT | GL_LINE_BIT);
    glColor3f(0, 1, 0); glPolygonMode(GL_FRONT_AND_BACK, GL_LINE); glLineWidth(3.0);
    tri(0.8);
    glPopAttrib();
    glBegin(GL_TRIANGLES); glVertex2f(-0.3, -0.3); glVertex2f(0.3, -0.3); glVertex2f(0, 0.3); glEnd();
    done("pushpop");
}

static void t_lighti(int c)         /* the integer forms (2026-12-03): glLighti, glMateriali, glNormal3i */
{
    GLint amb[4] = { 0x10000000, 0x20000000, 0x40000000, 0x7fffffff }, pos[4] = { 1, 2, 3, 0 };
    cell(c, 0.0, 0.0, 0.0);
    glEnable(GL_LIGHTING); glEnable(GL_LIGHT0);
    glLightiv(GL_LIGHT0, GL_AMBIENT, amb);
    glLightiv(GL_LIGHT0, GL_POSITION, pos);
    glLighti(GL_LIGHT0, GL_SPOT_EXPONENT, 4);
    glMateriali(GL_FRONT, GL_SHININESS, 20);
    glLightModeli(GL_LIGHT_MODEL_TWO_SIDE, 1);
    glBegin(GL_TRIANGLES);
    glNormal3i(0, 0, 1); glVertex2f(-0.9, -0.9);
    glNormal3s(1, 0, 1); glVertex2f(0.9, -0.9);
    glNormal3b(0, 127, 64); glVertex2f(0.0, 0.9);
    glEnd();
    glDisable(GL_LIGHTING); glDisable(GL_LIGHT0);
    done("lighti");
}

static void t_bitmap(int c)         /* glBitmap's moves and its colour from the raster position */
{
    GLubyte bm[32]; int i;
    for (i = 0; i < 32; i++) bm[i] = (GLubyte)(0xa5 ^ (i * 17));
    cell(c, 0.0, 0.0, 0.0);
    glPixelStorei(GL_UNPACK_ALIGNMENT, 1);
    glColor3f(1.0, 1.0, 0.0);
    glRasterPos2f(-0.9, -0.9);
    for (i = 0; i < 6; i++) { glBitmap(16, 16, 2.0, 3.0, 9.5, 7.25, bm); if (i == 2) glColor3f(0, 1, 1); }
    glColor3f(1, 0, 1);
    glRasterPos2f(0.5, -0.5);
    glBitmap(16, 16, 0, 0, 0, 0, bm);
    done("bitmap");
}

static void t_polysmooth(int c, GLenum hint, const char *name)   /* POLYGON_SMOOTH under its hint */
{
    cell(c, 0.0, 0.0, 0.0);
    glEnable(GL_BLEND); glBlendFunc(GL_SRC_ALPHA_SATURATE, GL_ONE);
    glEnable(GL_POLYGON_SMOOTH); glHint(GL_POLYGON_SMOOTH_HINT, hint);
    glRotatef(13.0, 0, 0, 1); tri(0.7);
    glDisable(GL_POLYGON_SMOOTH); glDisable(GL_BLEND);
    done(name);
}

static void t_logicop(int c)        /* RGBA logic ops (EXT_blend_logic_op) over a gradient */
{
    if (!ext("GL_EXT_blend_logic_op")) { printf("S logicop skipped: no GL_EXT_blend_logic_op\n"); return; }
    cell(c, 0.0, 0.0, 0.0);
    tri(1.0);
    glEnable(GL_BLEND); glBlendEquationEXT(GL_LOGIC_OP); glLogicOp(GL_XOR);
    glColor3f(1.0, 1.0, 1.0); glRectf(-0.5, -0.9, 0.5, 0.9);
    glLogicOp(GL_AND_REVERSE); glColor3f(0.5, 0.25, 0.75); glRectf(-0.9, -0.2, 0.9, 0.2);
    glBlendEquationEXT(GL_FUNC_ADD_EXT); glDisable(GL_BLEND);
    done("logicop");
}

/* ---- a colour-index window's tests (opened after the RGBA ones) */
static Window ciwin;
static GLXContext cictx;

static void cidone(const char *name)
{
    static GLushort ib[CW * CW]; char errs[64]; int e, n = 0;
    glFinish();
    glPixelStorei(GL_PACK_ALIGNMENT, 1);
    glReadPixels(cx, cy, CW, CW, GL_COLOR_INDEX, GL_UNSIGNED_SHORT, ib);
    errs[0] = 0;
    while ((e = glGetError()) != GL_NO_ERROR && n < 6) sprintf(errs + strlen(errs), "%s%04x", n++ ? "," : "", e);
    printf("T %s crc=%08lx err=%s%s\n", name, crc32((unsigned char *)ib, sizeof ib), n ? errs : "0", line);
    fflush(stdout);
    line[0] = 0;
}

static void cicell(int c, int index)
{
    cx = (c % NCOL) * CW; cy = (c / NCOL) * CW;
    glViewport(cx, cy, CW, CW); glScissor(cx, cy, CW, CW); glEnable(GL_SCISSOR_TEST);
    glIndexMask(0xffff);
    glClearIndex(index); glClear(GL_COLOR_BUFFER_BIT | GL_DEPTH_BUFFER_BIT);
    glMatrixMode(GL_PROJECTION); glLoadIdentity(); glOrtho(-1, 1, -1, 1, -1, 1);
    glMatrixMode(GL_MODELVIEW); glLoadIdentity();
}

static void ci_tests(void)
{
    GLfloat ci[3] = { 32.0, 40.0, 63.0 }, pos[4] = { 0.5, 0.5, 1.0, 0.0 };
    cicell(0, 7);                                        /* glIndexMask (u.lo 82: not carried out) */
    glIndexi(0x35); glRectf(-0.9, -0.9, 0.9, 0.9);
    glIndexMask(0x0f0); glIndexi(0xfaa); glRectf(-0.5, -0.5, 0.5, 0.5);
    glIndexMask(0xffff);
    cidone("ci_indexmask");
    cicell(1, 0);                                        /* smooth and flat indexes */
    glShadeModel(GL_SMOOTH);
    glBegin(GL_TRIANGLES);
    glIndexi(16); glVertex2f(-0.9, -0.9); glIndexi(47); glVertex2f(0.9, -0.9); glIndexi(31); glVertex2f(0, 0.9);
    glEnd();
    cidone("ci_smooth");
    cicell(2, 0);                                        /* colour-index lighting (not carried out) */
    glEnable(GL_LIGHTING); glEnable(GL_LIGHT0); glLightfv(GL_LIGHT0, GL_POSITION, pos);
    glMaterialfv(GL_FRONT, GL_COLOR_INDEXES, ci);
    glBegin(GL_TRIANGLES);
    glNormal3f(0, 0, 1); glVertex2f(-0.9, -0.9); glNormal3f(0.7, 0, 0.7); glVertex2f(0.9, -0.9);
    glNormal3f(0, 0.7, 0.7); glVertex2f(0, 0.9);
    glEnd();
    glDisable(GL_LIGHTING); glDisable(GL_LIGHT0);
    cidone("ci_light");
    cicell(3, 3);                                        /* logic op on indexes */
    glEnable(GL_LOGIC_OP); glLogicOp(GL_XOR); glIndexi(0x3c); glRectf(-0.6, -0.9, 0.6, 0.9);
    glLogicOp(GL_COPY); glDisable(GL_LOGIC_OP);
    cidone("ci_logicop");
    cicell(4, 0);                                        /* glDrawPixels of indexes, shifted, offset, mapped */
    {
        static GLubyte ix[16 * 16]; GLfloat map[16]; int i;
        for (i = 0; i < 256; i++) ix[i] = (GLubyte)i;
        for (i = 0; i < 16; i++) map[i] = 40 + i;
        glPixelStorei(GL_UNPACK_ALIGNMENT, 1);
        glRasterPos2f(-1, -1); glDrawPixels(16, 16, GL_COLOR_INDEX, GL_UNSIGNED_BYTE, ix);
        glPixelTransferi(GL_INDEX_SHIFT, -2); glPixelTransferi(GL_INDEX_OFFSET, 8);
        glRasterPos2f(0, -1); glDrawPixels(16, 16, GL_COLOR_INDEX, GL_UNSIGNED_BYTE, ix);
        glPixelTransferi(GL_INDEX_SHIFT, 0); glPixelTransferi(GL_INDEX_OFFSET, 0);
        glPixelMapfv(GL_PIXEL_MAP_I_TO_I, 16, map); glPixelTransferi(GL_MAP_COLOR, GL_TRUE);
        glRasterPos2f(-1, 0); glDrawPixels(16, 16, GL_COLOR_INDEX, GL_UNSIGNED_BYTE, ix);
        glPixelTransferi(GL_MAP_COLOR, GL_FALSE);
    }
    cidone("ci_drawpixels");
    cicell(5, 0);                                        /* fog on indexes */
    glEnable(GL_FOG); glFogi(GL_FOG_MODE, GL_LINEAR);
    glFogf(GL_FOG_START, -1.0); glFogf(GL_FOG_END, 1.0); glFogf(GL_FOG_INDEX, 60.0);
    glIndexi(20);
    glBegin(GL_TRIANGLES); glVertex3f(-0.9, -0.9, 0.9); glVertex3f(0.9, -0.9, -0.9); glVertex3f(0, 0.9, 0.0); glEnd();
    glDisable(GL_FOG);
    cidone("ci_fog");
}

/* ======================================================================== the program */

struct test { const char *name; void (*f)(int); };
static void t_fog_fast(int c) { t_fog(c, GL_FASTEST, "fog_fastest"); }
static void t_fog_nice(int c) { t_fog(c, GL_NICEST, "fog_nicest"); }
static void t_filter4(int c) { t_magfilter(c, GL_FILTER4_SGIS, "GL_SGIS_texture_filter4", "filter4"); }
static void t_sharpen(int c) { t_magfilter(c, GL_LINEAR_SHARPEN_SGIS, "GL_SGIS_sharpen_texture", "sharpen"); }
static void t_detail(int c) { t_magfilter(c, GL_LINEAR_DETAIL_SGIS, "GL_SGIS_detail_texture", "detail"); }
static void t_fb2d(int c) { t_feedback(c, GL_2D, 0, "feedback_2d"); }
static void t_fb3dc(int c) { t_feedback(c, GL_3D_COLOR, 0, "feedback_3dc"); }
static void t_fb4dct(int c) { t_feedback(c, GL_4D_COLOR_TEXTURE, 0, "feedback_4dct"); }
static void t_fblit(int c) { t_feedback(c, GL_3D_COLOR, 1, "feedback_lit"); }
static void t_ps_fast(int c) { t_polysmooth(c, GL_FASTEST, "polysmooth_fastest"); }
static void t_ps_nice(int c) { t_polysmooth(c, GL_NICEST, "polysmooth_nicest"); }
static void t_smoke(int c) { cell(c, 0.0, 0.0, 0.0); tri(0.9); done("smoke"); }

static const struct test tests[] = {
    { "smoke", t_smoke }, { "clear_mask", t_clear_mask }, { "rect", t_rect }, { "edgeflag", t_edgeflag },
    { "poffset", t_poffset }, { "clipplane", t_clipplane }, { "stipple", t_stipple },
    { "linestipple", t_linestipple }, { "fog_fastest", t_fog_fast }, { "fog_nicest", t_fog_nice },
    { "eval1", t_eval1 }, { "eval2", t_eval2 }, { "copypixels", t_copypixels }, { "copydepth", t_copydepth },
    { "drawstencil", t_drawstencil }, { "drawdepth", t_drawdepth }, { "pixelmap", t_pixelmap },
    { "drawushort", t_drawushort }, { "drawfloat", t_drawfloat }, { "readformats", t_readformats },
    { "accum", t_accum }, { "texgen", t_texgen }, { "tex3d", t_tex3d }, { "filter4", t_filter4 },
    { "sharpen", t_sharpen }, { "detail", t_detail }, { "texobj", t_texobj }, { "varray", t_varray },
    { "feedback_2d", t_fb2d }, { "feedback_3dc", t_fb3dc }, { "feedback_4dct", t_fb4dct },
    { "feedback_lit", t_fblit }, { "select", t_select }, { "errors", t_errors }, { "gets", t_gets },
    { "histogram", t_histogram }, { "pushpop", t_pushpop }, { "lighti", t_lighti }, { "bitmap", t_bitmap },
    { "polysmooth_fastest", t_ps_fast }, { "polysmooth_nicest", t_ps_nice }, { "logicop", t_logicop },
};
#define NTESTS ((int)(sizeof tests / sizeof tests[0]))

static Bool mapped(Display *d, XEvent *e, char *w) { return e->type == MapNotify && e->xmap.window == (Window)w; }

/* alloc: AllocNone for the RGBA window; AllocAll for the colour-index one, whose ramp is stored
 * with XStoreColor (on a colormap of no allocated cells StoreColors is a BadAccess error: gt3,
 * 2026-12-03, ogl exited there after its RGBA tests) */
static Window openwin(XVisualInfo *v, int x, int alloc)
{
    XSetWindowAttributes swa; XEvent ev; Window w;
    swa.colormap = XCreateColormap(dpy, RootWindow(dpy, v->screen), v->visual, alloc);
    swa.border_pixel = 0; swa.override_redirect = True; swa.event_mask = StructureNotifyMask;
    w = XCreateWindow(dpy, RootWindow(dpy, v->screen), x, 0, WW, WH, 0, v->depth, InputOutput, v->visual,
                      CWColormap | CWBorderPixel | CWOverrideRedirect | CWEventMask, &swa);
    XMapWindow(dpy, w);
    XIfEvent(dpy, &ev, mapped, (char *)w);
    return w;
}

static XVisualInfo *pick(int rgba)
{
    static int full[] = { GLX_RGBA, GLX_RED_SIZE, 1, GLX_GREEN_SIZE, 1, GLX_BLUE_SIZE, 1, GLX_ALPHA_SIZE, 1,
                          GLX_DEPTH_SIZE, 1, GLX_STENCIL_SIZE, 1, GLX_ACCUM_RED_SIZE, 1, None };
    static int nostencil[] = { GLX_RGBA, GLX_RED_SIZE, 1, GLX_GREEN_SIZE, 1, GLX_BLUE_SIZE, 1, GLX_ALPHA_SIZE, 1,
                               GLX_DEPTH_SIZE, 1, GLX_ACCUM_RED_SIZE, 1, None };
    static int plain[] = { GLX_RGBA, GLX_RED_SIZE, 1, GLX_GREEN_SIZE, 1, GLX_BLUE_SIZE, 1, GLX_DEPTH_SIZE, 1, None };
    static int ci[] = { GLX_BUFFER_SIZE, 8, GLX_DEPTH_SIZE, 1, None };
    XVisualInfo *v;
    int s = DefaultScreen(dpy);
    if (!rgba) return glXChooseVisual(dpy, s, ci);
    if ((v = glXChooseVisual(dpy, s, full)) != 0) return v;
    if ((v = glXChooseVisual(dpy, s, nostencil)) != 0) return v;
    return glXChooseVisual(dpy, s, plain);
}

int main(int argc, char **argv)
{
    int i, k, n = 0, want[NTESTS], any = 0, ci = 0, val;
    for (i = 0; i < NTESTS; i++) want[i] = 0;
    for (k = 1; k < argc; k++) {
        if (!strcmp(argv[k], "-l")) {
            for (i = 0; i < NTESTS; i++) printf("%s\n", tests[i].name);
            printf("ci (the colour-index window's six)\n");
            return 0;
        }
        if (!strcmp(argv[k], "ci")) { ci = any = 1; continue; }
        for (i = 0; i < NTESTS; i++) if (!strcmp(argv[k], tests[i].name)) want[i] = any = 1;
    }
    if (!any) ci = 1;
    crcinit();
    if (!(dpy = XOpenDisplay(0))) { printf("E no display\n"); return 1; }
    if (!(vis = pick(1))) { printf("E no RGBA visual\n"); return 1; }
    win = openwin(vis, 0, AllocNone);
    ctx = glXCreateContext(dpy, vis, 0, GL_TRUE);
    glXMakeCurrent(dpy, win, ctx);
    glXGetConfig(dpy, vis, GLX_STENCIL_SIZE, &val); have_stencil = val > 0;
    glXGetConfig(dpy, vis, GLX_ACCUM_RED_SIZE, &val); have_accum = val > 0;
    glXGetConfig(dpy, vis, GLX_ALPHA_SIZE, &val); have_alpha = val > 0;
    printf("I version %s\nI renderer %s\nI vendor %s\nI extensions %s\n", (char *)glGetString(GL_VERSION),
           (char *)glGetString(GL_RENDERER), (char *)glGetString(GL_VENDOR), (char *)glGetString(GL_EXTENSIONS));
    printf("I visual 0x%lx depth %d direct %d stencil %d accum %d alpha %d\n", (long)vis->visualid, vis->depth,
           (int)glXIsDirect(dpy, ctx), have_stencil, have_accum, have_alpha);
    exts = (const char *)glGetString(GL_EXTENSIONS);
    if (!exts) exts = "";
    glDrawBuffer(GL_FRONT);
    glReadBuffer(GL_FRONT);
    glClearColor(0.0, 0.0, 0.0, 1.0);
    glDisable(GL_SCISSOR_TEST);
    glClear(GL_COLOR_BUFFER_BIT);
    glPushAttrib(GL_ALL_ATTRIB_BITS);
    for (i = 0; i < NTESTS; i++) if (!any || want[i]) tests[i].f(n++);
    if (ci) {                                       /* the colour-index window */
        XVisualInfo *cv = pick(0);
        if (!cv) printf("S ci skipped: no colour-index visual\n");
        else {
            XColor col; XWindowAttributes wa; int j;
            ciwin = openwin(cv, WW + 8, AllocAll);
            XGetWindowAttributes(dpy, ciwin, &wa);
            for (j = 0; j < 64 && j < cv->colormap_size; j++) {     /* a ramp, so the cells show */
                col.pixel = j; col.flags = DoRed | DoGreen | DoBlue;
                col.red = (j * 4) << 8; col.green = ((63 - j) * 4) << 8; col.blue = ((j * 37) & 255) << 8;
                XStoreColor(dpy, wa.colormap, &col);
            }
            cictx = glXCreateContext(dpy, cv, 0, GL_TRUE);
            glXMakeCurrent(dpy, ciwin, cictx);
            printf("I ci visual 0x%lx depth %d colormap %d\n", (long)cv->visualid, cv->depth, cv->colormap_size);
            glDrawBuffer(GL_FRONT); glReadBuffer(GL_FRONT);
            ci_tests();
        }
    }
    printf("I done\n");                             /* (no glFinish here: one a test, check.py's cuts) */
    fflush(stdout);
    if (getenv("GLTEST_HOLD")) sleep(atoi(getenv("GLTEST_HOLD")));    /* the windows kept up for a shot */
    return 0;
}
