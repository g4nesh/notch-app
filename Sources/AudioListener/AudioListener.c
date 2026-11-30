#include "AudioListener.h"
#include <Block.h>
#include <stdlib.h>

struct NotchAudioRegistration {
    AudioObjectID object;
    AudioObjectPropertyAddress address;
    dispatch_queue_t queue;
    AudioObjectPropertyListenerBlock block;
};

NotchAudioRegistration *NotchAudioObserve(AudioObjectID object, const AudioObjectPropertyAddress *address,
                                         dispatch_queue_t queue, AudioObjectPropertyListenerBlock listener) {
    NotchAudioRegistration *registration = calloc(1, sizeof(*registration));
    if (!registration) return NULL;
    registration->object = object;
    registration->address = *address;
    registration->queue = queue;
    registration->block = Block_copy(listener);
    dispatch_retain(queue);
    OSStatus status = AudioObjectAddPropertyListenerBlock(object, address, queue, registration->block);
    if (status == noErr) return registration;

    dispatch_release(queue);
    Block_release(registration->block);
    free(registration);
    return NULL;
}

void NotchAudioUnobserve(NotchAudioRegistration *registration) {
    AudioObjectRemovePropertyListenerBlock(registration->object, &registration->address,
                                           registration->queue, registration->block);
    dispatch_release(registration->queue);
    Block_release(registration->block);
    free(registration);
}
