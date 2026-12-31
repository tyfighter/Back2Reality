// inproc.c -- a C tool (repipe, rerast, tracescan) as a function of another process: inproc_run,
// as test/inproc.asm's is for the NASM programs, with the same description of a run (Job: job_t
// there, Job in tools/re/inproc.py).  inproc.h has what the tool's sources call here.  A run's
// variables are the DLL's, so the caller loads it anew for each run, as it does theirs.
//
// A run is on its caller's thread: these tools have no threads of their own and no time limit.
// A fault ends the run (how = HOW_FAULT), not the process.
#include <windows.h>
#include <fcntl.h>
#include <io.h>
#include <setjmp.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

typedef struct {
    char *cmd;                  // the command line
    const char *env;            // "NAME=VALUE" strings, an empty one last
    HANDLE in, out, err;
    void *lock;                 // (gfxview's)
    uint32_t ms, code, how;     // how long it may take (not here); its exit code; HOW_...
} Job;
enum { HOW_ENDED, HOW_FAULT };

typedef struct {                // a "mem:ADDRESS" file (test/inproc.asm mem_t): reserved for cap
    uint64_t cap, len;          // bytes, committed as it is written
    uint64_t done;              // the bytes from its start committed (pages)
    uint64_t align;             // (the data 32-byte aligned)
    char data[];
} Mem;
#define MEM_STEP (1u << 20)     // committed this much at a time, at least

FILE *tool_out, *tool_err;
int tool_main(int argc, char **argv);

static Job *job;
static HANDLE heap;
static jmp_buf over;
static int code;
static Mem *mems[8];            // the "mem:" files opened: FILE pointers that are &mems[k]

_Noreturn void tool_exit(int c) { code = c; longjmp(over, 1); }

char *tool_getenv(const char *name)
{
    size_t n = strlen(name);
    for (const char *p = job->env; p && *p; p += strlen(p) + 1)
        if (!strncmp(p, name, n) && p[n] == '=') return (char *)p + n + 1;
    return NULL;
}

void *tool_malloc(size_t n) { return HeapAlloc(heap, 0, n ? n : 1); }
void *tool_calloc(size_t n, size_t size) { return HeapAlloc(heap, HEAP_ZERO_MEMORY, n * size ? n * size : 1); }
void *tool_realloc(void *p, size_t n) { return p ? HeapReAlloc(heap, 0, p, n ? n : 1) : tool_malloc(n); }
void tool_free(void *p) { if (p) HeapFree(heap, 0, p); }

static Mem **mem_of(FILE *f)
{
    Mem **m = (Mem **)f;
    return m >= mems && m < mems + 8 ? m : NULL;
}

FILE *tool_fopen(const char *path, const char *mode)
{
    if (strncmp(path, "mem:", 4)) return fopen(path, mode);
    for (int k = 0; k < 8; k++)
        if (!mems[k]) {
            mems[k] = (Mem *)(uintptr_t)strtoull(path + 4, NULL, 16);
            mems[k]->len = 0;
            return (FILE *)&mems[k];
        }
    return NULL;
}

static int mem_commit(Mem *b, uint64_t len)     // b's pages through data[len) committed -> 0: not
{
    uint64_t end = sizeof(Mem) + len, top = (sizeof(Mem) + b->cap + 4095) & ~(uint64_t)4095;
    if (end <= b->done) return 1;
    end = (end + MEM_STEP - 1) & ~(uint64_t)(MEM_STEP - 1);
    if (end > top) end = top;
    if (!VirtualAlloc((char *)b + b->done, end - b->done, MEM_COMMIT, PAGE_READWRITE)) return 0;
    b->done = end;
    return 1;
}

size_t tool_fwrite(const void *p, size_t size, size_t n, FILE *f)
{
    Mem **m = mem_of(f);
    if (!m) return fwrite(p, size, n, f);
    uint64_t len = (*m)->len + size * n;
    if (len > (*m)->cap || !mem_commit(*m, len)) return 0;
    memcpy((*m)->data + (*m)->len, p, size * n);
    (*m)->len = len;
    return n;
}

int tool_fclose(FILE *f)
{
    Mem **m = mem_of(f);
    if (!m) return fclose(f);
    *m = NULL;
    return 0;
}

static FILE *output(HANDLE h)       // a stream of its own on one of the caller's files
{
    HANDLE d;
    if (!DuplicateHandle(GetCurrentProcess(), h, GetCurrentProcess(), &d, 0, FALSE, DUPLICATE_SAME_ACCESS)) return NULL;
    return _fdopen(_open_osfhandle((intptr_t)d, 0), "wb");
}

static int to_end(int argc, char **argv)
{
    if (!setjmp(over)) code = tool_main(argc, argv);
    return code;
}

static int guarded(int argc, char **argv)
{
    __try { return to_end(argc, argv); }
    __except (EXCEPTION_EXECUTE_HANDLER) { job->how = HOW_FAULT; return (int)GetExceptionCode(); }
}

__declspec(dllexport) uint32_t inproc_run(Job *j)
{
    char *argv[256]; int argc = 0;
    job = j; j->how = HOW_ENDED; j->code = (uint32_t)-1;
    for (char *p = j->cmd; argc < 255;) {           // the arguments, "quoted" when they have spaces
        while (*p == ' ') p++;
        if (!*p) break;
        char end = ' ';
        if (*p == '"') { end = '"'; p++; }
        argv[argc++] = p;
        while (*p && *p != end) p++;
        if (*p) *p++ = 0;
    }
    argv[argc] = NULL;
    heap = HeapCreate(0, 0, 0);
    tool_out = output(j->out); tool_err = output(j->err);
    if (heap && tool_out && tool_err) j->code = (uint32_t)guarded(argc, argv);
    if (tool_out) fclose(tool_out);
    if (tool_err) fclose(tool_err);
    if (heap) HeapDestroy(heap);
    return j->how;
}
