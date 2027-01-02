/* tools/gltest/pbuf.c: pixel buffers (GLX_SGIX_pbuffer) of every kind that X offers them in: RGBA and
 * color index, with one color buffer or two, with depth, stencil and accumulation buffer or without.
 *
 *     pbuf [SECONDS [KINDS]]
 *
 * SECONDS is how long the windows stay at the end, 3 unless given.  KINDS says which kinds of the table
 * below it makes, a digit each, 1234678 unless given.  They are all alive at once, each pixel buffer in
 * words of its own of the RealityEngine's pixels, and with four raster managers a pixel has 64: 5 and 9
 * don't fit beside the others.
 *
 * Each kind gets a window of its visual, a row of 9 tiles of 96 x 72 pixels, and a pixel buffer of one
 * tile.  The same two scenes are drawn into the window and into the pixel buffer, and then the pixel
 * buffer is copied into the window:
 *
 *     0  scene 0, drawn into the window        5  3 once more, after the same swap
 *     1  scene 1, drawn into the window        6  a texture of 64 x 64, loaded from the pixel buffer
 *     2  the pixel buffer's back buffer        7  tile 1, copied into the pixel buffer and back
 *     3  its front buffer                      8  a texture as in 6, from 32 pixels farther right,
 *     4  2 once more, after the two were          loaded while the window is drawn into
 *        swapped
 *
 * Scene 0 went into the back buffer and scene 1 into the front buffer, or scene 0 into the only one.  So
 * 2 and 5 have to be tile 0's pixels, and 3, 4 and 7 tile 1's.  The program reads them back and says
 * so, a line a kind; without a display a replayed recording shows it.  Tile 8 is black on a
 * RealityEngine with SGI's microcode of IRIX 6.5.22 (docs/re-raster.md "Pixel buffers").  The windows
 * lie in the screen's top left corner, where the pixel buffers are too, in other words of the same
 * pixels.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <X11/Xlib.h>
#include <X11/Xutil.h>
#include <GL/gl.h>
#include <GL/glx.h>

/* OpenGL 1.1's, which IRIX 6.2's library lacks: build.sh links with -ignore_unresolved, and it's called
 * only where the version says that it's there */
extern void glCopyTexImage2D(GLenum, GLint, GLenum, GLint, GLint, GLsizei, GLsizei, GLint);

#define TW 96
#define TH 72
#define STEP (TW + 4)
#define TILES 9

typedef struct {
    const char *name;
    int rgba, dbl, depth, accum, bits;              /* what it has to have, and its color's bits */
    GLXFBConfigSGIX config;
    GLXPbufferSGIX pbuf;
    Window win;
    GLXContext ctx;
} kind_t;

static kind_t kinds[] = {
    { "rgba",                        1, 0, 0,  0, 12 },
    { "rgba depth",                  1, 0, 1,  0, 12 },
    { "rgba double",                 1, 1, 0,  0, 12 },
    { "rgba double depth",           1, 1, 1,  0, 12 },
    { "rgba double depth accum",     1, 1, 1, 12, 12 },
    { "index",                       0, 0, 0,  0, 12 },
    { "index double depth",          0, 1, 1,  0, 12 },
    { "index 8 depth",               0, 0, 1,  0,  8 },
    { "rgba depth accum 24",         1, 0, 1, 24, 12 }
};
#define KINDS ((int)(sizeof kinds / sizeof kinds[0]))

static Display *dpy;
static int scr, x_errors;
static GLfloat image[24][32][4];
static GLushort image_ci[24][32];
static GLuint tile[2][TH][TW];
static GLfloat white[4] = { 1, 1, 1, 1 };

static int x_error(Display *d, XErrorEvent *e)
{
    char s[80];
    XGetErrorText(d, e->error_code, s, sizeof s);
    printf("X: request %d.%d: %s\n", e->request_code, e->minor_code, s);
    x_errors++;
    return 0;
}

static int get(GLXFBConfigSGIX c, int what)
{
    int v = 0;
    glXGetFBConfigAttribSGIX(dpy, c, what, &v);
    return v;
}

