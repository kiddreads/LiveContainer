#import "LCBuiltInJIT.h"
#import "LCSharedUtils.h"
#import "utils.h"
#import <dlfcn.h>
#import <sys/utsname.h>

// JITEnablerType.BuiltIn in LCSettingsView.swift
static const NSInteger LCBuiltInJITEnablerType = 7;
static NSString *const LCBuiltInJITExpected = @"LCBuiltInJITExpected";

static BOOL LCProcessIsDebugged(void) {
    int flags = 0;
    csops(getpid(), 0, &flags, sizeof(flags));
    return (flags & CS_DEBUGGED) != 0;
}

static void LCBuiltInJITLogLine(void *context, int32_t level, const char *message) {
    // JITKit never puts pairing file contents in these
    if (message) NSLog(@"[BuiltInJIT] %s", message);
}

@implementation LCBuiltInJIT

+ (NSUserDefaults *)sharedSettings {
    return [[NSUserDefaults alloc] initWithSuiteName:[LCSharedUtils appGroupID]];
}

+ (BOOL)isSelected {
    return [self.sharedSettings integerForKey:@"LCJITEnablerType"] == LCBuiltInJITEnablerType;
}

+ (NSString *)libraryPath {
    NSString *bundlePath = NSBundle.mainBundle.bundlePath;
    if ([bundlePath hasSuffix:@".appex"]) {
        bundlePath = bundlePath.stringByDeletingLastPathComponent.stringByDeletingLastPathComponent;
    }
    return [bundlePath stringByAppendingPathComponent:@"Frameworks/libblockintouch_jit.dylib"];
}

+ (BOOL)isIncluded {
    return [NSFileManager.defaultManager fileExistsAtPath:self.libraryPath];
}

+ (BOOL)hasTXM {
    struct utsname system;
    uname(&system);
    NSString *model = @(system.machine);
    if (@available(iOS 27.0, *)) {
        return ![model isEqualToString:@"iPad8,11"] && ![model isEqualToString:@"iPad8,12"];
    }
    if (@available(iOS 26.0, *)) {
        int major = 0, minor = 0;
        if (sscanf(system.machine, "iPhone%d,%d", &major, &minor) == 2) {
            return major > 14 || (major == 14 && minor >= 2);
        }
        if (sscanf(system.machine, "iPad%d,%d", &major, &minor) == 2) {
            return major > 14 || (major == 14 && minor >= 5);
        }
    }
    return NO;
}

+ (NSString *)homePath {
    // the guest's HOME replaces HOME later on; LC_HOME_PATH stays LiveContainer's
    const char *home = getenv("LC_HOME_PATH") ?: getenv("HOME");
    return @(home);
}

+ (NSString *)directory {
    return [self.homePath stringByAppendingPathComponent:@"Library/Application Support/BuiltInJIT"];
}

+ (NSString *)ownPairingPath {
    return [self.directory stringByAppendingPathComponent:@"pairing.plist"];
}

+ (NSString *)pairingPath {
    NSFileManager *fm = NSFileManager.defaultManager;
    if ([fm fileExistsAtPath:self.ownPairingPath]) return self.ownPairingPath;

    // SideStore's HOME inside LiveContainer is Documents/SideStore (LCBootstrap)
    NSMutableArray<NSString *> *folders = [NSMutableArray array];
    [folders addObject:[self.homePath stringByAppendingPathComponent:@"Documents/SideStore/Documents"]];
    NSURL *group = [fm containerURLForSecurityApplicationGroupIdentifier:[LCSharedUtils appGroupID]];
    if (group) {
        [folders addObject:[group.path stringByAppendingPathComponent:@"LiveContainer/SideStore/Documents"]];
    }
    // SideStore's own names (AppConstants.Pairing), RemotePairing first
    for (NSString *name in @[@"PairingFile_RemoteRP.plist", @"PairingFile_Lockdown.plist", @"ALTPairingFile.mobiledevicepairing"]) {
        for (NSString *folder in folders) {
            NSString *path = [folder stringByAppendingPathComponent:name];
            if ([fm fileExistsAtPath:path]) return path;
        }
    }
    return nil;
}

// The folder LiveContainer's settings download the image to (LCBuiltInJITService.swift)
+ (NSString *)diskImageDirectory {
    NSString *kind = @"Xcode_iOS_DDI_Personalized";
    if (@available(iOS 26.4, *)) {
        kind = @"Xcode_iOS_DDI_Cryptex";
    }
    return [[self.directory stringByAppendingPathComponent:@"DDI"] stringByAppendingPathComponent:kind];
}

