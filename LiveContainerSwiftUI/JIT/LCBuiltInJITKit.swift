import Foundation

/// JITKit's C API (JITKit/include/bit_jit.h), loaded from Frameworks/libblockintouch_jit.dylib.
struct LCBuiltInJITKit: @unchecked Sendable {
    typealias LogFn = @convention(c) (UnsafeMutableRawPointer?, Int32, UnsafePointer<CChar>?) -> Void
    typealias Run = @convention(c) (UnsafePointer<CChar>?, UnsafePointer<UInt8>?, Int, LogFn?, UnsafeMutableRawPointer?)
        -> UnsafeMutablePointer<CChar>?
    typealias Free = @convention(c) (UnsafeMutablePointer<CChar>?) -> Void
    typealias PairEventFn = @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?, UnsafePointer<UInt8>?, Int) -> Void
    typealias PairStart = @convention(c) (UnsafePointer<CChar>?, PairEventFn?, UnsafeMutableRawPointer?) -> OpaquePointer?
    typealias PairFree = @convention(c) (OpaquePointer?) -> Void

    /// bit_jit_run's log level that says a debugger is attached and staying.
    static let attachedLevel: Int32 = 3

    struct Outcome: Decodable, Sendable {
        var ok: Bool
        var stage: String
        var message: String
    }

    private let runFunction: Run
    private let freeFunction: Free
    let pairStart: PairStart
    /// Stops a pairing and waits for it; nothing calls back afterwards.
    let pairFree: PairFree

    static let shared: LCBuiltInJITKit? = {
        guard let handle = dlopen(LCBuiltInJIT.libraryPath(), RTLD_NOW | RTLD_LOCAL),
              let run = dlsym(handle, "bit_jit_run"), let free = dlsym(handle, "bit_jit_free"),
              let pairStart = dlsym(handle, "bit_jit_pair_start"), let pairFree = dlsym(handle, "bit_jit_pair_free")
        else { return nil }
        return LCBuiltInJITKit(runFunction: unsafeBitCast(run, to: Run.self), freeFunction: unsafeBitCast(free, to: Free.self),
                               pairStart: unsafeBitCast(pairStart, to: PairStart.self), pairFree: unsafeBitCast(pairFree, to: PairFree.self))
    }()

    private final class LogSink {
        let line: @Sendable (Int32, String) -> Void
        init(_ line: @escaping @Sendable (Int32, String) -> Void) { self.line = line }
    }

    /// Blocks, for as long as the app runs when the config says stay_attached: call off the main
    /// thread. The pairing file is passed as bytes and never logged.
    func run(_ config: String, pairing: Data, log: @escaping @Sendable (Int32, String) -> Void) -> Outcome {
        let sink = LogSink(log)
        let callback: LogFn = { context, level, message in
            guard let context, let message else { return }
            Unmanaged<LogSink>.fromOpaque(context).takeUnretainedValue().line(level, String(cString: message))
        }
        let answer = withExtendedLifetime(sink) {
            config.withCString { config in
                pairing.withUnsafeBytes { bytes in
                    runFunction(config, bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count, callback,
                                Unmanaged.passUnretained(sink).toOpaque())
                }
            }
        }
        guard let answer else { return Outcome(ok: false, stage: "internal", message: "No answer from the JIT enabler.") }
        defer { freeFunction(answer) }
        return (try? JSONDecoder().decode(Outcome.self, from: Data(String(cString: answer).utf8)))
            ?? Outcome(ok: false, stage: "internal", message: "The JIT enabler's answer couldn't be read.")
    }
}
