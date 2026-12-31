// inproc.h -- what makes one of the C tools (repipe, rerast, tracescan) a DLL that another process
// runs: forced into each of its sources (clang-cl /FI, build.ps1), it takes what a program has of
// its process from inproc.c instead.  What test/inproc.asm is to the NASM programs; the caller of
// both is tools/re/inproc.py.
#pragma once
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>

extern FILE *tool_out, *tool_err;           // the run's two outputs
int tool_main(int argc, char **argv);
_Noreturn void tool_exit(int code);         // the run ends, not the process
char *tool_getenv(const char *name);        // the run's own variables
void *tool_malloc(size_t n);                // the run's own heap, gone when it ends
void *tool_calloc(size_t n, size_t size);
void *tool_realloc(void *p, size_t n);
void tool_free(void *p);
FILE *tool_fopen(const char *path, const char *mode);   // "mem:ADDRESS": a buffer of the caller's
size_t tool_fwrite(const void *p, size_t size, size_t n, FILE *f);
int tool_fclose(FILE *f);

#define main tool_main
#define exit tool_exit
#define getenv tool_getenv
#define malloc tool_malloc
#define calloc tool_calloc
#define realloc tool_realloc
#define free tool_free
#define fopen tool_fopen
#define fwrite tool_fwrite
#define fclose tool_fclose
#undef stdout
#undef stderr
#define stdout tool_out
#define stderr tool_err
#define printf(...) fprintf(tool_out, __VA_ARGS__)
