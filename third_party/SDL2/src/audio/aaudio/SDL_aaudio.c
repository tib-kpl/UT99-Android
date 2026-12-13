/*
  Simple DirectMedia Layer
  Copyright (C) 1997-2023 Sam Lantinga <slouken@libsdl.org>

  This software is provided 'as-is', without any express or implied
  warranty.  In no event will the authors be held liable for any damages
  arising from the use of this software.

  Permission is granted to anyone to use this software for any purpose,
  including commercial applications, and to alter it and redistribute it
  freely, subject to the following restrictions:

  1. The origin of this software must not be misrepresented; you must not
     claim that you wrote the original software. If you use this software
     in a product, an acknowledgment in the product documentation would be
     appreciated but is not required.
  2. Altered source versions must be plainly marked as such, and must not be
     misrepresented as being the original software.
  3. This notice may not be removed or altered from any source distribution.
*/
#include "../../SDL_internal.h"

#if SDL_AUDIO_DRIVER_AAUDIO

#include "SDL_audio.h"
#include "SDL_loadso.h"
#include "SDL_timer.h"
#include "SDL_mutex.h"
#include "../SDL_audio_c.h"
#include "../../core/android/SDL_android.h"
#include "SDL_aaudio.h"

/* Debug */
#if 0
#define LOGI(...) SDL_Log(__VA_ARGS__);
#else
#define LOGI(...)
#endif

typedef struct AAUDIO_Data
{
    AAudioStreamBuilder *builder;
    void *handle;
#define SDL_PROC(ret, func, params) ret (*func) params;
#include "SDL_aaudiofuncs.h"
#undef SDL_PROC
} AAUDIO_Data;
static AAUDIO_Data ctx;

static SDL_AudioDevice *audioDevice = NULL;
static SDL_AudioDevice *captureDevice = NULL;

/* The stream is used by the audio thread (write, reopen), by the game thread (pause/resume and
 * broken-state detection on app state changes) and is closed on a route change. Every use of
 * private->stream happens under this lock so it is never closed under another thread. */
static SDL_mutex *streamLock = NULL;
#define STREAM_LOCK() do { if (streamLock) SDL_LockMutex(streamLock); } while (0)
#define STREAM_UNLOCK() do { if (streamLock) SDL_UnlockMutex(streamLock); } while (0)

