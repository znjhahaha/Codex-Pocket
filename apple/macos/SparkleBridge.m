#import <AppKit/AppKit.h>

// Public Sparkle 2 Objective-C ABI. Load the signed embedded framework at run
// time so unsigned compile/test builds can run without a release feed or keys.
@protocol PocketUpdater
@property BOOL automaticallyChecksForUpdates;
@property BOOL automaticallyDownloadsUpdates;
@end
@protocol PocketUpdaterController
- (instancetype)initWithStartingUpdater:(BOOL)start updaterDelegate:(id)delegate userDriverDelegate:(id)driver;
- (void)checkForUpdates:(id)sender;
@property(readonly) id<PocketUpdater> updater;
@end
static id<PocketUpdaterController> controller;

int pocket_sparkle_start(void) {
    NSCAssert([NSThread isMainThread], @"Sparkle must start on the main thread");
    if (controller) return 0;
    NSBundle *app = NSBundle.mainBundle;
    NSString *feed = [app objectForInfoDictionaryKey:@"SUFeedURL"];
    NSString *key = [app objectForInfoDictionaryKey:@"SUPublicEDKey"];
    if (![feed isKindOfClass:NSString.class] || ![feed hasPrefix:@"https://"] ||
        ![key isKindOfClass:NSString.class] || key.length == 0) return 1;
    NSBundle *framework = [NSBundle bundleWithPath:[app.privateFrameworksPath stringByAppendingPathComponent:@"Sparkle.framework"]];
    if (![framework load]) return 2;
    Class klass = NSClassFromString(@"SPUStandardUpdaterController");
    if (!klass) return 3;
    controller = [(id<PocketUpdaterController>)[klass alloc] initWithStartingUpdater:YES updaterDelegate:nil userDriverDelegate:nil];
    return controller ? 0 : 4;
}
int pocket_sparkle_check(void) {
    if (pocket_sparkle_start() != 0) return 1;
    [controller checkForUpdates:nil]; return 0;
}
int pocket_sparkle_automatic(int enabled) {
    if (pocket_sparkle_start() != 0) return 1;
    controller.updater.automaticallyChecksForUpdates = enabled != 0;
    controller.updater.automaticallyDownloadsUpdates = enabled != 0;
    return 0;
}
int pocket_sparkle_enabled(void) {
    return controller && controller.updater.automaticallyChecksForUpdates;
}
