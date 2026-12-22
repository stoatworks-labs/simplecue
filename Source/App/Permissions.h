#pragma once

#include <juce_audio_devices/juce_audio_devices.h>

#include "Control/ControlSettings.h"

namespace cp
{

/** Asks macOS for the permissions the features in use need. Does nothing on other systems.

    SimpleCue plays files without any permission, so neither is asked for until its feature
    is on, whether that came from the saved settings or the operator has just done it:

    - Microphone, once the audio device has an input open.
    - Local Network, once the control settings reach other machines.

    Each is asked for once per run. Cheap enough to call from a timer; message thread only.
*/
void askForPermissionsInUse (juce::AudioDeviceManager&, const ControlSettings&);

} // namespace cp
