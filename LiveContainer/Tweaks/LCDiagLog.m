//
//  LCDiagLog.m
//  LiveContainer
//
//  Added 2026-12 for a personal build.
//
//  Files are written with plain POSIX calls so that the logger keeps working after
//  the guest hooks are installed and HOME points to the guest container.
//

#import "LCDiagLog.h"
#include <mach/mach.h>
#import "../utils.h"
#import <os/log.h>
#include <execinfo.h>
#include <fcntl.h>
#include <pthread.h>
#include <signal.h>
#include <stdio.h>
#include <string.h>
#include <time.h>
#include <sys/stat.h>
#include <sys/sysctl.h>
#include <sys/time.h>
#include <unistd.h>

static const off_t LCDiagMaxFileSize = 2 * 1024 * 1024;
static const int LCDiagFileCount = 5;

typedef NS_ENUM(NSInteger, LCDiagLevel) {
    LCDiagLevelDebug,
    LCDiagLevelInfo,
    LCDiagLevelError,
};

static pthread_mutex_t LCDiagLock = PTHREAD_MUTEX_INITIALIZER;
static NSString *LCDiagDirectory;
static NSString *LCDiagName;
static BOOL LCDiagVerbose;
static int LCDiagMarkerFD = -1;
// kept in a plain buffer so that the signal handler can read it
static char LCDiagStep[512] = "none";
static NSUncaughtExceptionHandler *LCDiagPreviousExceptionHandler;
static struct sigaction LCDiagPreviousActions[NSIG];

static NSString *LCDiagCategoryName(LCLogCategory category) {
    switch (category) {
        case LCLogCategoryAuth: return @"auth";
        case LCLogCategoryAnisette: return @"anisette";
        case LCLogCategorySigning: return @"signing";
        case LCLogCategoryInstall: return @"install";
        case LCLogCategoryJIT: return @"jit";
        case LCLogCategoryGuestLaunch: return @"guestLaunch";
        case LCLogCategoryNetwork: return @"network";
        default: return @"general";
    }
}

static os_log_t LCDiagOSLog(LCLogCategory category) {
    static os_log_t logs[LCLogCategoryNetwork + 1];
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        const char *subsystem = NSBundle.mainBundle.bundleIdentifier.UTF8String ?: "com.kdt.livecontainer";
        for (NSInteger i = 0; i <= LCLogCategoryNetwork; i++) {
            logs[i] = os_log_create(subsystem, LCDiagCategoryName(i).UTF8String);
        }
    });
    if (category < 0 || category > LCLogCategoryNetwork) category = LCLogCategoryGeneral;
    return logs[category];
}

static NSString *LCDiagPath(NSString *fileName) {
    return [LCDiagDirectory stringByAppendingPathComponent:fileName];
}

static void LCDiagWriteFile(NSString *path, NSData *data, int flags) {
    int fd = open(path.fileSystemRepresentation, O_WRONLY | O_CREAT | flags, 0644);
    if (fd < 0) return;
    write(fd, data.bytes, data.length);
    close(fd);
}

// must be called with LCDiagLock held
static void LCDiagRotateIfNeeded(NSString *path) {
    struct stat info;
    if (stat(path.fileSystemRepresentation, &info) != 0 || info.st_size < LCDiagMaxFileSize) return;
    for (int i = LCDiagFileCount - 2; i >= 0; i--) {
        NSString *from = i == 0 ? path : LCDiagPath([NSString stringWithFormat:@"%@.%d.log", LCDiagName, i]);
        NSString *to = LCDiagPath([NSString stringWithFormat:@"%@.%d.log", LCDiagName, i + 1]);
        rename(from.fileSystemRepresentation, to.fileSystemRepresentation);
    }
}

