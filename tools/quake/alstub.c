/*
 * alstub.c - a stand-in libaudio.so for SGIQuake on IRIX 6.2.
 *
 * SGIQuake's binaries (all of them, 1.00-1.11) link libaudio.so, the Audio Library 2.0 that came
 * with IRIX 6.3; IRIX 6.2 has the audio library only as a static libaudio.a, so IRIX's loader
 * refuses them ("cannot successfully map soname 'libaudio.so'").  Quake's README says to run it
 * with -nosound before 6.3, so none of these is ever called: they only have to exist for the
 * loader, which binds a function at its first call.  Each one fails, as the real one would with
 * no audio hardware.  Built in IRIX with MIPSpro: cc -32 -shared -o lib/libaudio.so alstub.c,
 * and found through LD_LIBRARY_PATH (the runq launcher), so nothing of IRIX's is changed.
 */
typedef void *ALconfig;
typedef void *ALport;

ALconfig alNewConfig(void) { return 0; }
int alFreeConfig(ALconfig c) { return -1; }
int alSetChannels(ALconfig c, int n) { return -1; }
int alSetSampFmt(ALconfig c, int f) { return -1; }
int alSetQueueSize(ALconfig c, int n) { return -1; }
int alSetWidth(ALconfig c, int w) { return -1; }
ALport alOpenPort(const char *name, const char *dir, ALconfig c) { return 0; }
int alSetParams(int resource, void *pv, int n) { return -1; }
int alGetResource(ALport p) { return -1; }
int alGetFrameTime(ALport p, void *frames, void *time) { return -1; }
int alClosePort(ALport p) { return -1; }
int alGetFillable(ALport p) { return -1; }
int alDiscardFrames(ALport p, int n) { return -1; }
int alWriteFrames(ALport p, void *buf, int n) { return -1; }
int alZeroFrames(ALport p, int n) { return -1; }
