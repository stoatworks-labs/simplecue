/* See StoatworksPermissions.h. Compile with ARC, and link AVFoundation,
 * ApplicationServices, CoreServices and Foundation.
 *
 * What macOS does, measured on 26.5 with Developer ID signed bundles:
 *
 * - Microphone, camera and Automation under the hardened runtime also need their
 *   entitlement. Without it the request is refused with NO prompt, and the app never
 *   appears in System Settings. This file cannot fix that; the signature has to.
 * - Local Network has no API to read or ask (Apple FB8711182). Using it is what
 *   raises the prompt, and a blocked send fails: EHOSTUNREACH for multicast,
 *   whether the user refused or has not answered. It starts working in the
 *   running process the moment they allow it.
 * - A write to a socket the policy has cut off can raise SIGPIPE, which kills a
 *   process that does not ignore it. Hence SO_NOSIGPIPE.
 */
#import "StoatworksPermissions.h"

#import <AVFoundation/AVFoundation.h>
#import <ApplicationServices/ApplicationServices.h>
#import <CoreServices/CoreServices.h>
#import <Foundation/Foundation.h>
#include <arpa/inet.h>
#include <errno.h>
#include <ifaddrs.h>
#include <net/if.h>
#include <netinet/in.h>
#include <sys/socket.h>
#include <unistd.h>

#pragma clang diagnostic ignored "-Wunguarded-availability"
#pragma clang diagnostic ignored "-Wunguarded-availability-new"
#pragma clang diagnostic ignored "-Wtautological-pointer-compare"

static NSString *swp_name(int kind) {
    switch (kind) {
        case SWP_MICROPHONE: return @"Microphone";
        case SWP_CAMERA: return @"Camera";
        case SWP_SCREEN_RECORDING: return @"Screen Recording";
        case SWP_ACCESSIBILITY: return @"Accessibility";
        case SWP_LOCAL_NETWORK: return @"Local Network";
        case SWP_AUTOMATION: return @"Automation";
    }
    return @"";
}

static NSString *swp_settings_anchor(int kind) {
    switch (kind) {
        case SWP_MICROPHONE: return @"Privacy_Microphone";
        case SWP_CAMERA: return @"Privacy_Camera";
        case SWP_SCREEN_RECORDING: return @"Privacy_ScreenCapture";
        case SWP_ACCESSIBILITY: return @"Privacy_Accessibility";
        case SWP_LOCAL_NETWORK: return @"Privacy_LocalNetwork";
        case SWP_AUTOMATION: return @"Privacy_Automation";
    }
    return @"";
}

/* One byte to a link-local multicast group on the discard port, out of every
 * interface that could reach a device. Any success is access. */
static int swp_local_network(void) {
    struct ifaddrs *all = NULL;
    if (getifaddrs(&all) != 0) return SWP_STATUS_UNKNOWN;
    int blocked = 0, sent = 0;
    for (struct ifaddrs *i = all; i; i = i->ifa_next) {
        if (!i->ifa_addr || i->ifa_addr->sa_family != AF_INET) continue;
        unsigned want = IFF_UP | IFF_RUNNING | IFF_BROADCAST | IFF_MULTICAST;
        if ((i->ifa_flags & want) != want || (i->ifa_flags & IFF_LOOPBACK)) continue;
        int fd = socket(AF_INET, SOCK_DGRAM, 0);
        if (fd < 0) continue;
        int on = 1;
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof on);
        struct in_addr out = ((struct sockaddr_in *)(void *)i->ifa_addr)->sin_addr;
        setsockopt(fd, IPPROTO_IP, IP_MULTICAST_IF, &out, sizeof out);
        struct sockaddr_in to = {0};
        to.sin_len = sizeof to;
        to.sin_family = AF_INET;
        to.sin_port = htons(9);
        to.sin_addr.s_addr = inet_addr("224.0.0.251");
        if (sendto(fd, "", 1, 0, (struct sockaddr *)&to, sizeof to) == 1) sent++;
        else if (errno == EHOSTUNREACH || errno == EPIPE) blocked++;
        close(fd);
    }
    freeifaddrs(all);
    if (sent) return SWP_STATUS_GRANTED;
    return blocked ? SWP_STATUS_DENIED : SWP_STATUS_UNKNOWN;
}

static int swp_media(AVMediaType type) {
    if (![AVCaptureDevice respondsToSelector:@selector(authorizationStatusForMediaType:)])
        return SWP_STATUS_GRANTED;
    switch ([AVCaptureDevice authorizationStatusForMediaType:type]) {
        case AVAuthorizationStatusAuthorized: return SWP_STATUS_GRANTED;
        case AVAuthorizationStatusNotDetermined: return SWP_STATUS_UNDETERMINED;
        default: return SWP_STATUS_DENIED;
    }
}