/* the first configuration that has what the kind asks for and nothing more, for windows and pixel buffers */
static int find(kind_t *k)
{
    int attribs[5], n = 0, i;
    GLXFBConfigSGIX *c;
    attribs[0] = GLX_DRAWABLE_TYPE_SGIX;
    attribs[1] = GLX_WINDOW_BIT_SGIX | GLX_PBUFFER_BIT_SGIX;
    attribs[2] = GLX_RENDER_TYPE_SGIX;
    attribs[3] = k->rgba ? GLX_RGBA_BIT_SGIX : GLX_COLOR_INDEX_BIT_SGIX;
    attribs[4] = None;
    c = glXChooseFBConfigSGIX(dpy, scr, attribs, &n);
    for (i = 0; c && i < n; i++) {
        if (get(c[i], GLX_DOUBLEBUFFER) != k->dbl || get(c[i], GLX_STEREO) || get(c[i], GLX_LEVEL)) continue;
        if (!get(c[i], GLX_DEPTH_SIZE) != !k->depth || get(c[i], GLX_ACCUM_RED_SIZE) != k->accum) continue;
        if (get(c[i], k->rgba ? GLX_RED_SIZE : GLX_BUFFER_SIZE) != k->bits) continue;
        k->config = c[i];
        return 1;
    }
    return 0;
}

static void color(int rgba, int i)
{
    static GLfloat c[8][4] = { { 0.1F, 0.1F, 0.4F, 1 }, { 0.4F, 0.1F, 0.1F, 1 }, { 1, 0.8F, 0, 1 }, { 0, 0.9F, 0.5F, 1 },
                               { 0.9F, 0.9F, 0.9F, 0.5F }, { 0.3F, 0.5F, 1, 1 }, { 1, 0.3F, 0.8F, 0.25F }, { 0, 0, 0, 0 } };
    if (rgba) glColor4fv(c[i]);
    else glIndexi(20 + 25 * i);
}

static void clear(int rgba, int i, GLbitfield also)
{
    static GLfloat c[2][4] = { { 0.1F, 0.1F, 0.4F, 1 }, { 0.4F, 0.1F, 0.1F, 0.5F } };
    if (rgba) glClearColor(c[i][0], c[i][1], c[i][2], c[i][3]);
    else glClearIndex((GLfloat)(20 + 25 * i));
    glClear(GL_COLOR_BUFFER_BIT | also);
}

/* what the scenes draw in: the tile at x, in pixels */
static void place(int x)
{
    glViewport(x, 0, TW, TH);
    glScissor(x, 0, TW, TH);
    glEnable(GL_SCISSOR_TEST);
    glMatrixMode(GL_PROJECTION);
    glLoadIdentity();
    glOrtho(0, TW, 0, TH, -1, 1);
    glMatrixMode(GL_MODELVIEW);
    glLoadIdentity();
}

/* two triangles that cut each other, a diamond of stencil bits, something see-through, accumulated */
static void scene0(kind_t *k, int x)
{
    place(x);
    glClearDepth(1);
    glClearStencil(0);
    clear(k->rgba, 0, k->depth ? GL_DEPTH_BUFFER_BIT | GL_STENCIL_BUFFER_BIT : 0);
    if (k->depth) glEnable(GL_DEPTH_TEST);
    glBegin(GL_TRIANGLES);
    color(k->rgba, 2); glVertex3f(5, 5, 0.9F); glVertex3f(90, 20, -0.9F);
    color(k->rgba, 5); glVertex3f(30, 66, 0);
    color(k->rgba, 3); glVertex3f(8, 40, -0.9F); glVertex3f(88, 8, 0.9F);
    color(k->rgba, 2); glVertex3f(80, 68, 0);
    glEnd();
    glDisable(GL_DEPTH_TEST);
    if (k->depth) {
        glEnable(GL_STENCIL_TEST);
        glStencilFunc(GL_ALWAYS, 1, 1);
        glStencilOp(GL_KEEP, GL_KEEP, GL_REPLACE);
        glColorMask(GL_FALSE, GL_FALSE, GL_FALSE, GL_FALSE);
        glIndexMask(0);
        glBegin(GL_POLYGON);
        glVertex2i(70, 10); glVertex2i(88, 30); glVertex2i(70, 50); glVertex2i(52, 30);
        glEnd();
        glColorMask(GL_TRUE, GL_TRUE, GL_TRUE, GL_TRUE);
        glIndexMask(0xfff);
        glStencilFunc(GL_EQUAL, 1, 1);
        glStencilOp(GL_KEEP, GL_KEEP, GL_KEEP);
        color(k->rgba, 6);
        glRecti(60, 0, TW, 30);
        glDisable(GL_STENCIL_TEST);
    }
    if (k->rgba) {
        glEnable(GL_BLEND);
        glBlendFunc(GL_SRC_ALPHA, GL_ONE_MINUS_SRC_ALPHA);
        color(1, 4);
        glRecti(20, 30, 50, 60);
        glDisable(GL_BLEND);
    }
    if (k->accum) {
        glClearAccum(0.25F, 0, 0, 0);
        glClear(GL_ACCUM_BUFFER_BIT);
        glAccum(GL_ACCUM, 0.5F);
        glAccum(GL_ACCUM, 0.25F);
        glAccum(GL_RETURN, 1);
    }
    glFlush();
}

