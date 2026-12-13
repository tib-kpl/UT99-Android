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

#ifndef _SDL_aaudio_h
#define _SDL_aaudio_h

#include "../SDL_sysaudio.h"
#include <stdbool.h>
#include <aaudio/AAudio.h>

/* Hidden "this" pointer for the audio functions */
#define _THIS SDL_AudioDevice *this

struct SDL_PrivateAudioData
{
    AAudioStream *stream;

    /* Raw mixing buffer */
    Uint8 *mixbuf;
    int mixlen;
    int frame_size;

    /* Resume device if it was paused automatically */
    int resume;

    /* Set by the error callback when the output route went away (Bluetooth, USB, ...) */
    volatile int disconnected;

    /* Output ring between the SDL audio thread (producer) and AAudio's data callback (consumer).
     * The stream runs in callback mode: that is what lets Android give it the low-latency path
     * (a blocking-write stream is refused the fast path and gets ~280 ms of buffering). The
     * counters only ever grow and are compared as unsigned values. */
    Uint8 *ring;
    int ringFrames;          /* capacity */
    int limitFrames;         /* how full the producer may keep the ring; grows on under-runs */
    SDL_atomic_t ringWrite;
    SDL_atomic_t ringRead;
    SDL_atomic_t underruns;
    SDL_atomic_t primed;
};

void aaudio_ResumeDevices(void);
void aaudio_PauseDevices(void);
SDL_bool aaudio_DetectBrokenPlayState(void);

#endif /* _SDL_aaudio_h */

/* vi: set ts=4 sw=4 expandtab: */
