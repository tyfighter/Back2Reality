/*
 * texmem.c: the RealityEngine's texture memory as a program sees it (docs/re-tests.md, 2026-12-12: an
 * RM5's 16 MB against an RM4's 4 MB, docs/re-raster.md "Texture memory and the RM type").  For IRIX 5.3
 * and 6.2: built as texmem (OpenGL 1.0 with GL_EXT_texture_object and GL_EXT_texture) and, with -DIGL,
 * as texmemi (IRIS GL), by tools/gltest/build.sh.
 *
 *   texmem [N]      N textures (default 40, at most 64) of 256 x 256 texels, 8 bits each of R, G, B and
 *   texmemi [N]     A (OpenGL's GL_RGBA8_EXT, IRIS GL's 4 components): RGBA_8 on the RealityEngine, 32
 *                   bits a texel (docs/re-raster.md "Texel kinds"), so 256 KB each and 10 MB the 40:
 *                   two and a half times an RM4's texture memory, under two thirds of an RM5's
 *
 * One 256 x 256 window at the screen's top left; texture k's texel (s, t) is R = s + 7k, G = t + 13k,
 * B = s ^ t ^ 29k, A = 255 (mod 256), so a texture drawn from the wrong place or another texture's
 * shows.  Each texture is made, then drawn over the whole window texel for pixel (point sampled,
 * decal) and read back:
 *
 *   T first K bad=B crc=C     after texture K's first draw: B pixels more than one step away from its
 *                             texels in R, G or B; C the CRC-32 of what was read (as ogl's)
 *   I resident R of N         (OpenGL) glAreTexturesResidentEXT after every texture was drawn once
 *   I pass P ms=M             three passes of every texture drawn in turn, each ended by a finish: what
 *                             paging costs, where they don't all fit
 *   T again K bad=B crc=C     each texture drawn and read back once more after the passes
 *   I ties dx=X dy=Y good=G   (IRIS GL) texture 0 drawn once more under subpixel(FALSE), IRIS GL's
 *                             default, which puts the polygon's corners (-0.5 and S - 0.5) on ties:
 *                             the shift (X, Y) that best maps pixel (i, j) to texel (i + X, j + Y),
 *                             G of the (S - 2)^2 inner pixels within one step.  texmemi draws its T
 *                             lines under subpixel(TRUE), where pixel (i, j) is texel (i, j)
 *   I done
 *
 * "S texmem skipped: why" when the machine lacks what it needs.  Nothing here knows the machine: an
 * RM5's run and an RM4's give the same T lines, only the residency and the times differ.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <sys/time.h>
#ifdef IGL
#include <gl/gl.h>
#else
#include <X11/Xlib.h>
#include <GL/gl.h>
#include <GL/glx.h>
#endif

#define S 256                       /* a texture's side, and the window's */
#define NMAX 64

static int n = 40;

/* ---- CRC-32 (IEEE), as zlib's (and ogl.c's) */
static unsigned long crctab[256];
static void crcinit(void)
{
    unsigned long c; int i, k;
    for (i = 0; i < 256; i++) {
        for (c = i, k = 0; k < 8; k++) c = c & 1 ? 0xedb88320UL ^ (c >> 1) : c >> 1;
        crctab[i] = c;
    }
}
static unsigned long crc32(const unsigned char *p, int len)
{
    unsigned long c = 0xffffffffUL;
    while (len--) c = crctab[(c ^ *p++) & 0xff] ^ (c >> 8);
    return c ^ 0xffffffffUL;
}

static int texel(int k, int s, int t, int c)   /* texture k's texel (s, t), component c: 0 R .. 3 A */
{
    switch (c) {
    case 0: return (s + 7 * k) & 255;
    case 1: return (t + 13 * k) & 255;
    case 2: return (s ^ t ^ (29 * k)) & 255;
    }
    return 255;
}

