#ifndef NOTCH_AUDIO_LISTENER_H
#define NOTCH_AUDIO_LISTENER_H

#include <CoreAudio/CoreAudio.h>

typedef struct NotchAudioRegistration NotchAudioRegistration;

// Core Audio requires the identical block and queue at removal.
NotchAudioRegistration * _Nullable NotchAudioObserve(
    AudioObjectID object, const AudioObjectPropertyAddress * _Nonnull address,
    dispatch_queue_t _Nonnull queue, AudioObjectPropertyListenerBlock _Nonnull listener);
void NotchAudioUnobserve(NotchAudioRegistration * _Nonnull registration);

#endif