/* lines, points, a picture, one upside down and twice as large, and a piece of all that copied */
static void scene1(kind_t *k, int x)
{
    int i;
    place(x);
    clear(k->rgba, 1, 0);
    for (i = 0; i < 6; i++) {
        glLineWidth((GLfloat)(1 + i % 3));
        color(k->rgba, 2 + i % 4);
        glBegin(GL_LINE_STRIP);
        glVertex2f(4, 4.5F + 10 * i); glVertex2f(40, 12.5F + 9 * i); glVertex2f(60, 3.5F + 11 * i);
        glEnd();
    }
    glLineWidth(1);
    glPointSize(3);
    color(k->rgba, 4);
    glBegin(GL_POINTS);
    for (i = 0; i < 8; i++) glVertex2i(6 + 11 * i, 68);
    glEnd();
    glPointSize(1);
    glPixelStorei(GL_UNPACK_ALIGNMENT, 1);
    glRasterPos2i(62, 4);
    if (k->rgba) glDrawPixels(32, 24, GL_RGBA, GL_FLOAT, image);
    else glDrawPixels(32, 24, GL_COLOR_INDEX, GL_UNSIGNED_SHORT, image_ci);
    glPixelZoom(1, -1);
    glRasterPos2i(62, 60);
    if (k->rgba) glDrawPixels(32, 24, GL_RGBA, GL_FLOAT, image);
    else glDrawPixels(32, 24, GL_COLOR_INDEX, GL_UNSIGNED_SHORT, image_ci);
    glPixelZoom(1, 1);
    glRasterPos2i(10, 20);
    glCopyPixels(x + 60, 20, 30, 20, GL_COLOR);
    glFlush();
}

/* the drawable that is drawn into and the one that is read from; 0 when X refuses */
static int use(GLXDrawable to, GLXDrawable from, kind_t *k)
{
    if (glXMakeCurrentReadSGI(dpy, to, from, k->ctx)) return 1;
    printf("%s: X refuses to draw into 0x%x and to read from 0x%x\n", k->name, (unsigned)to, (unsigned)from);
    return 0;
}

/* the pixel buffer's (or the window's) tile at sx of the buffer named, copied to x */
static void copy(GLenum from, int sx, int x)
{
    place(x);
    glReadBuffer(from);
    glRasterPos2i(0, 0);
    glCopyPixels(sx, 0, TW, TH, GL_COLOR);
    glFlush();
}

/* 64 x 64 pixels of the front buffer, from sx on, as the texture */
static void load(int sx)
{
    glReadBuffer(GL_FRONT);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_NEAREST);
    glCopyTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA, sx, 0, 64, 64, 0);
}

/* the texture, a texel a pixel, in the tile at x */
static void show(int x)
{
    place(x);
    glEnable(GL_TEXTURE_2D);
    glColor4fv(white);
    glBegin(GL_QUADS);
    glTexCoord2i(0, 0); glVertex2i(0, 0); glTexCoord2i(1, 0); glVertex2i(64, 0);
    glTexCoord2i(1, 1); glVertex2i(64, 64); glTexCoord2i(0, 1); glVertex2i(0, 64);
    glEnd();
    glDisable(GL_TEXTURE_2D);
    glFlush();
}