static int far(int a, int b) { return a - b > 1 || b - a > 1; }

static double now(void)
{
    struct timeval tv;
    gettimeofday(&tv, 0);
    return tv.tv_sec * 1000.0 + tv.tv_usec / 1000.0;
}

#ifdef IGL
/* ======================================================================== IRIS GL */
static unsigned long img[S * S];    /* ABGR words, R the low byte (texdef2d's and lrectread's) */
static unsigned long gotw[S * S];   /* (lrectread's words: an array of its own, aligned) */
static float tprops[] = { TX_MINFILTER, TX_POINT, TX_MAGFILTER, TX_POINT, TX_WRAP, TX_CLAMP, TX_NULL };
static float tvprops[] = { TV_DECAL, TV_NULL };

static void make(int k)
{
    int s, t;
    for (t = 0; t < S; t++) for (s = 0; s < S; s++)
        img[t * S + s] = 0xff000000UL | (unsigned long)texel(k, s, t, 2) << 16 |
                         (unsigned long)texel(k, s, t, 1) << 8 | (unsigned long)texel(k, s, t, 0);
    texdef2d(k + 1, 4, S, S, img, 0, tprops);
}

static void drawtex(int k)             /* pixel (i, j)'s centre is (i, j): ortho2(-0.5, S - 0.5, ...) */
{
    float v[2];
    texbind(TX_TEXTURE_0, k + 1);
    bgnpolygon();
    v[0] = 0.0; v[1] = 0.0; t2f(v); v[0] = -0.5; v[1] = -0.5; v2f(v);
    v[0] = 1.0; v[1] = 0.0; t2f(v); v[0] = S - 0.5; v[1] = -0.5; v2f(v);
    v[0] = 1.0; v[1] = 1.0; t2f(v); v[0] = S - 0.5; v[1] = S - 0.5; v2f(v);
    v[0] = 0.0; v[1] = 1.0; t2f(v); v[0] = -0.5; v[1] = S - 0.5; v2f(v);
    endpolygon();
}

static void fin(void) { finish(); }

static int off(unsigned long w, int k, int s, int t)  /* pixel word w far from texture k's texel (s, t) */
{
    return far((int)(w & 255), texel(k, s, t, 0)) || far((int)(w >> 8 & 255), texel(k, s, t, 1)) ||
           far((int)(w >> 16 & 255), texel(k, s, t, 2));
}

static int readback(int k, unsigned long *crc)     /* the window read: its pixels far from texture k's */
{
    int s, t, bad = 0;
    finish();
    lrectread(0, 0, S - 1, S - 1, gotw);
    *crc = crc32((unsigned char *)gotw, S * S * 4);
    for (t = 0; t < S; t++) for (s = 0; s < S; s++) bad += off(gotw[t * S + s], k, s, t);
    return bad;
}

static void ties(void)
{
    int dx, dy, s, t, good, best = -1, bx = 0, by = 0;
    subpixel(FALSE);
    cpack(0xff000000); clear();
    drawtex(0);
    finish();
    lrectread(0, 0, S - 1, S - 1, gotw);
    for (dy = -1; dy <= 1; dy++) for (dx = -1; dx <= 1; dx++) {
        good = 0;
        for (t = 1; t < S - 1; t++) for (s = 1; s < S - 1; s++) good += !off(gotw[t * S + s], 0, s + dx, t + dy);
        if (good > best) { best = good; bx = dx; by = dy; }
    }
    printf("I ties dx=%d dy=%d good=%d of %d\n", bx, by, best, (S - 2) * (S - 2));
    subpixel(TRUE);
}