static void LCDiagWrite(LCLogCategory category, LCDiagLevel level, NSString *message) {
    if (level == LCDiagLevelDebug && !LCDiagVerbose) return;
    message = [LCDiagLog redact:message];

    os_log_type_t type = level == LCDiagLevelError ? OS_LOG_TYPE_ERROR : (level == LCDiagLevelDebug ? OS_LOG_TYPE_DEBUG : OS_LOG_TYPE_DEFAULT);
    os_log_with_type(LCDiagOSLog(category), type, "%{public}@", message);

    struct timeval now;
    gettimeofday(&now, NULL);
    struct tm local;
    localtime_r(&now.tv_sec, &local);
    char date[32];
    strftime(date, sizeof(date), "%Y-%m-%d %H:%M:%S", &local);
    NSString *line = [NSString stringWithFormat:@"%s.%03d [%@] [%@] (%d) %@\n",
                      date, (int)(now.tv_usec / 1000),
                      level == LCDiagLevelError ? @"error" : (level == LCDiagLevelDebug ? @"debug" : @"info"),
                      LCDiagCategoryName(category), getpid(), message];

    pthread_mutex_lock(&LCDiagLock);
    if (LCDiagDirectory) {
        NSString *path = LCDiagPath([LCDiagName stringByAppendingPathExtension:@"log"]);
        LCDiagRotateIfNeeded(path);
        LCDiagWriteFile(path, [line dataUsingEncoding:NSUTF8StringEncoding], O_APPEND);
    }
    pthread_mutex_unlock(&LCDiagLock);
}

#pragma mark Crash handlers (the signal handler only uses async-signal-safe calls)

static void LCDiagWriteString(int fd, const char *string) {
    write(fd, string, strlen(string));
}

static void LCDiagWriteHex(int fd, uintptr_t value) {
    char buffer[2 + sizeof(value) * 2];
    int position = sizeof(buffer);
    do {
        buffer[--position] = "0123456789abcdef"[value & 0xf];
        value >>= 4;
    } while (value);
    buffer[--position] = 'x';
    buffer[--position] = '0';
    write(fd, buffer + position, sizeof(buffer) - position);
}

static const char *LCDiagSignalName(int signo) {
    switch (signo) {
        case SIGSEGV: return "SIGSEGV";
        case SIGBUS: return "SIGBUS";
        case SIGILL: return "SIGILL";
        case SIGTRAP: return "SIGTRAP";
        case SIGABRT: return "SIGABRT";
        case SIGFPE: return "SIGFPE";
        default: return "signal";
    }
}

static void LCDiagSignalHandler(int signo, siginfo_t *info, void *context) {
    static volatile sig_atomic_t handled = 0;
    if (!handled && LCDiagMarkerFD >= 0) {
        handled = 1;
        int fd = LCDiagMarkerFD;
        LCDiagWriteString(fd, "crash: ");
        LCDiagWriteString(fd, LCDiagSignalName(signo));
        LCDiagWriteString(fd, " at address ");
        LCDiagWriteHex(fd, info ? (uintptr_t)info->si_addr : 0);
        LCDiagWriteString(fd, "\nlast step: ");
        LCDiagWriteString(fd, LCDiagStep);
        LCDiagWriteString(fd, "\nbacktrace:\n");
        void *frames[64];
        int count = backtrace(frames, 64);
        backtrace_symbols_fd(frames, count, fd);
        fsync(fd);
    }

    // hand the signal back to whoever had it before (normally the default action) and raise it again
    struct sigaction previous = LCDiagPreviousActions[signo];
    if (!(previous.sa_flags & SA_SIGINFO) && previous.sa_handler == SIG_IGN) {
        previous.sa_handler = SIG_DFL;
    }
    sigaction(signo, &previous, NULL);
    raise(signo);
}

static void LCDiagExceptionHandler(NSException *exception) {
    if (LCDiagMarkerFD >= 0) {
        NSString *report = [NSString stringWithFormat:@"crash: uncaught %@: %@\nlast step: %s\n%@\n",
                            exception.name, exception.reason, LCDiagStep,
                            [exception.callStackSymbols componentsJoinedByString:@"\n"]];
        report = [LCDiagLog redact:report];
        LCDiagWriteString(LCDiagMarkerFD, report.UTF8String ?: "crash: uncaught exception\n");
        fsync(LCDiagMarkerFD);
    }
    LCDiagWrite(LCLogCategoryGeneral, LCDiagLevelError,
                [NSString stringWithFormat:@"uncaught %@: %@", exception.name, exception.reason]);
    if (LCDiagPreviousExceptionHandler) {
        LCDiagPreviousExceptionHandler(exception);
    }
}

