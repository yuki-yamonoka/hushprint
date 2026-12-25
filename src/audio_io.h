/* audio_io.h - read audio (WAV everywhere, any Core Audio format on macOS), write WAV */
#ifndef AUDIO_IO_H
#define AUDIO_IO_H
typedef struct { int channels, rate; long frames; float *data; /* interleaved, -1..1 */ } audio;
int audio_read(const char *path, audio *a);                  /* 0 on success, prints the error */
int audio_write_wav(const char *path, const audio *a, int bits); /* bits 16, 24 or 32 (float) */
void audio_free(audio *a);
#ifdef __APPLE__
int audio_write_m4a(const char *path, const audio *a, int kbps); /* AAC .m4a, mono or stereo */
#endif
#endif