static int setup(void)
{
    long ymax; char ver[16];
    if (!getgdesc(GD_TEXTURE)) { printf("S texmem skipped: no textures (getgdesc GD_TEXTURE 0)\n"); return 0; }
    foreground();
    ymax = getgdesc(GD_YPMAX);
    noborder();
    prefposition(0, S - 1, ymax - S, ymax - 1);
    winopen("texmemi");
    RGBmode(); singlebuffer(); gconfig();
    subpixel(TRUE);                 /* (the polygon's corners are on .5: see "I ties") */
    memset(ver, 0, sizeof ver); gversion(ver);
    printf("I gversion %s\n", ver);
    mmode(MVIEWING);
    viewport(0, S - 1, 0, S - 1);
    ortho2(-0.5, S - 0.5, -0.5, S - 0.5);
    cpack(0xff000000); clear();
    tevdef(1, 0, tvprops); tevbind(TV_ENV0, 1);
    return 1;
}

static void resident(void) { }
#define TIES() ties()

#else
/* ======================================================================== OpenGL */
static Display *dpy;
static Window win;
static GLXContext ctx;
static unsigned char img[S * S * 4];   /* R, G, B, A bytes */
static unsigned char got[S * S * 4];
static GLuint names[NMAX];

static Bool mapped(Display *d, XEvent *e, char *w) { return e->type == MapNotify && e->xmap.window == (Window)w; }

static int ext(const char *exts, const char *name)
{
    const char *p = exts; int len = strlen(name);
    while ((p = strstr(p, name)) != 0) {
        if ((p == exts || p[-1] == ' ') && (p[len] == ' ' || p[len] == 0)) return 1;
        p += len;
    }
    return 0;
}

static void make(int k)
{
    int s, t, c; unsigned char *p = img;
    for (t = 0; t < S; t++) for (s = 0; s < S; s++) for (c = 0; c < 4; c++) *p++ = (unsigned char)texel(k, s, t, c);
    glBindTextureEXT(GL_TEXTURE_2D, names[k]);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_NEAREST);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP);
    glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8_EXT, S, S, 0, GL_RGBA, GL_UNSIGNED_BYTE, img);
}

static void drawtex(int k)             /* glOrtho(0, S, 0, S): pixel i's centre i + 0.5, texel i */
{
    glBindTextureEXT(GL_TEXTURE_2D, names[k]);
    glBegin(GL_QUADS);
    glTexCoord2f(0.0, 0.0); glVertex2f(0.0, 0.0);
    glTexCoord2f(1.0, 0.0); glVertex2f(S, 0.0);
    glTexCoord2f(1.0, 1.0); glVertex2f(S, S);
    glTexCoord2f(0.0, 1.0); glVertex2f(0.0, S);
    glEnd();
}

static void fin(void) { glFinish(); }

static int readback(int k, unsigned long *crc)     /* the window read: its pixels far from texture k's */
{
    int s, t, bad = 0; unsigned char *p = got;
    glFinish();
    glReadPixels(0, 0, S, S, GL_RGBA, GL_UNSIGNED_BYTE, got);
    *crc = crc32(got, S * S * 4);
    for (t = 0; t < S; t++) for (s = 0; s < S; s++, p += 4)
        if (far(p[0], texel(k, s, t, 0)) || far(p[1], texel(k, s, t, 1)) || far(p[2], texel(k, s, t, 2))) bad++;
    return bad;
}

