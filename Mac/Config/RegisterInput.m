#import <Carbon/Carbon.h>
#import <Foundation/Foundation.h>

// Only touch our installed source. The user decides when to switch to it.
static NSString *const bundleID = @"com.shuishui.inputmethod.Shuishui";
static NSString *const modeID = @"com.shuishui.inputmethod.Shuishui.Hans";

static id property(id source, CFStringRef key) {
    return (__bridge id)TISGetInputSourceProperty((__bridge TISInputSourceRef)source, key);
}

static id findSource(NSString *identifier, BOOL includeDisabled) {
    NSDictionary *filter = @{(__bridge NSString *)kTISPropertyBundleID : bundleID};
    NSArray *sources = CFBridgingRelease(TISCreateInputSourceList((__bridge CFDictionaryRef)filter, includeDisabled));
    for (id source in sources) {
        if ([property(source, kTISPropertyInputSourceID) isEqual:identifier]) return source;
    }
    return nil;
}

static BOOL enabled(id source) {
    return source && [property(source, kTISPropertyInputSourceIsEnabled) boolValue];
}

static BOOL ready(void) {
    id mode = findSource(modeID, NO);
    return enabled(findSource(bundleID, NO)) && enabled(mode)
        && [property(mode, kTISPropertyInputSourceIsSelectCapable) boolValue];
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        BOOL check = argc == 2 && strcmp(argv[1], "--check") == 0;
        if (argc != 1 && !check) return 2;
        NSURL *url = [NSURL fileURLWithPath:[@"~/Library/Input Methods/ShuiShuiMac.app" stringByExpandingTildeInPath] isDirectory:YES];
        if (![[NSBundle bundleWithURL:url].bundleIdentifier isEqual:bundleID]) {
            fprintf(stderr, "当前用户目录未安装睡睡输入法。\n");
            return 1;
        }
        if (!check && (!findSource(bundleID, YES) || !findSource(modeID, YES))) {
            OSStatus result = TISRegisterInputSource((__bridge CFURLRef)url);
            if (result) fprintf(stderr, "注册返回 %d\n", (int)result);
        }
        // Enabling a child alone leaves an invisible keyboard when its parent is disabled.
        for (NSString *identifier in @[bundleID, modeID]) {
            id source = findSource(identifier, YES);
            if (!source) {
                fprintf(stderr, "macOS 尚未识别 %s\n", identifier.UTF8String);
                return 1;
            }
            if (!check && !enabled(source)) {
                OSStatus status = TISEnableInputSource((__bridge TISInputSourceRef)source);
                if (status) {
                    fprintf(stderr, "无法启用 %s (%d)\n", identifier.UTF8String, (int)status);
                    return 1;
                }
            }
        }
        if (!ready()) {
            if (check) fprintf(stderr, "睡睡未出现在已启用的输入源列表中。\n");
            return 1;
        }
        printf("睡睡输入法已启用，可从菜单栏切换。\n");
        return 0;
    }
}
