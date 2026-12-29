//
//  LCDiagLog.h
//  LiveContainer
//
//  Diagnostic logging: os_log plus rotating files in Logs/, breadcrumbs and crash markers.
//  Added 2026-12 for a personal build.
//
//  Messages are redacted before they are written. Still, never pass passwords,
//  PKCS#12 data, tokens or anisette values to these functions.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, LCLogCategory) {
    LCLogCategoryGeneral = 0,
    LCLogCategoryAuth,
    LCLogCategoryAnisette,
    LCLogCategorySigning,
    LCLogCategoryInstall,
    LCLogCategoryJIT NS_SWIFT_NAME(jit),
    LCLogCategoryGuestLaunch,
    LCLogCategoryNetwork,
};

@interface LCDiagLog : NSObject

// Debug messages are only recorded when verbose logging (LCVerboseLogging) is on
@property(class, nonatomic) BOOL verbose;

// Opens <directory>/<name>.log, reports a crash left by the previous session
// and installs the uncaught exception and signal handlers. Only the first call counts.
+ (void)setupWithDirectory:(NSString *)directory name:(NSString *)name;

+ (void)debug:(LCLogCategory)category message:(NSString *)message NS_SWIFT_NAME(debug(_:_:));
+ (void)info:(LCLogCategory)category message:(NSString *)message NS_SWIFT_NAME(info(_:_:));
+ (void)error:(LCLogCategory)category message:(NSString *)message NS_SWIFT_NAME(error(_:_:));

// Remembers the last step, so that a crash can be attributed to it
+ (void)breadcrumb:(NSString *)step;

+ (void)clearDirectory:(NSString *)directory;

+ (NSString *)redact:(NSString *)message;
+ (NSDictionary *)redactedDictionary:(NSDictionary *)dictionary;

@end

FOUNDATION_EXPORT void LCLog(LCLogCategory category, NSString *format, ...) NS_FORMAT_FUNCTION(2, 3);
FOUNDATION_EXPORT void LCLogDebug(LCLogCategory category, NSString *format, ...) NS_FORMAT_FUNCTION(2, 3);
FOUNDATION_EXPORT void LCLogError(LCLogCategory category, NSString *format, ...) NS_FORMAT_FUNCTION(2, 3);

NS_ASSUME_NONNULL_END