static void read_tile(kind_t *k, int x, GLuint *to)
{
    glPixelStorei(GL_PACK_ALIGNMENT, 4);
    if (k->rgba) glReadPixels(x, 0, TW, TH, GL_RGBA, GL_UNSIGNED_BYTE, to);
    else glReadPixels(x, 0, TW, TH, GL_COLOR_INDEX, GL_UNSIGNED_INT, to);
}

static int differ(void)
{
    int i, n = 0;
    for (i = 0; i < TW * TH; i++) n += tile[0][0][i] != tile[1][0][i];
    return n;
}

static void make(kind_t *k, int row)
{
    XVisualInfo *v;
    XSetWindowAttributes a;
    int attribs[3], errors = x_errors, i;
    XEvent e;
    if (!find(k)) {
        printf("%s: no such configuration\n", k->name);
        return;
    }
    attribs[0] = GLX_PRESERVED_CONTENTS_SGIX;
    attribs[1] = True;
    attribs[2] = None;
    k->pbuf = glXCreateGLXPbufferSGIX(dpy, k->config, TW, TH, attribs);
    XSync(dpy, False);
    if (!k->pbuf || x_errors != errors) {
        printf("%s: no pixel buffer\n", k->name);
        k->pbuf = None;
        return;
    }
    v = glXGetVisualFromFBConfigSGIX(dpy, k->config);
    a.colormap = XCreateColormap(dpy, RootWindow(dpy, scr), v->visual, k->rgba ? AllocNone : AllocAll);
    if (!k->rgba) {
        XColor c[256];
        for (i = 0; i < 256; i++) {
            c[i].pixel = (unsigned long)i;
            c[i].red = (unsigned short)(i * 257);
            c[i].green = (unsigned short)(65535 - i * 200);
            c[i].blue = (unsigned short)((i * 7 & 255) * 257);
            c[i].flags = DoRed | DoGreen | DoBlue;
        }
        XStoreColors(dpy, a.colormap, c, 256);
    }
    a.border_pixel = 0;
    a.override_redirect = True;
    a.event_mask = ExposureMask;
    k->win = XCreateWindow(dpy, RootWindow(dpy, scr), 0, row * (TH + 4), TILES * STEP, TH, 0, v->depth, InputOutput, v->visual,
                           CWColormap | CWBorderPixel | CWOverrideRedirect | CWEventMask, &a);
    XMapRaised(dpy, k->win);
    XWindowEvent(dpy, k->win, ExposureMask, &e);
    k->ctx = glXCreateContextWithConfigSGIX(dpy, k->config, k->rgba ? GLX_RGBA_TYPE_SGIX : GLX_COLOR_INDEX_TYPE_SGIX, NULL, True);
    XSync(dpy, False);
    printf("%s: configuration 0x%x, visual 0x%x%s\n", k->name, get(k->config, GLX_FBCONFIG_ID_SGIX), (unsigned)v->visualid,
           k->ctx ? "" : ", NO CONTEXT");
    if (!k->ctx) k->pbuf = None;
}

