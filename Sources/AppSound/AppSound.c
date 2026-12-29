#include "AppSound.h"
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

struct AppSound {
    _Atomic(float) gain;
    _Atomic(uint64_t) count;
    /// Where the last piece ended. Only the sound thread uses it.
    float current;
    UInt32 left, right;
};

AppSoundRef AppSoundCreate(float gain, UInt32 left, UInt32 right) {
    AppSoundRef sound = calloc(1, sizeof(struct AppSound));
    atomic_init(&sound->gain, gain);
    atomic_init(&sound->count, 0);
    sound->current = gain;
    sound->left = left;
    sound->right = right;
    return sound;
}

void AppSoundRelease(AppSoundRef sound) { free(sound); }
void AppSoundSetGain(AppSoundRef sound, float gain) { atomic_store_explicit(&sound->gain, gain, memory_order_relaxed); }
uint64_t AppSoundCount(AppSoundRef sound) { return atomic_load_explicit(&sound->count, memory_order_relaxed); }

OSStatus AppSoundMove(AudioObjectID device, const AudioTimeStamp *now, const AudioBufferList *input, const AudioTimeStamp *inputTime,
                      AudioBufferList *output, const AudioTimeStamp *outputTime, void *client) {
    AppSoundRef sound = client;
    atomic_fetch_add_explicit(&sound->count, 1, memory_order_relaxed);
    const float from = sound->current, to = atomic_load_explicit(&sound->gain, memory_order_relaxed);
    sound->current = to;

    UInt32 channels = 0;
    for (UInt32 i = 0; i < output->mNumberBuffers; i++) {
        channels += output->mBuffers[i].mNumberChannels;
        if (output->mBuffers[i].mData) memset(output->mBuffers[i].mData, 0, output->mBuffers[i].mDataByteSize);
    }

    // The microphones of the device come first, the sound of the app is always the last input.
    const AudioBuffer *app = input->mNumberBuffers ? &input->mBuffers[input->mNumberBuffers - 1] : NULL;
    if (!app || !app->mData || !app->mNumberChannels) return kAudioHardwareNoError;
    const UInt32 width = app->mNumberChannels, frames = app->mDataByteSize / (width * sizeof(float));
    if (!frames) return kAudioHardwareNoError;
    const float *left = app->mData, *right = left + (width > 1 ? 1 : 0);
    const float step = (to - from) / frames;

    UInt32 first = 0; // the number of the first channel in the buffer
    for (UInt32 i = 0; i < output->mNumberBuffers; i++) {
        const AudioBuffer *buffer = &output->mBuffers[i];
        const UInt32 n = buffer->mNumberChannels;
        float *target = buffer->mData;
        const UInt32 room = n ? buffer->mDataByteSize / (n * sizeof(float)) : 0, count = frames < room ? frames : room;
        for (UInt32 c = 0; target && c < n; c++) {
            if (channels == 1) {
                // Headphones during a call have a single channel.
                for (UInt32 f = 0; f < count; f++) target[f] = (left[f * width] + right[f * width]) * 0.5f * (from + step * (f + 1));
            } else if (first + c == sound->left || first + c == sound->right) {
                const float *source = first + c == sound->left ? left : right;
                for (UInt32 f = 0; f < count; f++) target[f * n + c] = source[f * width] * (from + step * (f + 1));
            }
        }
        first += n;
    }
    return kAudioHardwareNoError;
}