static void LCDiagInstallCrashHandlers(void) {
    LCDiagPreviousExceptionHandler = NSGetUncaughtExceptionHandler();
    NSSetUncaughtExceptionHandler(&LCDiagExceptionHandler);

    // load whatever backtrace() needs now rather than inside the signal handler
    void *frames[2];
    backtrace(frames, 2);

    struct sigaction action = {0};
    action.sa_sigaction = LCDiagSignalHandler;
    action.sa_flags = SA_SIGINFO;
    sigemptyset(&action.sa_mask);
    const int signals[] = {SIGSEGV, SIGBUS, SIGILL, SIGTRAP, SIGABRT, SIGFPE};
    for (size_t i = 0; i < sizeof(signals) / sizeof(*signals); i++) {
        sigaction(signals[i], &action, &LCDiagPreviousActions[signals[i]]);
    }
}

// returns the report left by a previous crash, if any, and empties the marker file
static NSString *LCDiagTakePreviousCrash(void) {
    NSString *markerPath = LCDiagPath(@"crash-marker.txt");
    NSData *data = [NSData dataWithContentsOfFile:markerPath];
    LCDiagMarkerFD = open(markerPath.fileSystemRepresentation, O_WRONLY | O_CREAT | O_APPEND, 0644);
    if (!data.length) return nil;
    LCDiagWriteFile(LCDiagPath(@"last-crash.txt"), data, O_TRUNC);
    if (LCDiagMarkerFD >= 0) ftruncate(LCDiagMarkerFD, 0);
    return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: @"crash: unreadable report\n";
}

@implementation LCDiagLog

+ (BOOL)verbose {
    return LCDiagVerbose;
}

+ (void)setVerbose:(BOOL)verbose {
    LCDiagVerbose = verbose;
}

+ (void)setupWithDirectory:(NSString *)directory name:(NSString *)name {
    if (LCDiagDirectory || !directory.length) return;
    if (![NSFileManager.defaultManager createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:nil]) return;
    LCDiagDirectory = [directory copy];
    LCDiagName = [name copy];
    LCDiagVerbose = [NSUserDefaults.standardUserDefaults boolForKey:@"LCVerboseLogging"] ||
                    [NSUserDefaults.lcSharedDefaults boolForKey:@"LCVerboseLogging"];

    NSString *crash = LCDiagTakePreviousCrash();

    char machine[64] = {0};
    size_t size = sizeof(machine) - 1;
    sysctlbyname("hw.machine", machine, &size, NULL, 0);
    NSDictionary *info = NSBundle.mainBundle.infoDictionary;
    LCLog(LCLogCategoryGeneral, @"---- session start: %@ %@ (%@), %s, iOS %@, verbose %d", NSBundle.mainBundle.bundleIdentifier,
          info[@"CFBundleShortVersionString"], info[@"CFBundleVersion"], machine,
          NSProcessInfo.processInfo.operatingSystemVersionString, LCDiagVerbose);

    if (crash) {
        NSArray<NSString *> *lines = [crash componentsSeparatedByString:@"\n"];
        NSString *step = @"unknown";
        for (NSString *line in lines) {
            if ([line hasPrefix:@"last step: "]) {
                step = [line substringFromIndex:11];
                break;
            }
        }
        LCLogError(LCLogCategoryGeneral, @"previous session crashed at step '%@' (%@), see last-crash.txt", step, lines.firstObject);
    }

    if (![NSUserDefaults.standardUserDefaults boolForKey:@"LCDisableCrashHandlers"] &&
        ![NSUserDefaults.lcSharedDefaults boolForKey:@"LCDisableCrashHandlers"]) {
        LCDiagInstallCrashHandlers();
    }
}

+ (void)debug:(LCLogCategory)category message:(NSString *)message {
    LCDiagWrite(category, LCDiagLevelDebug, message);
}

+ (void)info:(LCLogCategory)category message:(NSString *)message {
    LCDiagWrite(category, LCDiagLevelInfo, message);
}

+ (void)error:(LCLogCategory)category message:(NSString *)message {
    LCDiagWrite(category, LCDiagLevelError, message);
}

+ (void)breadcrumb:(NSString *)step {
    step = [self redact:step];
    pthread_mutex_lock(&LCDiagLock);
    strlcpy(LCDiagStep, step.UTF8String ?: "unknown", sizeof(LCDiagStep));
    if (LCDiagDirectory) {
        LCDiagWriteFile(LCDiagPath(@"breadcrumb.txt"), [step dataUsingEncoding:NSUTF8StringEncoding], O_TRUNC);
    }
    pthread_mutex_unlock(&LCDiagLock);
    LCDiagWrite(LCLogCategoryGeneral, LCDiagLevelDebug, [@"step: " stringByAppendingString:step]);
}