static int aaudio_LoadFunctions(AAUDIO_Data *data)
{
#define SDL_PROC(ret, func, params)                                                             \
    do {                                                                                        \
        data->func = SDL_LoadFunction(data->handle, #func);                                     \
        if (!data->func) {                                                                      \
            return SDL_SetError("Couldn't load AAUDIO function %s: %s", #func, SDL_GetError()); \
        }                                                                                       \
    } while (0);
#include "SDL_aaudiofuncs.h"
#undef SDL_PROC
    return 0;
}

void aaudio_errorCallback(AAudioStream *stream, void *userData, aaudio_result_t error);
void aaudio_errorCallback(AAudioStream *stream, void *userData, aaudio_result_t error)
{
    LOGI("SDL aaudio_errorCallback: %d - %s", error, ctx.AAudio_convertResultToText(error));
    if (error == AAUDIO_ERROR_DISCONNECTED && userData != NULL) {
        ((struct SDL_PrivateAudioData *)userData)->disconnected = 1;
    }
}

#define LIB_AAUDIO_SO "libaaudio.so"

/* Cap how much audio the stream itself may hold ahead of the speaker. In callback mode Android
 * fills the whole stream buffer (6230 frames, ~280 ms here) with whatever the callback hands over,
 * so without a cap every sound waits behind that. Start at three bursts and widen by one burst
 * whenever the device under-runs. Call with the stream lock held. */
static void aaudio_TuneBuffer(AAudioStream *stream, int grow)
{
    int32_t burst = ctx.AAudioStream_getFramesPerBurst(stream);
    int32_t capacity = ctx.AAudioStream_getBufferCapacityInFrames(stream);
    int32_t current = ctx.AAudioStream_getBufferSizeInFrames(stream);
    int32_t wanted = grow ? current + burst : 3 * burst;
    if (burst <= 0) return;
    if (wanted > capacity) wanted = capacity;
    if (wanted != current) {
        aaudio_result_t res = ctx.AAudioStream_setBufferSizeInFrames(stream, wanted);
        SDL_Log("aaudio: buffer %d -> %d frames (burst %d, capacity %d, result %d)", (int)current, (int)wanted, (int)burst, (int)capacity, (int)res);
    }
}

/* AAudio data callback (real-time thread): hand over what the SDL audio thread produced, silence
 * for the rest. No locks, no allocation. */
static aaudio_data_callback_result_t aaudio_dataCallback(AAudioStream *stream, void *userData, void *audioData, int32_t numFrames)
{
    struct SDL_PrivateAudioData *p = (struct SDL_PrivateAudioData *)userData;
    const int fs = p->frame_size;
    Uint32 w = (Uint32)SDL_AtomicGet(&p->ringWrite);
    Uint32 r = (Uint32)SDL_AtomicGet(&p->ringRead);
    int32_t avail = (int32_t)(w - r);
    int32_t n = avail < numFrames ? avail : numFrames;
    Uint8 *out = (Uint8 *)audioData;
    (void)stream;

    if (n > 0) {
        int32_t start = (int32_t)(r % (Uint32)p->ringFrames);
        int32_t first = p->ringFrames - start;
        if (first > n) first = n;
        SDL_memcpy(out, p->ring + (size_t)start * fs, (size_t)first * fs);
        if (n > first) SDL_memcpy(out + (size_t)first * fs, p->ring, (size_t)(n - first) * fs);
        SDL_AtomicSet(&p->ringRead, (int)(r + (Uint32)n));
        SDL_AtomicSet(&p->primed, 1);
    }
    if (n < numFrames) {
        SDL_memset(out + (size_t)n * fs, 0, (size_t)(numFrames - n) * fs);
        if (SDL_AtomicGet(&p->primed)) SDL_AtomicAdd(&p->underruns, 1);
    }
    return AAUDIO_CALLBACK_RESULT_CONTINUE;
}


static int aaudio_OpenDevice(_THIS, const char *devname)
{
    struct SDL_PrivateAudioData *private;
    SDL_bool iscapture = this->iscapture;
    aaudio_result_t res;
    LOGI(__func__);

    if (streamLock == NULL) {
        streamLock = SDL_CreateMutex();
    }

    SDL_assert((captureDevice == NULL) || !iscapture);
    SDL_assert((audioDevice == NULL) || iscapture);

    if (iscapture) {
        if (!Android_JNI_RequestPermission("android.permission.RECORD_AUDIO")) {
            LOGI("This app doesn't have RECORD_AUDIO permission");
            return SDL_SetError("This app doesn't have RECORD_AUDIO permission");
        }
    }

    if (iscapture) {
        captureDevice = this;
    } else {
        audioDevice = this;
    }

    this->hidden = (struct SDL_PrivateAudioData *)SDL_calloc(1, sizeof(*this->hidden));
    if (this->hidden == NULL) {
        return SDL_OutOfMemory();
    }
    private = this->hidden;

    ctx.AAudioStreamBuilder_setSampleRate(ctx.builder, this->spec.freq);
    ctx.AAudioStreamBuilder_setChannelCount(ctx.builder, this->spec.channels);
    if(devname != NULL) {
        int aaudio_device_id = SDL_atoi(devname);
        LOGI("Opening device id %d", aaudio_device_id);
        ctx.AAudioStreamBuilder_setDeviceId(ctx.builder, aaudio_device_id);
    }
    {
        aaudio_direction_t direction = (iscapture ? AAUDIO_DIRECTION_INPUT : AAUDIO_DIRECTION_OUTPUT);
        ctx.AAudioStreamBuilder_setDirection(ctx.builder, direction);
    }
    {
        aaudio_format_t format = AAUDIO_FORMAT_PCM_FLOAT;
        if (this->spec.format == AUDIO_S16SYS) {
            format = AAUDIO_FORMAT_PCM_I16;
        } else if (this->spec.format == AUDIO_S16SYS) {
            format = AAUDIO_FORMAT_PCM_FLOAT;
        }
        ctx.AAudioStreamBuilder_setFormat(ctx.builder, format);
    }

    ctx.AAudioStreamBuilder_setErrorCallback(ctx.builder, aaudio_errorCallback, private);
    /* Games want the shortest path; on a Bluetooth route this is simply ignored by the system. */
    ctx.AAudioStreamBuilder_setPerformanceMode(ctx.builder, AAUDIO_PERFORMANCE_MODE_LOW_LATENCY);
    if (iscapture) {
        ctx.AAudioStreamBuilder_setDataCallback(ctx.builder, NULL, NULL); /* capture keeps blocking reads */
    } else {
        /* The callback needs the frame size and the ring before the first call. */
        int bytes = (this->spec.format == AUDIO_S16SYS) ? 2 : 4;
        int unit = this->spec.samples > 0 ? this->spec.samples : 1024;
        private->frame_size = this->spec.channels * bytes;
        private->ringFrames = unit * 12;
        private->limitFrames = unit * 2;
        private->ring = (Uint8 *)SDL_calloc((size_t)private->ringFrames, private->frame_size);
        if (private->ring == NULL) {
            return SDL_OutOfMemory();
        }
        ctx.AAudioStreamBuilder_setDataCallback(ctx.builder, aaudio_dataCallback, private);
    }

    LOGI("AAudio Try to open %u hz %u bit chan %u %s samples %u",
         this->spec.freq, SDL_AUDIO_BITSIZE(this->spec.format),
         this->spec.channels, (this->spec.format & 0x1000) ? "BE" : "LE", this->spec.samples);

    res = ctx.AAudioStreamBuilder_openStream(ctx.builder, &private->stream);
    if (res != AAUDIO_OK) {
        LOGI("SDL Failed AAudioStreamBuilder_openStream %d", res);
        return SDL_SetError("%s : %s", __func__, ctx.AAudio_convertResultToText(res));
    }

    if (!iscapture) {
        int32_t burst = ctx.AAudioStream_getFramesPerBurst(private->stream);
        SDL_Log("aaudio: output opened burst=%d bufferFrames=%d capacity=%d rate=%d",
                (int)burst, (int)ctx.AAudioStream_getBufferSizeInFrames(private->stream),
                (int)ctx.AAudioStream_getBufferCapacityInFrames(private->stream),
                (int)ctx.AAudioStream_getSampleRate(private->stream));
        aaudio_TuneBuffer(private->stream, 0);
    }
    this->spec.freq = ctx.AAudioStream_getSampleRate(private->stream);
    this->spec.channels = ctx.AAudioStream_getChannelCount(private->stream);
    {
        aaudio_format_t fmt = ctx.AAudioStream_getFormat(private->stream);
        if (fmt == AAUDIO_FORMAT_PCM_I16) {
            this->spec.format = AUDIO_S16SYS;
        } else if (fmt == AAUDIO_FORMAT_PCM_FLOAT) {
            this->spec.format = AUDIO_F32SYS;
        }
    }

    LOGI("AAudio Try to open %u hz %u bit chan %u %s samples %u",
         this->spec.freq, SDL_AUDIO_BITSIZE(this->spec.format),
         this->spec.channels, (this->spec.format & 0x1000) ? "BE" : "LE", this->spec.samples);

    SDL_CalculateAudioSpec(&this->spec);

    /* Allocate mixing buffer */
    if (!iscapture) {
        private->mixlen = this->spec.size;
        private->mixbuf = (Uint8 *)SDL_malloc(private->mixlen);
        if (private->mixbuf == NULL) {
            return SDL_OutOfMemory();
        }
        SDL_memset(private->mixbuf, this->spec.silence, this->spec.size);
    }

    private->frame_size = this->spec.channels * (SDL_AUDIO_BITSIZE(this->spec.format) / 8);

    res = ctx.AAudioStream_requestStart(private->stream);
    if (res != AAUDIO_OK) {
        LOGI("SDL Failed AAudioStream_requestStart %d iscapture:%d", res, iscapture);
        return SDL_SetError("%s : %s", __func__, ctx.AAudio_convertResultToText(res));
    }

    LOGI("SDL AAudioStream_requestStart OK");
    return 0;
}

static void aaudio_CloseDevice(_THIS)
{
    struct SDL_PrivateAudioData *private = this->hidden;
    aaudio_result_t res;
    LOGI(__func__);

    STREAM_LOCK();
    if (private->stream) {
        AAudioStream *closing = private->stream;
        private->stream = NULL;
        res = ctx.AAudioStream_requestStop(closing);
        if (res != AAUDIO_OK) {
            LOGI("SDL Failed AAudioStream_requestStop %d", res);
            SDL_SetError("%s : %s", __func__, ctx.AAudio_convertResultToText(res));
        }

        res = ctx.AAudioStream_close(closing);
        if (res != AAUDIO_OK) {
            LOGI("SDL Failed AAudioStreamBuilder_delete %d", res);
            SDL_SetError("%s : %s", __func__, ctx.AAudio_convertResultToText(res));
        }
    }
    STREAM_UNLOCK();

    if (this->iscapture) {
        SDL_assert(captureDevice == this);
        captureDevice = NULL;
    } else {
        SDL_assert(audioDevice == this);
        audioDevice = NULL;
    }

    SDL_free(this->hidden->mixbuf);
    SDL_free(this->hidden->ring);
    SDL_free(this->hidden);
}

static Uint8 *aaudio_GetDeviceBuf(_THIS)
{
    struct SDL_PrivateAudioData *private = this->hidden;
    return private->mixbuf;
}

/* The output route changed (headset connected or removed): AAudio closes the stream on us.
 * Open a new one on the current default output with the same format so playback follows
 * the route instead of staying silent. Returns 0 on success. */
static int aaudio_ReopenOutput(_THIS)
{
    struct SDL_PrivateAudioData *private = this->hidden;
    AAudioStream *stream = NULL;
    aaudio_result_t res;

    if (private->stream) {
        ctx.AAudioStream_close(private->stream);
        private->stream = NULL;
    }
    private->disconnected = 0;
    /* The old stream is closed, so no callback is running: start the ring over. */
    SDL_AtomicSet(&private->ringWrite, 0);
    SDL_AtomicSet(&private->ringRead, 0);
    SDL_AtomicSet(&private->primed, 0);

    ctx.AAudioStreamBuilder_setDeviceId(ctx.builder, 0 /* AAUDIO_UNSPECIFIED: default route */);
    ctx.AAudioStreamBuilder_setSampleRate(ctx.builder, this->spec.freq);
    ctx.AAudioStreamBuilder_setChannelCount(ctx.builder, this->spec.channels);
    ctx.AAudioStreamBuilder_setDirection(ctx.builder, AAUDIO_DIRECTION_OUTPUT);
    ctx.AAudioStreamBuilder_setFormat(ctx.builder, this->spec.format == AUDIO_S16SYS ? AAUDIO_FORMAT_PCM_I16 : AAUDIO_FORMAT_PCM_FLOAT);
    ctx.AAudioStreamBuilder_setErrorCallback(ctx.builder, aaudio_errorCallback, private);
    ctx.AAudioStreamBuilder_setDataCallback(ctx.builder, aaudio_dataCallback, private);

    res = ctx.AAudioStreamBuilder_openStream(ctx.builder, &stream);
    if (res != AAUDIO_OK) {
        return -1;
    }
    res = ctx.AAudioStream_requestStart(stream);
    if (res != AAUDIO_OK) {
        ctx.AAudioStream_close(stream);
        return -1;
    }
    aaudio_TuneBuffer(stream, 0);
    private->stream = stream;
    return 0;
}

static void aaudio_PlayDevice(_THIS)
{
    struct SDL_PrivateAudioData *private = this->hidden;
    const Uint8 *src = private->mixbuf;
    int32_t frames = private->mixlen / private->frame_size;
    const int fs = private->frame_size;
    int stalledMs = 0;
    Uint32 lastRead = (Uint32)SDL_AtomicGet(&private->ringRead);
    int seenUnderruns = SDL_AtomicGet(&private->underruns);

    while (frames > 0 && SDL_AtomicGet(&this->enabled)) {
        int failed = 0;

        /* Rebuilding the stream is the only thing that needs the lock here; the ring itself is
         * lock-free, so the game thread (pause/resume/state checks) is never held up by audio. */
        if (private->disconnected || private->stream == NULL) {
            STREAM_LOCK();
            if (private->disconnected || private->stream == NULL) {
                if (aaudio_ReopenOutput(this) < 0) {
                    failed = 1;
                }
            }
            STREAM_UNLOCK();
            lastRead = (Uint32)SDL_AtomicGet(&private->ringRead);
            seenUnderruns = SDL_AtomicGet(&private->underruns);
            if (failed) {
                /* No output right now: drop this buffer and try again with the next one. */
                SDL_Delay(50);
                return;
            }
        }

        /* Under-runs mean the ring is kept too short for this route (Bluetooth needs more):
         * allow it to fill further, one SDL buffer at a time, up to its capacity. */
        {
            int now = SDL_AtomicGet(&private->underruns);
            if (now != seenUnderruns) {
                seenUnderruns = now;
                if (private->limitFrames + (int)this->spec.samples <= private->ringFrames) {
                    private->limitFrames += (int)this->spec.samples;
                }
                STREAM_LOCK();
                if (private->stream) aaudio_TuneBuffer(private->stream, 1);
                STREAM_UNLOCK();
            }
        }

        {
            Uint32 w = (Uint32)SDL_AtomicGet(&private->ringWrite);
            Uint32 r = (Uint32)SDL_AtomicGet(&private->ringRead);
            int32_t fill = (int32_t)(w - r);
            int32_t room = private->limitFrames - fill;
            if (room > 0) {
                int32_t n = frames < room ? frames : room;
                int32_t start = (int32_t)(w % (Uint32)private->ringFrames);
                int32_t first = private->ringFrames - start;
                if (first > n) first = n;
                SDL_memcpy(private->ring + (size_t)start * fs, src, (size_t)first * fs);
                if (n > first) SDL_memcpy(private->ring, src + (size_t)first * fs, (size_t)(n - first) * fs);
                SDL_AtomicSet(&private->ringWrite, (int)(w + (Uint32)n));
                src += (size_t)n * fs;
                frames -= n;
                stalledMs = 0;
                continue;
            }
        }

        /* Ring at its limit: wait for the device to drain it. A device that stops reading for
         * about half a second is rebuilt. */
        SDL_Delay(2);
        {
            Uint32 r = (Uint32)SDL_AtomicGet(&private->ringRead);
            if (r == lastRead) {
                stalledMs += 2;
            } else {
                lastRead = r;
                stalledMs = 0;
            }
        }
        if (stalledMs >= 500) {
            private->disconnected = 1;
            stalledMs = 0;
        }
    }
}

static int aaudio_CaptureFromDevice(_THIS, void *buffer, int buflen)
{
    struct SDL_PrivateAudioData *private = this->hidden;
    aaudio_result_t res;
    int64_t timeoutNanoseconds = 8 * 1000 * 1000; /* 8 ms */
    res = ctx.AAudioStream_read(private->stream, buffer, buflen / private->frame_size, timeoutNanoseconds);
    if (res < 0) {
        LOGI("%s : %s", __func__, ctx.AAudio_convertResultToText(res));
        return -1;
    }
    LOGI("SDL AAudio capture:%d frames, wanted:%d frames", (int)res, buflen / private->frame_size);
    return res * private->frame_size;
}

static void aaudio_Deinitialize(void)
{
    LOGI(__func__);
    if (ctx.handle) {
        if (ctx.builder) {
            aaudio_result_t res;
            res = ctx.AAudioStreamBuilder_delete(ctx.builder);
            if (res != AAUDIO_OK) {
                SDL_SetError("Failed AAudioStreamBuilder_delete %s", ctx.AAudio_convertResultToText(res));
            }
        }
        SDL_UnloadObject(ctx.handle);
    }
    ctx.handle = NULL;
    ctx.builder = NULL;
    LOGI("End AAUDIO %s", SDL_GetError());
}

static SDL_bool aaudio_Init(SDL_AudioDriverImpl *impl)
{
    aaudio_result_t res;
    LOGI(__func__);

    /* AAudio was introduced in Android 8.0, but has reference counting crash issues in that release,
     * so don't use it until 8.1.
     *
     * See https://github.com/google/oboe/issues/40 for more information.
     */
    if (SDL_GetAndroidSDKVersion() < 27) {
        return SDL_FALSE;
    }

    SDL_zero(ctx);

    ctx.handle = SDL_LoadObject(LIB_AAUDIO_SO);
    if (ctx.handle == NULL) {
        LOGI("SDL couldn't find " LIB_AAUDIO_SO);
        goto failure;
    }

    if (aaudio_LoadFunctions(&ctx) < 0) {
        goto failure;
    }

    res = ctx.AAudio_createStreamBuilder(&ctx.builder);
    if (res != AAUDIO_OK) {
        LOGI("SDL Failed AAudio_createStreamBuilder %d", res);
        goto failure;
    }

    if (ctx.builder == NULL) {
        LOGI("SDL Failed AAudio_createStreamBuilder - builder NULL");
        goto failure;
    }

    impl->DetectDevices = Android_DetectDevices;
    impl->Deinitialize = aaudio_Deinitialize;
    impl->OpenDevice = aaudio_OpenDevice;
    impl->CloseDevice = aaudio_CloseDevice;
    impl->PlayDevice = aaudio_PlayDevice;
    impl->GetDeviceBuf = aaudio_GetDeviceBuf;
    impl->CaptureFromDevice = aaudio_CaptureFromDevice;
    impl->AllowsArbitraryDeviceNames = SDL_TRUE;

    /* and the capabilities */
    impl->HasCaptureSupport = SDL_TRUE;
    impl->OnlyHasDefaultOutputDevice = SDL_FALSE;
    impl->OnlyHasDefaultCaptureDevice = SDL_FALSE;

    /* this audio target is available. */
    LOGI("SDL aaudio_Init OK");
    return SDL_TRUE;

failure:
    if (ctx.handle) {
        if (ctx.builder) {
            ctx.AAudioStreamBuilder_delete(ctx.builder);
        }
        SDL_UnloadObject(ctx.handle);
    }
    ctx.handle = NULL;
    ctx.builder = NULL;
    return SDL_FALSE;
}

AudioBootStrap aaudio_bootstrap = {
    "AAudio", "AAudio audio driver", aaudio_Init, SDL_FALSE
};

/* Pause (block) all non already paused audio devices by taking their mixer lock */
void aaudio_PauseDevices(void)
{
    /* TODO: Handle multiple devices? */
    struct SDL_PrivateAudioData *private;
    if (audioDevice != NULL && audioDevice->hidden != NULL) {
        private = (struct SDL_PrivateAudioData *)audioDevice->hidden;

        STREAM_LOCK();
        if (private->stream) {
            aaudio_result_t res = ctx.AAudioStream_requestPause(private->stream);
            if (res != AAUDIO_OK) {
                LOGI("SDL Failed AAudioStream_requestPause %d", res);
                SDL_SetError("%s : %s", __func__, ctx.AAudio_convertResultToText(res));
            }
        }
        STREAM_UNLOCK();

        if (SDL_AtomicGet(&audioDevice->paused)) {
            /* The device is already paused, leave it alone */
            private->resume = SDL_FALSE;
        } else {
            SDL_LockMutex(audioDevice->mixer_lock);
            SDL_AtomicSet(&audioDevice->paused, 1);
            private->resume = SDL_TRUE;
        }
    }

    if (captureDevice != NULL && captureDevice->hidden != NULL) {
        private = (struct SDL_PrivateAudioData *)captureDevice->hidden;

        if (private->stream) {
            /* Pause() isn't implemented for 'capture', use Stop() */
            aaudio_result_t res = ctx.AAudioStream_requestStop(private->stream);
            if (res != AAUDIO_OK) {
                LOGI("SDL Failed AAudioStream_requestStop %d", res);
                SDL_SetError("%s : %s", __func__, ctx.AAudio_convertResultToText(res));
            }
        }

        if (SDL_AtomicGet(&captureDevice->paused)) {
            /* The device is already paused, leave it alone */
            private->resume = SDL_FALSE;
        } else {
            SDL_LockMutex(captureDevice->mixer_lock);
            SDL_AtomicSet(&captureDevice->paused, 1);
            private->resume = SDL_TRUE;
        }
    }
}

/* Resume (unblock) all non already paused audio devices by releasing their mixer lock */
void aaudio_ResumeDevices(void)
{
    /* TODO: Handle multiple devices? */
    struct SDL_PrivateAudioData *private;
    if (audioDevice != NULL && audioDevice->hidden != NULL) {
        private = (struct SDL_PrivateAudioData *)audioDevice->hidden;

        if (private->resume) {
            SDL_AtomicSet(&audioDevice->paused, 0);
            private->resume = SDL_FALSE;
            SDL_UnlockMutex(audioDevice->mixer_lock);
        }

        STREAM_LOCK();
        if (private->stream) {
            aaudio_result_t res = ctx.AAudioStream_requestStart(private->stream);
            if (res != AAUDIO_OK) {
                LOGI("SDL Failed AAudioStream_requestStart %d", res);
                SDL_SetError("%s : %s", __func__, ctx.AAudio_convertResultToText(res));
            }
        }
        STREAM_UNLOCK();
    }

    if (captureDevice != NULL && captureDevice->hidden != NULL) {
        private = (struct SDL_PrivateAudioData *)captureDevice->hidden;

        if (private->resume) {
            SDL_AtomicSet(&captureDevice->paused, 0);
            private->resume = SDL_FALSE;
            SDL_UnlockMutex(captureDevice->mixer_lock);
        }

        STREAM_LOCK();
        if (private->stream) {
            aaudio_result_t res = ctx.AAudioStream_requestStart(private->stream);
            if (res != AAUDIO_OK) {
                LOGI("SDL Failed AAudioStream_requestStart %d", res);
                SDL_SetError("%s : %s", __func__, ctx.AAudio_convertResultToText(res));
            }
        }
        STREAM_UNLOCK();
    }
}

/*
 We can sometimes get into a state where AAudioStream_write() will just block forever until we pause and unpause.
 None of the standard state queries indicate any problem in my testing. And the error callback doesn't actually get called.
 But, AAudioStream_getTimestamp() does return AAUDIO_ERROR_INVALID_STATE
*/
SDL_bool aaudio_DetectBrokenPlayState(void)
{
    struct SDL_PrivateAudioData *private;
    int64_t framePosition, timeNanoseconds;
    aaudio_result_t res;

    if (audioDevice == NULL || !audioDevice->hidden) {
        return SDL_FALSE;
    }

    private = audioDevice->hidden;

    STREAM_LOCK();
    if (private->stream == NULL) {
        STREAM_UNLOCK();
        return SDL_FALSE;
    }
    res = ctx.AAudioStream_getTimestamp(private->stream, CLOCK_MONOTONIC, &framePosition, &timeNanoseconds);
    if (res == AAUDIO_ERROR_INVALID_STATE) {
        aaudio_stream_state_t currentState = ctx.AAudioStream_getState(private->stream);
        /* AAudioStream_getTimestamp() will also return AAUDIO_ERROR_INVALID_STATE while the stream is still initially starting. But we only care if it silently went invalid while playing. */
        if (currentState == AAUDIO_STREAM_STATE_STARTED) {
            STREAM_UNLOCK();
            LOGI("SDL aaudio_DetectBrokenPlayState: detected invalid audio device state: AAudioStream_getTimestamp result=%d, framePosition=%lld, timeNanoseconds=%lld, getState=%d", (int)res, (long long)framePosition, (long long)timeNanoseconds, (int)currentState);
            return SDL_TRUE;
        }
    }
    STREAM_UNLOCK();

    return SDL_FALSE;
}

#endif /* SDL_AUDIO_DRIVER_AAUDIO */

/* vi: set ts=4 sw=4 expandtab: */
