#ifndef PHONON_AUDIO_H
#define PHONON_AUDIO_H
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

typedef struct CaramelSession CaramelSession;
CaramelSession *caramel_open(const char *path, int bits, char *error, size_t capacity);
void caramel_set_foreground(bool foreground);
void caramel_close(CaramelSession *session);
void caramel_reset(CaramelSession *session);
bool caramel_start(CaramelSession *session, const char *text, const char *voice, char *error, size_t capacity);
// Up to 15,360 mono Float32 samples at 48 kHz. Same pull lifetime as phonon_next.
int caramel_next(CaramelSession *session, const float **samples, size_t *count, char *error, size_t capacity);

typedef struct PhononSession PhononSession;
PhononSession *phonon_open(const char *path, bool studio, int workers, char *error, size_t capacity);
void phonon_close(PhononSession *session);
bool phonon_start(PhononSession *session, const char *text, const char *voice, char *error, size_t capacity);
// Returns 1 for audio, 0 at end of stream, and -1 on failure. Samples are valid until the next pull, reset or close.
int phonon_next(PhononSession *session, const float **samples, size_t *count, char *error, size_t capacity);
void phonon_reset(PhononSession *session);
#ifdef __cplusplus
}
#endif
#endif