/* May block for as long as the prompt is up when `ask` is set. */
static int swp_automation(NSString *target, BOOL ask) {
    if (&AEDeterminePermissionToAutomateTarget == NULL || target.length == 0)
        return SWP_STATUS_UNKNOWN;
    NSAppleEventDescriptor *d =
        [NSAppleEventDescriptor descriptorWithBundleIdentifier:target];
    OSStatus s = AEDeterminePermissionToAutomateTarget(d.aeDesc, typeWildCard, typeWildCard, ask);
    if (s == noErr) return SWP_STATUS_GRANTED;
    if (s == errAEEventNotPermitted) return SWP_STATUS_DENIED;
    if (s == -1744 /* errAEEventWouldRequireUserConsent */) return SWP_STATUS_UNDETERMINED;
    return SWP_STATUS_UNKNOWN; /* procNotFound: it is not running */
}

static int swp_state(int kind, NSString *target) {
    switch (kind) {
        case SWP_MICROPHONE: return swp_media(AVMediaTypeAudio);
        case SWP_CAMERA: return swp_media(AVMediaTypeVideo);
        case SWP_SCREEN_RECORDING:
            if (&CGPreflightScreenCaptureAccess == NULL) return SWP_STATUS_GRANTED;
            return CGPreflightScreenCaptureAccess() ? SWP_STATUS_GRANTED : SWP_STATUS_DENIED;
        case SWP_ACCESSIBILITY:
            return AXIsProcessTrusted() ? SWP_STATUS_GRANTED : SWP_STATUS_DENIED;
        case SWP_LOCAL_NETWORK: return swp_local_network();
        case SWP_AUTOMATION: return swp_automation(target, NO);
    }
    return SWP_STATUS_UNKNOWN;
}

int swp_status(int kind, const char *target) {
    @autoreleasepool {
        return swp_state(kind, target ? @(target) : nil);
    }
}

/* ---- asking ---- */

static NSString *swp_key(NSString *what, int kind, NSString *target) {
    NSString *k = [NSString stringWithFormat:@"StoatworksPermissions.%@.%@", what, swp_name(kind)];
    return target ? [k stringByAppendingFormat:@".%@", target] : k;
}

static BOOL swp_flag(NSString *key) {
    return [NSUserDefaults.standardUserDefaults boolForKey:key];
}

static void swp_set_flag(NSString *key) {
    [NSUserDefaults.standardUserDefaults setBool:YES forKey:key];
}

static NSString *swp_app_name(void) {
    NSBundle *b = NSBundle.mainBundle;
    NSString *n = [b objectForInfoDictionaryKey:@"CFBundleDisplayName"];
    if (n.length == 0) n = [b objectForInfoDictionaryKey:@"CFBundleName"];
    return n.length ? n : NSProcessInfo.processInfo.processName;
}

/* macOS asks once and never again, so a permission that is off needs pointing at.
 * CFUserNotification because it needs no main thread and no UI toolkit; it goes
 * away by itself if the permission is turned on while it is up. */
static void swp_remind(int kind, NSString *why, NSString *target, NSString *target_name) {
    NSString *muted = swp_key(@"muted", kind, target);
    if (swp_flag(muted)) return;
    NSString *app = swp_app_name();
    NSString *title, *where;
    if (kind == SWP_AUTOMATION) {
        title = [NSString stringWithFormat:@"%@ is not allowed to control %@", app, target_name];
        where = [NSString stringWithFormat:@"Turn on %@ under %@ in System Settings > Privacy & "
                                           @"Security > Automation.", target_name, app];
    } else {
        title = [NSString stringWithFormat:@"%@ does not have %@ access", app, swp_name(kind)];
        where = [NSString stringWithFormat:@"Turn on %@ in System Settings > Privacy & Security > "
                                           @"%@.", app, swp_name(kind)];
    }
    if (kind == SWP_SCREEN_RECORDING)
        where = [where stringByAppendingFormat:@" Then quit and reopen %@.", app];

    NSDictionary *d = @{
        (__bridge NSString *)kCFUserNotificationAlertHeaderKey : title,
        (__bridge NSString *)kCFUserNotificationAlertMessageKey :
            [NSString stringWithFormat:@"%@\n\n%@", why, where],
        (__bridge NSString *)kCFUserNotificationDefaultButtonTitleKey : @"Open System Settings",
        (__bridge NSString *)kCFUserNotificationAlternateButtonTitleKey : @"Not Now",
        (__bridge NSString *)kCFUserNotificationCheckBoxTitlesKey : @[ @"Don’t remind me again" ],
    };
    SInt32 err = 0;
    CFUserNotificationRef n = CFUserNotificationCreate(
        NULL, 0, kCFUserNotificationNoteAlertLevel, &err, (__bridge CFDictionaryRef)d);
    if (!n) return;
    CFOptionFlags r = 0;
    while (CFUserNotificationReceiveResponse(n, 1.0, &r) != 0) {
        if (swp_state(kind, target) == SWP_STATUS_GRANTED) {
            CFUserNotificationCancel(n);
            CFRelease(n);
            return;
        }
    }
    CFRelease(n);
    if (r & CFUserNotificationCheckBoxChecked(0)) swp_set_flag(muted);
    if ((r & 0x3) == kCFUserNotificationDefaultResponse) {
        NSString *u = [@"x-apple.systempreferences:com.apple.preference.security?"
            stringByAppendingString:swp_settings_anchor(kind)];
        LSOpenCFURLRef((__bridge CFURLRef)[NSURL URLWithString:u], NULL);
    }
}

