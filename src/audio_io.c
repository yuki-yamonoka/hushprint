/* audio_io.c - WAV reader/writer; on macOS, other formats are decoded with Core Audio (ExtAudioFile). */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <math.h>
#include "audio_io.h"

static uint32_t rd32(const unsigned char *p) { return p[0] | p[1] << 8 | p[2] << 16 | (uint32_t)p[3] << 24; }
static uint16_t rd16(const unsigned char *p) { return (uint16_t)(p[0] | p[1] << 8); }

/* returns 0 ok, 1 not a WAV (try another decoder), -1 error */
static int wav_read(const char *path, audio *a)
{
    FILE *f = fopen(path, "rb"); unsigned char h[12], ch[8], fmt[40];
    int fmt_ok = 0, tag = 0, bits = 0, ba = 0; long i, n;
    if (!f) { perror(path); return -1; }
    if (fread(h, 1, 12, f) != 12 || memcmp(h, "RIFF", 4) || memcmp(h + 8, "WAVE", 4)) { fclose(f); return 1; }
    for (;;) {
        uint32_t sz;
        if (fread(ch, 1, 8, f) != 8) { fprintf(stderr, "%s: no data chunk\n", path); fclose(f); return -1; }
        sz = rd32(ch + 4);
        if (!memcmp(ch, "fmt ", 4)) {
            uint32_t k = sz < sizeof fmt ? sz : sizeof fmt;
            if (fread(fmt, 1, k, f) != k) break;
            if (sz > k) fseek(f, sz - k + (sz & 1), SEEK_CUR); else if (sz & 1) fseek(f, 1, SEEK_CUR);
            tag = rd16(fmt); a->channels = rd16(fmt + 2); a->rate = (int)rd32(fmt + 4); ba = rd16(fmt + 12); bits = rd16(fmt + 14);
            if (tag == 0xFFFE && k >= 26) tag = rd16(fmt + 24);   /* WAVE_FORMAT_EXTENSIBLE sub-format */
            fmt_ok = 1;
        } else if (!memcmp(ch, "data", 4)) {
            unsigned char *raw; size_t got;
            if (!fmt_ok) { fprintf(stderr, "%s: data before fmt\n", path); fclose(f); return -1; }
            if (!((tag == 1 && (bits == 16 || bits == 24 || bits == 32 || bits == 8)) || (tag == 3 && (bits == 32 || bits == 64)))) {
                fclose(f); return 1;   /* compressed WAV etc.: let the system decoder try */
            }
            if (ba <= 0 || a->channels <= 0) { fprintf(stderr, "%s: bad WAV header\n", path); fclose(f); return -1; }
            if (sz == 0 || sz == 0xFFFFFFFFu) { long cur = ftell(f); fseek(f, 0, SEEK_END); sz = (uint32_t)(ftell(f) - cur); fseek(f, cur, SEEK_SET); }
            raw = malloc(sz ? sz : 1); got = fread(raw, 1, sz, f);
            a->frames = (long)(got / ba); n = a->frames * a->channels;
            a->data = malloc(sizeof(float) * (n ? n : 1));
            for (i = 0; i < n; i++) {
                const unsigned char *p = raw + i * (bits / 8);
                float v;
                if (tag == 3 && bits == 32) { float t; memcpy(&t, p, 4); v = t; }
                else if (tag == 3) { double t; memcpy(&t, p, 8); v = (float)t; }
                else if (bits == 8) v = (p[0] - 128) / 128.f;
                else if (bits == 16) v = (int16_t)rd16(p) / 32768.f;
                else if (bits == 24) { int32_t t = (int32_t)((uint32_t)p[0] << 8 | (uint32_t)p[1] << 16 | (uint32_t)p[2] << 24) >> 8; v = t / 8388608.f; }
                else v = (int32_t)rd32(p) / 2147483648.f;
                a->data[i] = v;
            }
            free(raw); fclose(f); return 0;
        } else fseek(f, sz + (sz & 1), SEEK_CUR);
    }
    fclose(f); return -1;
}