+ (void)clearDirectory:(NSString *)directory {
    pthread_mutex_lock(&LCDiagLock);
    for (NSString *file in [NSFileManager.defaultManager contentsOfDirectoryAtPath:directory error:nil]) {
        NSString *path = [directory stringByAppendingPathComponent:file];
        if ([file isEqualToString:@"crash-marker.txt"]) {
            // the file stays open for the signal handler, so only empty it
            truncate(path.fileSystemRepresentation, 0);
        } else if ([file hasSuffix:@".log"] || [file hasSuffix:@".txt"]) {
            unlink(path.fileSystemRepresentation);
        }
    }
    pthread_mutex_unlock(&LCDiagLock);
}

#pragma mark Redaction

static NSString *const LCDiagSecretKeys = @"pass|token|secret|anisette|X-Apple-I-MD|cookie|p12|key";

+ (NSString *)redact:(NSString *)message {
    if (!message) return @"";
    static NSArray<NSArray *> *rules;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSArray<NSArray<NSString *> *> *patterns = @[
            // key=value, key: value and dictionary descriptions
            @[[NSString stringWithFormat:@"([A-Za-z0-9_.-]*(?:%@)[A-Za-z0-9_.-]*[\"']?\\s*[=:]\\s*)(\"[^\"]*\"|'[^']*'|[^\\s,;&\"'})\\]]+)", LCDiagSecretKeys], @"$1<redacted>"],
            @[@"bearer\\s+[A-Za-z0-9._~+/=-]+", @"Bearer <redacted>"],
            // e-mail local parts
            @[@"[A-Za-z0-9._%+-]+@([A-Za-z0-9.-]+\\.[A-Za-z]{2,})", @"***@$1"],
            // long base64 blobs such as certificates
            @[@"[A-Za-z0-9+/%]{200,}={0,2}", @"<redacted blob>"],
        ];
        NSMutableArray *compiled = [NSMutableArray array];
        for (NSArray<NSString *> *pattern in patterns) {
            NSRegularExpression *regex = [NSRegularExpression regularExpressionWithPattern:pattern[0] options:NSRegularExpressionCaseInsensitive error:nil];
            if (regex) [compiled addObject:@[regex, pattern[1]]];
        }
        rules = compiled;
    });
    for (NSArray *rule in rules) {
        message = [(NSRegularExpression *)rule[0] stringByReplacingMatchesInString:message options:0 range:NSMakeRange(0, message.length) withTemplate:rule[1]];
    }
    return message;
}

static id LCDiagRedactValue(id value) {
    if ([value isKindOfClass:NSDictionary.class]) {
        return [LCDiagLog redactedDictionary:value];
    } else if ([value isKindOfClass:NSArray.class]) {
        NSMutableArray *result = [NSMutableArray array];
        for (id item in value) [result addObject:LCDiagRedactValue(item)];
        return result;
    } else if ([value isKindOfClass:NSString.class]) {
        return [LCDiagLog redact:value];
    } else if ([value isKindOfClass:NSData.class]) {
        return [NSString stringWithFormat:@"<%lu bytes>", (unsigned long)[value length]];
    }
    return value;
}

+ (NSDictionary *)redactedDictionary:(NSDictionary *)dictionary {
    NSMutableDictionary *result = [NSMutableDictionary dictionary];
    for (id key in dictionary) {
        BOOL secret = [[key description] rangeOfString:LCDiagSecretKeys options:NSRegularExpressionSearch | NSCaseInsensitiveSearch].location != NSNotFound;
        result[key] = secret ? @"<redacted>" : LCDiagRedactValue(dictionary[key]);
    }
    return result;
}

@end

#define LC_DIAG_FORMAT(level) \
    va_list arguments; \
    va_start(arguments, format); \
    NSString *message = [[NSString alloc] initWithFormat:format arguments:arguments]; \
    va_end(arguments); \
    LCDiagWrite(category, level, message);

void LCLog(LCLogCategory category, NSString *format, ...) {
    LC_DIAG_FORMAT(LCDiagLevelInfo)
}

void LCLogDebug(LCLogCategory category, NSString *format, ...) {
    LC_DIAG_FORMAT(LCDiagLevelDebug)
}

void LCLogError(LCLogCategory category, NSString *format, ...) {
    LC_DIAG_FORMAT(LCDiagLevelError)
}
