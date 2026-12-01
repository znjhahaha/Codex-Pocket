// Read-only isolation checks. No account, token, password or window-title read.
#include <ApplicationServices/ApplicationServices.h>
#include <servers/bootstrap.h>
#include <mach/mach.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#import <Foundation/Foundation.h>

static int gui_session(void) {
    CFDictionaryRef session = CGSessionCopyCurrentDictionary();
    if (!session) return 0;
    CFTypeRef ready = CFDictionaryGetValue(session, CFSTR("kCGSessionLoginDoneKey"));
    int result = ready && CFGetTypeID(ready) == CFBooleanGetTypeID() && CFBooleanGetValue(ready);
    CFRelease(session);
    return result;
}
static NSString *without_trailing_slash(NSString *path) {
    while (path.length > 1 && [path hasSuffix:@"/"]) {
        path = [path substringToIndex:path.length - 1];
    }
    return path;
}
static const char *path_location(NSString *actual, NSString *expected) {
    if (!actual || actual.length == 0) return "unavailable";
    actual = without_trailing_slash(actual);
    if ([actual isEqualToString:expected]) return "expected";
    // Only recognize the system /tmp alias lexically. No filesystem lookup,
    // symlink resolution, '~' expansion or user-directory access is needed.
    if ([expected hasPrefix:@"/private/tmp/"] &&
        [actual isEqualToString:[expected substringFromIndex:8]]) return "tmp_alias";
    return "other";
}
static int environment_matches(const char *name, const char *expected) {
    const char *value = getenv(name);
    return value && strcmp(value, expected) == 0;
}
static int path_classifier_tests(void) {
    NSString *expected = @"/private/tmp/probe/home";
    return strcmp(path_location(expected, expected), "expected") == 0 &&
        strcmp(path_location(@"/private/tmp/probe/home/", expected), "expected") == 0 &&
        strcmp(path_location(@"/tmp/probe/home", expected), "tmp_alias") == 0 &&
        strcmp(path_location(@"/tmp/probe/home-other", expected), "other") == 0 &&
        strcmp(path_location(@"/Users/fixture", expected), "other") == 0 &&
        strcmp(path_location(@"/private/var/folders/fixture", expected), "other") == 0 &&
        strcmp(path_location(@"/tmp/probe/../home", expected), "other") == 0 &&
        strcmp(path_location(@"", expected), "unavailable") == 0 &&
        strcmp(path_location(nil, expected), "unavailable") == 0;
}
int main(int argc, char **argv) {
    if (argc == 2 && strcmp(argv[1], "--self-test") == 0) {
        @autoreleasepool { return path_classifier_tests() ? 0 : 1; }
    }
    if (argc == 4 && strcmp(argv[1], "--paths") == 0) {
        @autoreleasepool {
            NSString *home = [NSString stringWithUTF8String:argv[2]];
            NSString *temporary = [NSString stringWithUTF8String:argv[3]];
            NSString *support = [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES) firstObject];
            // String comparison only. Do not resolve symlinks or open a path
            // outside the owned scratch tree just to diagnose an OS default.
            const char *home_location = path_location(NSHomeDirectory(), home);
            const char *support_location = path_location(support, [home stringByAppendingPathComponent:@"Library/Application Support"]);
            const char *temp_location = path_location(NSTemporaryDirectory(), temporary);
            printf("{\"foundationHomeIsolated\":%s,\"foundationAppSupportIsolated\":%s,\"foundationTempIsolated\":%s,\"guiSessionInsideSandbox\":%s,"
                   "\"foundationHomeLocation\":\"%s\",\"foundationAppSupportLocation\":\"%s\",\"foundationTempLocation\":\"%s\","
                   "\"homeEnvironmentMatches\":%s,\"fixedHomeEnvironmentMatches\":%s,\"tempEnvironmentMatches\":%s,\"chromiumTempEnvironmentMatches\":%s,\"setugid\":%s}\n",
                   strcmp(home_location, "expected") == 0 ? "true" : "false",
                   strcmp(support_location, "expected") == 0 ? "true" : "false",
                   strcmp(temp_location, "expected") == 0 ? "true" : "false", gui_session() ? "true" : "false",
                   home_location, support_location, temp_location,
                   environment_matches("HOME", argv[2]) ? "true" : "false",
                   environment_matches("CFFIXED_USER_HOME", argv[2]) ? "true" : "false",
                   environment_matches("TMPDIR", argv[3]) ? "true" : "false",
                   environment_matches("MAC_CHROMIUM_TMPDIR", argv[3]) ? "true" : "false", issetugid() ? "true" : "false");
        }
        return 0;
    }
    if (argc == 2 && strcmp(argv[1], "--gui") == 0) {
        printf("{\"guiSession\":%s}\n", gui_session() ? "true" : "false");
        return 0;
    }
    if (argc != 3) return 2;
    FILE *denied = fopen(argv[1], "r");
    FILE *allowed = fopen(argv[2], "r");
    int ok = !denied && allowed;
    if (denied) fclose(denied);
    if (allowed) fclose(allowed);
    // Looking up a port does not send a request to the service.
    const char *names[] = {"com.apple.securityd", "com.apple.securityd.xpc",
        "com.apple.SecurityServer", "com.apple.secd", "com.apple.accountsd",
        "com.apple.akd", "com.apple.cfprefsd.agent"};
    for (unsigned i = 0; i < sizeof(names) / sizeof(names[0]); ++i) {
        mach_port_t port = MACH_PORT_NULL;
        if (bootstrap_look_up(bootstrap_port, names[i], &port) == KERN_SUCCESS) {
            ok = 0;
            mach_port_deallocate(mach_task_self(), port);
        }
    }
    puts(ok ? "{\"isolationVerified\":true}" : "{\"isolationVerified\":false}");
    return ok ? 0 : 1;
}