#ifdef __APPLE__
#include <AudioToolbox/AudioToolbox.h>
static int ca_read(const char *path, audio *a)
{
    CFURLRef url = CFURLCreateFromFileSystemRepresentation(NULL, (const UInt8 *)path, (CFIndex)strlen(path), false);
    ExtAudioFileRef ef = NULL; AudioStreamBasicDescription in, cl; UInt32 sz = sizeof in; SInt64 nfr = 0;
    OSStatus st = ExtAudioFileOpenURL(url, &ef); long cap, used = 0;
    CFRelease(url);
    if (st) { fprintf(stderr, "%s: cannot open (not a supported audio file, error %d)\n", path, (int)st); return -1; }
    ExtAudioFileGetProperty(ef, kExtAudioFileProperty_FileDataFormat, &sz, &in);
    memset(&cl, 0, sizeof cl);
    cl.mSampleRate = in.mSampleRate; cl.mFormatID = kAudioFormatLinearPCM;
    cl.mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked;
    cl.mChannelsPerFrame = in.mChannelsPerFrame; cl.mBitsPerChannel = 32;
    cl.mBytesPerFrame = cl.mBytesPerPacket = 4 * in.mChannelsPerFrame; cl.mFramesPerPacket = 1;
    if (ExtAudioFileSetProperty(ef, kExtAudioFileProperty_ClientDataFormat, sizeof cl, &cl)) { fprintf(stderr, "%s: cannot decode\n", path); ExtAudioFileDispose(ef); return -1; }
    sz = sizeof nfr; ExtAudioFileGetProperty(ef, kExtAudioFileProperty_FileLengthFrames, &sz, &nfr);
    a->channels = (int)in.mChannelsPerFrame; a->rate = (int)(in.mSampleRate + 0.5);
    cap = nfr > 0 ? (long)nfr + 4096 : 1 << 20;
    a->data = malloc(sizeof(float) * cap * a->channels);
    for (;;) {
        AudioBufferList bl; UInt32 want = 8192;
        if (used + want > cap) { cap = cap * 2 + want; a->data = realloc(a->data, sizeof(float) * cap * a->channels); }
        bl.mNumberBuffers = 1; bl.mBuffers[0].mNumberChannels = a->channels;
        bl.mBuffers[0].mDataByteSize = want * 4 * a->channels; bl.mBuffers[0].mData = a->data + used * a->channels;
        if (ExtAudioFileRead(ef, &want, &bl)) { fprintf(stderr, "%s: decode error\n", path); ExtAudioFileDispose(ef); return -1; }
        if (want == 0) break;
        used += want;
    }
    ExtAudioFileDispose(ef); a->frames = used; return 0;
}
#endif

int audio_read(const char *path, audio *a)
{
    int r = wav_read(path, a);
    if (r == 0) return 0;
    if (r < 0) return 1;
#ifdef __APPLE__
    return ca_read(path, a) ? 1 : 0;
#else
    fprintf(stderr, "%s: only uncompressed WAV is supported on this system (mp3/m4a/flac need macOS)\n", path);
    return 1;
#endif
}

static void w32(FILE *f, uint32_t v) { unsigned char b[4] = { v, v >> 8, v >> 16, v >> 24 }; fwrite(b, 1, 4, f); }
static void w16(FILE *f, uint16_t v) { unsigned char b[2] = { v, v >> 8 }; fwrite(b, 1, 2, f); }

int audio_write_wav(const char *path, const audio *a, int bits)
{
    FILE *f = fopen(path, "wb"); long i, n = a->frames * a->channels; int bps = bits / 8; uint32_t dsz = (uint32_t)(n * bps);
    long clipped = 0;
    if (!f) { perror(path); return 1; }
    fwrite("RIFF", 1, 4, f); w32(f, 36 + dsz); fwrite("WAVEfmt ", 1, 8, f); w32(f, 16);
    w16(f, bits == 32 ? 3 : 1); w16(f, (uint16_t)a->channels); w32(f, (uint32_t)a->rate);
    w32(f, (uint32_t)(a->rate * a->channels * bps)); w16(f, (uint16_t)(a->channels * bps)); w16(f, (uint16_t)bits);
    fwrite("data", 1, 4, f); w32(f, dsz);
    for (i = 0; i < n; i++) {
        float v = a->data[i];
        if (bits == 32) { fwrite(&v, 4, 1, f); continue; }
        if (v > 1.f) { v = 1.f; clipped++; } else if (v < -1.f) { v = -1.f; clipped++; }
        if (bits == 16) { long s = lrintf(v * 32767.f); w16(f, (uint16_t)(int16_t)s); }
        else { long s = lrintf(v * 8388607.f); unsigned char b[3] = { s, s >> 8, s >> 16 }; fwrite(b, 1, 3, f); }
    }
    if (ferror(f) || fclose(f)) { fprintf(stderr, "%s: write error\n", path); return 1; }
    if (clipped) fprintf(stderr, "note: %ld samples clipped at full scale (use --bits 32f to keep them)\n", clipped);
    return 0;
}

