// Read-only isolation checks. No account, token, password or window-title read.
#include <ApplicationServices/ApplicationServices.h>
#include <servers/bootstrap.h>
#include <mach/mach.h>
#include <stdio.h>
#include <string.h>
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
int main(int argc, char **argv) {
    if (argc == 4 && strcmp(argv[1], "--paths") == 0) {
        @autoreleasepool {
            NSString *home = [NSString stringWithUTF8String:argv[2]];
            NSString *temporary = [NSString stringWithUTF8String:argv[3]];
            NSString *support = [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES) firstObject];
            // String comparison only. Do not resolve symlinks or open a path
            // outside the owned scratch tree just to diagnose an OS default.
            BOOL home_ok = [without_trailing_slash(NSHomeDirectory()) isEqualToString:home];
            BOOL support_ok = [without_trailing_slash(support) isEqualToString:[home stringByAppendingPathComponent:@"Library/Application Support"]];
            BOOL temp_ok = [without_trailing_slash(NSTemporaryDirectory()) isEqualToString:temporary];
            printf("{\"foundationHomeIsolated\":%s,\"foundationAppSupportIsolated\":%s,\"foundationTempIsolated\":%s,\"guiSessionInsideSandbox\":%s}\n",
                   home_ok ? "true" : "false", support_ok ? "true" : "false", temp_ok ? "true" : "false", gui_session() ? "true" : "false");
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