+ (NSString *)configForPID:(int32_t)pid stayAttached:(BOOL)stayAttached {
    NSInteger port = [self.sharedSettings integerForKey:@"LCBuiltInJITPort"];
    NSMutableDictionary *config = [@{
        @"host": @"10.7.0.1", // this device, through LocalDevVPN
        @"rp_port": @(port > 0 && port <= UINT16_MAX ? port : 49152),
        @"pid": @(pid),
        @"timeout_secs": @8,
        @"label": @"LiveContainer",
        @"stay_attached": @(stayAttached),
    } mutableCopy];
    if (@available(iOS 26.4, *)) {
        config[@"ddi_cryptex"] = @YES;
    }
    NSString *image = self.diskImageDirectory;
    if ([NSFileManager.defaultManager fileExistsAtPath:[image stringByAppendingPathComponent:@"Image.dmg"]]) {
        config[@"ddi_dir"] = image;
    }
    NSData *json = [NSJSONSerialization dataWithJSONObject:config options:0 error:nil];
    return [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding];
}

+ (NSString *)attachToThisProcess {
    NSString *path = self.pairingPath;
    NSData *pairing = path ? [NSData dataWithContentsOfFile:path] : nil;
    if (!pairing) {
        return @"There is no pairing file. Pair this device or import one in LiveContainer's Settings, under JIT.";
    }
    void *library = dlopen(self.libraryPath.fileSystemRepresentation, RTLD_NOW | RTLD_LOCAL);
    typedef void (*LogFn)(void *, int32_t, const char *);
    char *(*run)(const char *, const uint8_t *, size_t, LogFn, void *) = library ? dlsym(library, "bit_jit_run") : NULL;
    void (*release)(char *) = library ? dlsym(library, "bit_jit_free") : NULL;
    if (!run || !release) {
        return @"This build has no built-in JIT enabler.";
    }

    char *answer = run([self configForPID:getpid() stayAttached:NO].UTF8String,
                       pairing.bytes, pairing.length, LCBuiltInJITLogLine, NULL);
    if (!answer) return @"The built-in JIT enabler gave no answer.";
    NSData *data = [NSData dataWithBytes:answer length:strlen(answer)];
    release(answer);
    NSDictionary *outcome = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];

    if (![outcome[@"ok"] boolValue]) {
        NSString *stage = outcome[@"stage"];
        if ([stage isEqualToString:@"connect"]) {
            return @"Couldn't reach this device. Turn on LocalDevVPN (on Wi-Fi or airplane mode), then try again.";
        }
        if ([stage isEqualToString:@"needs_ddi"]) {
            return @"The developer disk image is needed. Open Settings, under JIT, and tap Check Built-in JIT.";
        }
        return outcome[@"message"] ?: @"Built-in JIT didn't turn on.";
    }
    // the attach sets CS_DEBUGGED; give the kernel a moment
    for (int i = 0; i < 20 && !LCProcessIsDebugged(); i++) {
        usleep(100 * 1000);
    }
    return LCProcessIsDebugged() ? nil : @"The debugger attached but iOS didn't turn JIT on.";
}

+ (void)expectDebuggerForContainer:(NSString *)dataUUID {
    NSUserDefaults *settings = self.sharedSettings;
    NSMutableDictionary *expected = [([settings dictionaryForKey:LCBuiltInJITExpected] ?: @{}) mutableCopy];
    expected[dataUUID] = NSDate.date;
    [settings setObject:expected forKey:LCBuiltInJITExpected];
}

+ (void)stopExpectingDebuggerForContainer:(NSString *)dataUUID {
    NSUserDefaults *settings = self.sharedSettings;
    NSMutableDictionary *expected = [([settings dictionaryForKey:LCBuiltInJITExpected] ?: @{}) mutableCopy];
    [expected removeObjectForKey:dataUUID];
    [settings setObject:expected forKey:LCBuiltInJITExpected];
}

+ (void)waitForDebuggerIfExpectedForContainer:(NSString *)dataUUID {
    if (!dataUUID) return;
    // the run loop keeps turning so that the extension can still answer LiveContainer
    while (!LCProcessIsDebugged()) {
        NSDate *since = [self.sharedSettings dictionaryForKey:LCBuiltInJITExpected][dataUUID];
        if (![since isKindOfClass:NSDate.class] || -since.timeIntervalSinceNow > 45) break;
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.1, false);
    }
    [self stopExpectingDebuggerForContainer:dataUUID];
}

@end
