#include "App/Permissions.h"

#if JUCE_MAC
 #include "Permissions/StoatworksPermissions.h"
#endif

namespace cp
{

void askForPermissionsInUse (juce::AudioDeviceManager& devices, const ControlSettings& control)
{
   #if JUCE_MAC
    static bool askedMicrophone = false, askedNetwork = false;

    const auto ask = [] (int kind, const char* why)
    {
        const swp_request request { kind, why, nullptr, nullptr };
        swp_check_at_launch (&request, 1);
    };

    if (! askedMicrophone)
    {
        if (auto* device = devices.getCurrentAudioDevice();
            device != nullptr && ! device->getActiveInputChannels().isZero())
        {
            askedMicrophone = true;
            ask (SWP_MICROPHONE, "Without it, the device inputs you turned on in Audio setup are silent.");
        }
    }

    if (! askedNetwork && control.reachesOtherMachines())
    {
        askedNetwork = true;
        ask (SWP_LOCAL_NETWORK, "Without it, SimpleCue cannot send OSC to other machines or hear Art-Net and sACN.");
    }
   #else
    juce::ignoreUnused (devices, control);
   #endif
}

} // namespace cp
