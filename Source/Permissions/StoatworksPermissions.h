/* Ask macOS for the permissions an app needs, once, when it starts.
 *
 * Master copy: stoatworks-labs/av-launcher, src-tauri/crates/permissions/native.
 * The copies in other repos are verbatim; change it there first.
 */
#ifndef STOATWORKS_PERMISSIONS_H
#define STOATWORKS_PERMISSIONS_H

#ifdef __cplusplus
extern "C" {
#endif

enum {
    SWP_MICROPHONE = 1,
    SWP_CAMERA = 2,
    SWP_SCREEN_RECORDING = 3,
    SWP_ACCESSIBILITY = 4,
    SWP_LOCAL_NETWORK = 5,
    SWP_AUTOMATION = 6
};

enum {
    SWP_STATUS_UNKNOWN = 0, /* cannot be told: no network up, target not running, old macOS */
    SWP_STATUS_GRANTED = 1,
    SWP_STATUS_DENIED = 2,      /* refused, or (screen, accessibility, network) not granted yet */
    SWP_STATUS_UNDETERMINED = 3 /* never asked: asking will show the prompt */
};

typedef struct {
    int kind;
    /* One sentence, shown if the permission is off: what does not work without it. */
    const char *why;
    /* SWP_AUTOMATION only: the bundle identifier and the name of the app to control. */
    const char *target;
    const char *target_name;
} swp_request;

/* Check each permission and ask for the ones that are missing. Returns at once;
 * the work happens on a thread of its own, one prompt at a time. Does nothing in
 * a process that is not an app bundle, or with STOATWORKS_SKIP_PERMISSIONS set. */
void swp_check_at_launch(const swp_request *requests, int count);

/* The state now, without asking. `target` is for SWP_AUTOMATION, else NULL.
 * SWP_LOCAL_NETWORK is the exception: it has to use the network to find out, so
 * the first call in an app that was never asked does raise the prompt. */
int swp_status(int kind, const char *target);

#ifdef __cplusplus
}
#endif
#endif
