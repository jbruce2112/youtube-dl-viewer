#include "TestGuard.h"

static int is_on = 0;

int test_guard_is_on(void) { return is_on; }

#if defined(__APPLE__)
#include <TargetConditionals.h>
#endif

#if defined(__APPLE__) && TARGET_OS_OSX
#include <sandbox.h>
#include <stdio.h>
#include <unistd.h>

// The media drive mounts under /Volumes, and the index server is another machine on the network. macOS refuses both to
// this process and to everything it starts, such as ffmpeg, so a test can't reach a real video even by mistake.
// scripts/test-ios.sh has the same rules for the server it starts.
static const char *rules =
    "(version 1)"
    "(allow default)"
    "(deny file* (subpath \"/Volumes\") (subpath \"/System/Volumes/Data/Volumes\"))"
    "(deny network-outbound (remote ip \"*:*\"))"
    "(allow network-outbound (remote ip \"localhost:*\"))";

// Runs before any test. Without the guard, no test runs at all.
__attribute__((constructor)) static void turn_on(void) {
    char *problem = NULL;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    int result = sandbox_init(rules, 0, &problem);
#pragma clang diagnostic pop
    if (result != 0) {
        fprintf(stderr, "The tests did not run, because real files could not be blocked. %s\n", problem ? problem : "");
        _exit(1);
    }
    is_on = 1;
}
#endif
