#ifndef WRATH_BRIDGE_H
#define WRATH_BRIDGE_H
#include <stdint.h>
typedef struct WrathToken WrathToken;
WrathToken *wrath_token_create(void);
void wrath_token_cancel(WrathToken *token);
void wrath_token_set_paused(WrathToken *token, int paused);
int wrath_wait_if_paused(WrathToken *token);
int wrath_is_cancelled(WrathToken *token);
void wrath_token_free(WrathToken *token);
void wrath_free(void *pointer);
typedef void (*WrathEvent)(const char *json, void *context);
char *wrath_download(const char *root, const char *request, WrathToken *token, WrathEvent event, void *context);
char *wrath_extract(const char *root, const char *request, WrathToken *token);
// Starts the interpreter and loads the extraction engine ahead of the first request. Release the result with wrath_free.
char *wrath_prewarm(const char *root);
// Where compiled Python modules are cached. Call before the first request; later calls have no effect.
void wrath_set_bytecode_cache(const char *path);
const char *wrath_ffmpeg_version(void);
const char *wrath_lame_version(void);
typedef void (*WrathStatus)(int phase, double progress, void *context);
// Read local media only. Result is JSON owned by the caller; release with wrath_free.
char *wrath_probe_media(const char *path, WrathToken *token);
typedef struct { double start; double end; } WrathSegment;
typedef struct { double start; double end; const char *text; } WrathSubtitleCue;
// In order, each ending where the next starts. Times are those of the downloaded file, before `segments` are left out.
typedef struct { double start; double end; const char *title; } WrathChapter;
// Remuxes one or two local files into `output` plus the chosen extension, leaving out `segments`. Returns a
// negative value and fills `error` on failure. `status` receives a ProcessingPhase and progress in 0...1 (or -1).
int wrath_remux(const char *first, const char *second, const char *output, int audio_only,
                WrathToken *token, void *context, char *error, int error_size,
                char *extension, int extension_size, const char *cover_path,
                const WrathSegment *segments, int segment_count,
                const WrathSubtitleCue *subtitles, int subtitle_count, const char *language, const char *subtitle_name,
                const char *title, const char *artist, const WrathChapter *chapters, int chapter_count,
                WrathStatus status);
typedef enum { WRATH_MP3, WRATH_FLAC, WRATH_WAV } WrathAudioFormat;
// Saves the audio of a local file at `destination`, leaving out `segments`. `bitrate`, in kilobits per second, is for
// MP3. Fails and reports progress as wrath_remux does.
int wrath_convert_audio(const char *path, const char *destination, WrathAudioFormat format, int bitrate,
                        const char *title, const char *artist, const WrathChapter *chapters, int chapter_count,
                        const char *cover_path,
                        const WrathSegment *segments, int segment_count, WrathToken *token, void *context,
                        char *error, int error_size, WrathStatus status);
#endif
