#include "TestGuard.h"

static int is_on = 0;

int test_guard_is_on(void) { return is_on; }

#if defined(__APPLE__)
#include <TargetConditionals.h>
#endif

#if defined(__APPLE__) && TARGET_OS_OSX
#include <sandbox.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mount.h>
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

static void stop(const char *problem) {
    fprintf(stderr, "The tests did not run, because real files could not be blocked. %s\n", problem ? problem : "");
    _exit(1);
}

// The rules above, plus every network drive that is mounted somewhere other than /Volumes.
static char *rules_with_network_drives(void) {
    struct statfs *mounts = NULL;
    // MNT_NOWAIT reads the list macOS already has. It does not ask the drives.
    int count = getmntinfo(&mounts, MNT_NOWAIT);
    if (count <= 0) stop("The mounted drives could not be listed.");

    // Every character of a path can need a backslash.
    size_t size = strlen(rules) + 1 + (size_t)count * (2 * sizeof(mounts->f_mntonname) + 32);
    char *all = malloc(size);
    if (!all) stop("There was no memory for the rules.");
    char *end = stpcpy(all, rules);
    for (int i = 0; i < count; i++) {
        const char *kind = mounts[i].f_fstypename;
        if (mounts[i].f_flags & MNT_LOCAL) continue;
        // Placeholders that macOS keeps for drives that are not mounted, and its own device list.
        if (strcmp(kind, "autofs") == 0 || strcmp(kind, "devfs") == 0) continue;
        end = stpcpy(end, "(deny file* (subpath \"");
        for (const char *c = mounts[i].f_mntonname; *c; c++) {
            if (*c == '"' || *c == '\\') *end++ = '\\';
            *end++ = *c;
        }
        end = stpcpy(end, "\"))");
    }
    return all;
}

// Runs before any test. Without the guard, no test runs at all.
__attribute__((constructor)) static void turn_on(void) {
    char *all = rules_with_network_drives();
    char *problem = NULL;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    int result = sandbox_init(all, 0, &problem);
#pragma clang diagnostic pop
    free(all);
    if (result != 0) stop(problem);
    is_on = 1;
}
#endif
