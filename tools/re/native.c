// native.c -- the parts of the Python tools' work that can't wait for Python, which runs one thread
// at a time, when a regression does everything in one process (tools/re/inproc.py, 2026-12-10):
// where two frame-buffer dumps differ (a dump is 8 million pixels of eight bytes, a regression
// compares some 400 of them, and finding the few pixels that differ was most of a comparison), and
// a file's SHA-256, or what comes through a pipe's (a piece at a time, each piece waited for its
// turn among the threads).  build.ps1 makes build/inproc/native.dll of it, for common.py's
// fb_diff and sha_file.
#include <stddef.h>
#include <stdint.h>
#include <windows.h>
#include <bcrypt.h>

// What h has from here to its end, a file's or a pipe's: its SHA-256 in digest -> whether it's done.
__declspec(dllexport) int sha256(HANDLE h, unsigned char digest[32])
{
    BCRYPT_HASH_HANDLE hash;
    if (BCryptCreateHash(BCRYPT_SHA256_ALG_HANDLE, &hash, NULL, 0, NULL, 0, 0)) return 0;
    unsigned char *buf = VirtualAlloc(NULL, 1 << 20, MEM_RESERVE | MEM_COMMIT, PAGE_READWRITE);
    int ok = buf != NULL;
    while (ok) {
        DWORD n = 0;
        if (!ReadFile(h, buf, 1 << 20, &n, NULL)) { ok = GetLastError() == ERROR_BROKEN_PIPE; break; }  // (a pipe's end)
        if (!n) break;                                                                                 // (a file's)
        ok = !BCryptHashData(hash, buf, n, 0);
    }
    ok = !BCryptFinishHash(hash, digest, 32, 0) && ok;
    BCryptDestroyHash(hash);
    if (buf) VirtualFree(buf, 0, MEM_RELEASE);
    return ok;
}

#define BLOCK 64                // pixels looked at together: most have nothing to tell

// The numbers of the n pixels where a and b differ, in order, the first cap of them in out ->
// how many there are.
__declspec(dllexport) size_t fb_diff(const uint64_t *a, const uint64_t *b, size_t n, uint32_t *out, size_t cap)
{
    size_t found = 0;
    for (size_t i = 0; i < n; i += BLOCK) {
        size_t end = n - i < BLOCK ? n : i + BLOCK;
        uint64_t any = 0;
        for (size_t k = i; k < end; k++) any |= a[k] ^ b[k];
        if (!any) continue;
        for (size_t k = i; k < end; k++)
            if (a[k] != b[k]) {
                if (found < cap) out[found] = (uint32_t)k;
                found++;
            }
    }
    return found;
}

// The same of the pixels that changed from a0 to a or from b0 to b, and how many did: in changed,
// a's and b's.
__declspec(dllexport) size_t fb_diff4(const uint64_t *a0, const uint64_t *a, const uint64_t *b0, const uint64_t *b,
                                      size_t n, size_t changed[2], uint32_t *out, size_t cap)
{
    size_t found = 0;
    changed[0] = changed[1] = 0;
    for (size_t i = 0; i < n; i += BLOCK) {
        size_t end = n - i < BLOCK ? n : i + BLOCK;
        uint64_t any = 0;
        for (size_t k = i; k < end; k++) any |= (a0[k] ^ a[k]) | (b0[k] ^ b[k]);
        if (!any) continue;
        for (size_t k = i; k < end; k++) {
            int ca = a0[k] != a[k], cb = b0[k] != b[k];
            changed[0] += ca; changed[1] += cb;
            if ((ca | cb) && a[k] != b[k]) {
                if (found < cap) out[found] = (uint32_t)k;
                found++;
            }
        }
    }
    return found;
}