int main(int argc, char **argv)
{
    int i, x, y, seconds = argc > 1 ? atoi(argv[1]) : 3, gl11;
    const char *which = argc > 2 ? argv[2] : "1234678";
    kind_t *k;
    setvbuf(stdout, NULL, _IOLBF, BUFSIZ);
    if (!(dpy = XOpenDisplay(NULL))) { printf("no display\n"); return 1; }
    scr = DefaultScreen(dpy);
    XSetErrorHandler(x_error);
    if (!strstr(glXQueryExtensionsString(dpy, scr), "GLX_SGIX_pbuffer")) { printf("X has no pixel buffers\n"); return 2; }
    for (y = 0; y < 24; y++)
        for (x = 0; x < 32; x++) {
            image[y][x][0] = (GLfloat)x / 31;
            image[y][x][1] = (GLfloat)y / 23;
            image[y][x][2] = (GLfloat)(x ^ y) / 31;
            image[y][x][3] = 1;
            image_ci[y][x] = (GLushort)(40 + 3 * x + 4 * y);
        }
    for (i = y = 0; i < KINDS; i++)
        if (strchr(which, '1' + i)) make(&kinds[i], y++);

    /* the scenes into every pixel buffer, then into every window */
    for (k = kinds; k < kinds + KINDS; k++) {
        if (!k->pbuf) continue;
        glXMakeCurrent(dpy, k->pbuf, k->ctx);
        if (k->dbl) {
            glDrawBuffer(GL_FRONT);
            glReadBuffer(GL_FRONT);
            scene1(k, 0);
            glDrawBuffer(GL_BACK);
            glReadBuffer(GL_BACK);
        }
        scene0(k, 0);
    }
    gl11 = 0;
    for (k = kinds; k < kinds + KINDS; k++) {
        if (!k->pbuf) continue;
        glXMakeCurrent(dpy, k->win, k->ctx);
        gl11 = strncmp((const char *)glGetString(GL_VERSION), "1.0", 3) != 0;
        glDrawBuffer(GL_FRONT);
        glReadBuffer(GL_FRONT);
        glDisable(GL_SCISSOR_TEST);
        clear(k->rgba, 1, 0);
        scene0(k, 0);
        scene1(k, STEP);
    }

    /* out of the pixel buffers, before and after their buffers are swapped */
    for (k = kinds; k < kinds + KINDS; k++) {
        if (!k->pbuf || !use(k->win, k->pbuf, k)) continue;
        copy(k->dbl ? GL_BACK : GL_FRONT, 0, 2 * STEP);
        if (!k->dbl) continue;
        copy(GL_FRONT, 0, 3 * STEP);
        if (!use(k->pbuf, k->pbuf, k)) continue;
        glXSwapBuffers(dpy, k->pbuf);
        if (!use(k->win, k->pbuf, k)) continue;
        copy(GL_BACK, 0, 4 * STEP);
        copy(GL_FRONT, 0, 5 * STEP);
    }

    /* through a texture, and the other way about: from the window into the pixel buffer */
    for (k = kinds; k < kinds + KINDS; k++) {
        if (!k->pbuf) continue;
        if (k->rgba && gl11 && use(k->pbuf, k->pbuf, k)) {
            load(0);
            if (use(k->win, k->pbuf, k)) {
                show(6 * STEP);
                load(32);
                show(8 * STEP);
            }
        }
        if (!use(k->pbuf, k->win, k)) continue;
        copy(GL_FRONT, STEP, 0);
        if (!use(k->win, k->pbuf, k)) continue;
        copy(GL_FRONT, 0, 7 * STEP);
    }

    /* read back: each tile against the one that it has to be the same as; r is the pixel buffer itself */
    for (k = kinds; k < kinds + KINDS; k++) {
        if (!k->pbuf) continue;
        glXMakeCurrent(dpy, k->win, k->ctx);
        glReadBuffer(GL_FRONT);
        read_tile(k, 0, tile[0][0]);
        read_tile(k, 2 * STEP, tile[1][0]);
        printf("%s: tile 2 %d", k->name, differ());
        if (k->dbl) { read_tile(k, 5 * STEP, tile[1][0]); printf(", 5 %d", differ()); }
        read_tile(k, STEP, tile[0][0]);
        if (k->dbl) {
            read_tile(k, 3 * STEP, tile[1][0]); printf(", 3 %d", differ());
            read_tile(k, 4 * STEP, tile[1][0]); printf(", 4 %d", differ());
        }
        read_tile(k, 7 * STEP, tile[1][0]); printf(", 7 %d", differ());
        glXMakeCurrent(dpy, k->pbuf, k->ctx);
        glReadBuffer(GL_FRONT);
        read_tile(k, 0, tile[1][0]);
        i = glGetError();
        printf(", r %d of %d pixels apart, error 0x%x\n", differ(), TW * TH, i);
    }
    printf("X errors: %d\n", x_errors);
    printf("P''BUF\n");
    sleep((unsigned)seconds);
    return 0;
}
