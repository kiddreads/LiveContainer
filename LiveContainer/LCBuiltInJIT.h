#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// The "Built in" JIT enabler: JITKit (JITKit/ in this repo, Frameworks/libblockintouch_jit.dylib)
// has LiveContainer attach this device's own debugserver through a loopback VPN, with no computer
// and no other app. This class is what LiveContainer's UI and the guest boot share.
//
// Without TXM, attaching and detaching is enough, and the guest boot does that to itself.
// With TXM the debugger has to stay attached and answer the app, which only another process
// can do: the app runs in multitask mode (LiveProcess) and LiveContainer stays attached to it.
@interface LCBuiltInJIT : NSObject

// "Built in" is the chosen JIT enabler.
+ (BOOL)isSelected;
// The dylib is in this build.
+ (BOOL)isIncluded;
+ (NSString *)libraryPath;
// A15/M2 and later on iOS 26, and everything but iPad8,11/12 on iOS 27 (StikDebug's rule).
+ (BOOL)hasTXM;

// LiveContainer's own folder for the pairing file and the developer disk image.
+ (NSString *)directory;
// Where a pairing file made or imported by LiveContainer is kept.
+ (NSString *)ownPairingPath;
// The pairing file to use: LiveContainer's own, else the one SideStore inside LiveContainer has.
+ (nullable NSString *)pairingPath;
+ (NSString *)diskImageDirectory;
// The JSON for bit_jit_run.
+ (NSString *)configForPID:(int32_t)pid stayAttached:(BOOL)stayAttached NS_SWIFT_NAME(config(pid:stayAttached:));

// Guest boot, single process: attach to and detach from this process. Blocks.
// Returns nil on success, else what went wrong.
+ (nullable NSString *)attachToThisProcess;

// Multitask: LiveContainer says it is about to attach to the app in this container, and the app's
// own process waits for that before loading it.
+ (void)expectDebuggerForContainer:(NSString *)dataUUID NS_SWIFT_NAME(expectDebugger(container:));
+ (void)stopExpectingDebuggerForContainer:(NSString *)dataUUID NS_SWIFT_NAME(stopExpectingDebugger(container:));
+ (void)waitForDebuggerIfExpectedForContainer:(nullable NSString *)dataUUID;

@end

NS_ASSUME_NONNULL_END