static int setup(void)
{
    static int attrs[] = { GLX_RGBA, GLX_RED_SIZE, 1, GLX_GREEN_SIZE, 1, GLX_BLUE_SIZE, 1, None };
    XSetWindowAttributes swa; XEvent ev; XVisualInfo *v; const char *exts;
    if (!(dpy = XOpenDisplay(0))) { printf("E no display\n"); return 0; }
    if (!(v = glXChooseVisual(dpy, DefaultScreen(dpy), attrs))) { printf("E no RGBA visual\n"); return 0; }
    swa.colormap = XCreateColormap(dpy, RootWindow(dpy, v->screen), v->visual, AllocNone);
    swa.border_pixel = 0; swa.override_redirect = True; swa.event_mask = StructureNotifyMask;
    win = XCreateWindow(dpy, RootWindow(dpy, v->screen), 0, 0, S, S, 0, v->depth, InputOutput, v->visual,
                        CWColormap | CWBorderPixel | CWOverrideRedirect | CWEventMask, &swa);
    XMapWindow(dpy, win);
    XIfEvent(dpy, &ev, mapped, (char *)win);
    ctx = glXCreateContext(dpy, v, 0, GL_TRUE);
    glXMakeCurrent(dpy, win, ctx);
    exts = (const char *)glGetString(GL_EXTENSIONS);
    printf("I version %s\nI renderer %s\n", (char *)glGetString(GL_VERSION), (char *)glGetString(GL_RENDERER));
    if (!exts || !ext(exts, "GL_EXT_texture_object") || !ext(exts, "GL_EXT_texture")) {
        printf("S texmem skipped: no GL_EXT_texture_object or GL_EXT_texture\n"); return 0;
    }
    glDrawBuffer(GL_FRONT); glReadBuffer(GL_FRONT);
    glDisable(GL_DITHER);
    glPixelStorei(GL_UNPACK_ALIGNMENT, 1); glPixelStorei(GL_PACK_ALIGNMENT, 1);
    glViewport(0, 0, S, S);
    glMatrixMode(GL_PROJECTION); glLoadIdentity(); glOrtho(0.0, S, 0.0, S, -1.0, 1.0);
    glMatrixMode(GL_MODELVIEW); glLoadIdentity();
    glClearColor(0.0, 0.0, 0.0, 1.0); glClear(GL_COLOR_BUFFER_BIT);
    glTexEnvi(GL_TEXTURE_ENV, GL_TEXTURE_ENV_MODE, GL_DECAL);
    glEnable(GL_TEXTURE_2D);
    glGenTexturesEXT(n, names);
    return 1;
}

#define TIES()
static void resident(void)
{
    GLboolean r[NMAX]; int k, in = 0;
    for (k = 0; k < n; k++) r[k] = GL_FALSE;
    if (glAreTexturesResidentEXT(n, names, r)) in = n;
    else for (k = 0; k < n; k++) if (r[k]) in++;
    printf("I resident %d of %d\n", in, n);
}
#endif

int main(int argc, char **argv)
{
    int k, p, bad; unsigned long crc; double t0;
    if (argc > 1) n = atoi(argv[1]);
    if (n < 1) n = 1;
    if (n > NMAX) n = NMAX;
    crcinit();
    printf("I textures %d of %d x %d, %d KB each\n", n, S, S, S * S * 4 / 1024);
    if (!setup()) { printf("I done\n"); return 0; }
    fflush(stdout);
    for (k = 0; k < n; k++) {
        make(k); drawtex(k);
        bad = readback(k, &crc);
        printf("T first %d bad=%d crc=%08lx\n", k, bad, crc);
        fflush(stdout);
    }
#ifndef IGL
    { GLenum e; while ((e = glGetError()) != GL_NO_ERROR) printf("I error 0x%04x\n", (int)e); }
#endif
    resident();
    for (p = 0; p < 3; p++) {
        t0 = now();
        for (k = 0; k < n; k++) drawtex(k);
        fin();
        printf("I pass %d ms=%.0f\n", p, now() - t0);
        fflush(stdout);
    }
    for (k = 0; k < n; k++) {
        drawtex(k);
        bad = readback(k, &crc);
        printf("T again %d bad=%d crc=%08lx\n", k, bad, crc);
    }
#ifndef IGL
    { GLenum e; while ((e = glGetError()) != GL_NO_ERROR) printf("I error 0x%04x\n", (int)e); }
#endif
    TIES();
    printf("I done\n");
    fflush(stdout);
    if (getenv("GLTEST_HOLD")) sleep(atoi(getenv("GLTEST_HOLD")));    /* the window kept up for a shot */
    return 0;
}
