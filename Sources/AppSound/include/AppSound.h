#ifndef APP_SOUND_H
#define APP_SOUND_H

#include <CoreAudio/AudioHardware.h>

CF_ASSUME_NONNULL_BEGIN

/// The sound of one app on its way to a device. macOS asks for the next piece on a thread that must never wait,
/// so this part is plain C: it allocates nothing and locks nothing.
typedef struct AppSound *AppSoundRef;

/// `left` and `right` are the channels of the device that play stereo, counted from 0.
AppSoundRef AppSoundCreate(float gain, UInt32 left, UInt32 right);
void AppSoundRelease(AppSoundRef sound);

/// What the sound is multiplied with. It gets there within the next piece, so there is no click.
void AppSoundSetGain(AppSoundRef sound, float gain);
/// How many pieces were moved so far.
uint64_t AppSoundCount(AppSoundRef sound);

/// For `AudioDeviceCreateIOProcID`, with the sound as its client data.
OSStatus AppSoundMove(AudioObjectID device, const AudioTimeStamp *now, const AudioBufferList *input, const AudioTimeStamp *inputTime,
                      AudioBufferList *output, const AudioTimeStamp *outputTime, void *_Nullable sound);

CF_ASSUME_NONNULL_END

#endif