static void swp_ask_media(int kind, NSString *why) {
    AVMediaType type = kind == SWP_MICROPHONE ? AVMediaTypeAudio : AVMediaTypeVideo;
    int s = swp_media(type);
    if (s == SWP_STATUS_UNDETERMINED) {
        /* Without its usage string macOS kills the process for asking. */
        NSString *k = kind == SWP_MICROPHONE ? @"NSMicrophoneUsageDescription"
                                             : @"NSCameraUsageDescription";
        if (![NSBundle.mainBundle objectForInfoDictionaryKey:k]) {
            NSLog(@"permissions: %@ is missing from Info.plist, not asking", k);
            return;
        }
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        [AVCaptureDevice requestAccessForMediaType:type
                                 completionHandler:^(__unused BOOL ok) {
                                     dispatch_semaphore_signal(done);
                                 }];
        dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
        return; /* they have just answered; do not argue with it */
    }
    if (s == SWP_STATUS_DENIED) swp_remind(kind, why, nil, nil);
}

/* For the kinds whose "never asked" and "refused" look the same from here:
 * the system's own prompt the first time, ours after that. */
static void swp_ask_once(int kind, NSString *why) {
    if (swp_state(kind, nil) != SWP_STATUS_DENIED) return;
    NSString *asked = swp_key(@"asked", kind, nil);
    if (swp_flag(asked)) {
        swp_remind(kind, why, nil, nil);
        return;
    }
    swp_set_flag(asked);
    if (kind == SWP_SCREEN_RECORDING) {
        if (&CGRequestScreenCaptureAccess != NULL) CGRequestScreenCaptureAccess();
    } else {
        NSDictionary *o = @{(__bridge NSString *)kAXTrustedCheckOptionPrompt : @YES};
        AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)o);
    }
}

static void swp_ask_local_network(NSString *why) {
    int s;
    /* No network yet: plugging one in later is the first chance to ask. */
    while ((s = swp_local_network()) == SWP_STATUS_UNKNOWN) sleep(5);
    if (s == SWP_STATUS_GRANTED) return;
    /* That attempt raised the system's prompt, if it has never been answered. */
    NSString *asked = swp_key(@"asked", SWP_LOCAL_NETWORK, nil);
    if (!swp_flag(asked)) {
        swp_set_flag(asked);
        return;
    }
    sleep(3); /* a new process can be blocked for a moment before its rule loads */
    if (swp_local_network() == SWP_STATUS_DENIED) swp_remind(SWP_LOCAL_NETWORK, why, nil, nil);
}

/* macOS only answers for an app that is running, so wait until it is. */
static void swp_ask_automation(NSString *why, NSString *target, NSString *target_name) {
    int s;
    while ((s = swp_automation(target, NO)) == SWP_STATUS_UNKNOWN) sleep(5);
    if (s == SWP_STATUS_UNDETERMINED) swp_automation(target, YES);
    else if (s == SWP_STATUS_DENIED) swp_remind(SWP_AUTOMATION, why, target, target_name);
}

void swp_check_at_launch(const swp_request *requests, int count) {
    @autoreleasepool {
        if (getenv("STOATWORKS_SKIP_PERMISSIONS")) return;
        /* Outside a bundle the permission belongs to Terminal, or whatever ran us. */
        if (!NSBundle.mainBundle.bundleIdentifier ||
            ![NSBundle.mainBundle.bundlePath hasSuffix:@".app"]) return;

        NSMutableArray<dispatch_block_t> *first = [NSMutableArray array];
        for (int i = 0; i < count; i++) {
            int kind = requests[i].kind;
            NSString *why = @(requests[i].why ? requests[i].why : "");
            NSString *target = requests[i].target ? @(requests[i].target) : nil;
            NSString *name = requests[i].target_name ? @(requests[i].target_name) : target;
            dispatch_block_t slow = nil;
            if (kind == SWP_MICROPHONE || kind == SWP_CAMERA)
                [first addObject:^{ swp_ask_media(kind, why); }];
            else if (kind == SWP_SCREEN_RECORDING || kind == SWP_ACCESSIBILITY)
                [first addObject:^{ swp_ask_once(kind, why); }];
            /* These two can wait indefinitely, so each has its own thread. */
            else if (kind == SWP_LOCAL_NETWORK) slow = ^{ swp_ask_local_network(why); };
            else if (kind == SWP_AUTOMATION) slow = ^{ swp_ask_automation(why, target, name); };
            if (slow) [NSThread detachNewThreadWithBlock:^{ @autoreleasepool { slow(); } }];
        }
        if (first.count)
            [NSThread detachNewThreadWithBlock:^{
                for (dispatch_block_t b in first) @autoreleasepool { b(); }
            }];
    }
}