#ifdef __APPLE__
/* AAC in an .m4a container via Core Audio (macOS only). kbps: total bit rate, e.g. 256. */
int audio_write_m4a(const char *path, const audio *a, int kbps)
{
    CFURLRef url = CFURLCreateFromFileSystemRepresentation(NULL, (const UInt8 *)path, (CFIndex)strlen(path), false);
    AudioStreamBasicDescription out, cl; ExtAudioFileRef ef = NULL; OSStatus st; long done = 0;
    float *tmp;
    if (a->channels < 1 || a->channels > 2) { fprintf(stderr, "%s: m4a export supports mono and stereo only\n", path); CFRelease(url); return 1; }
    memset(&out, 0, sizeof out);
    out.mSampleRate = a->rate; out.mFormatID = kAudioFormatMPEG4AAC; out.mChannelsPerFrame = (UInt32)a->channels;
    st = ExtAudioFileCreateWithURL(url, kAudioFileM4AType, &out, NULL, kAudioFileFlags_EraseFile, &ef);
    CFRelease(url);
    if (st) { fprintf(stderr, "%s: cannot create AAC file (error %d; sample rate %d may not be supported)\n", path, (int)st, a->rate); return 1; }
    memset(&cl, 0, sizeof cl);
    cl.mSampleRate = a->rate; cl.mFormatID = kAudioFormatLinearPCM; cl.mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked;
    cl.mChannelsPerFrame = (UInt32)a->channels; cl.mBitsPerChannel = 32; cl.mBytesPerFrame = cl.mBytesPerPacket = 4 * (UInt32)a->channels; cl.mFramesPerPacket = 1;
    if ((st = ExtAudioFileSetProperty(ef, kExtAudioFileProperty_ClientDataFormat, sizeof cl, &cl))) { fprintf(stderr, "%s: encoder setup failed (%d)\n", path, (int)st); ExtAudioFileDispose(ef); return 1; }
    {
        AudioConverterRef conv = NULL; UInt32 sz = sizeof conv, br = (UInt32)kbps * 1000;
        if (!ExtAudioFileGetProperty(ef, kExtAudioFileProperty_AudioConverter, &sz, &conv) && conv) {
            if (!AudioConverterSetProperty(conv, kAudioConverterEncodeBitRate, sizeof br, &br)) {
                CFArrayRef cfg = NULL; ExtAudioFileSetProperty(ef, kExtAudioFileProperty_ConverterConfig, sizeof cfg, &cfg);
            }
        }
    }
    tmp = malloc(sizeof(float) * 8192 * a->channels);
    while (done < a->frames) {
        UInt32 nfr = (UInt32)(a->frames - done > 8192 ? 8192 : a->frames - done); AudioBufferList bl; long i;
        for (i = 0; i < (long)nfr * a->channels; i++) { float v = a->data[done * a->channels + i]; tmp[i] = v > 1.f ? 1.f : v < -1.f ? -1.f : v; }
        bl.mNumberBuffers = 1; bl.mBuffers[0].mNumberChannels = (UInt32)a->channels;
        bl.mBuffers[0].mDataByteSize = nfr * 4 * (UInt32)a->channels; bl.mBuffers[0].mData = tmp;
        if ((st = ExtAudioFileWrite(ef, nfr, &bl))) { fprintf(stderr, "%s: AAC write error %d\n", path, (int)st); free(tmp); ExtAudioFileDispose(ef); return 1; }
        done += nfr;
    }
    free(tmp);
    if ((st = ExtAudioFileDispose(ef))) { fprintf(stderr, "%s: AAC finish error %d\n", path, (int)st); return 1; }
    return 0;
}
#endif

void audio_free(audio *a) { free(a->data); a->data = NULL; a->frames = 0; }
