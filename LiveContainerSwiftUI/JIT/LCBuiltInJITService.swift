import Foundation

/// LiveContainer's side of the "Built in" JIT enabler: the pairing file, getting the device
/// ready, and attaching to an app in multitask mode. (An app in LiveContainer's own process is
/// attached to by the guest boot, LCBuiltInJIT.)
@MainActor
final class LCBuiltInJITService: ObservableObject {
    static let shared = LCBuiltInJITService()

    /// Which pairing file would be used, in words.
    @Published private(set) var pairingSource = LCBuiltInJITService.describePairing()
    @Published private(set) var busy = false
    /// What the last check or import said.
    @Published var status = ""

    private init() {}

    var hasOwnPairing: Bool { FileManager.default.fileExists(atPath: LCBuiltInJIT.ownPairingPath()) }

    func refresh() {
        pairingSource = Self.describePairing()
    }

    private static func describePairing() -> String {
        guard let path = LCBuiltInJIT.pairingPath() else { return "None" }
        return path == LCBuiltInJIT.ownPairingPath() ? "LiveContainer's" : "SideStore's"
    }

    // MARK: Pairing file

    private static func isPairingFile(_ data: Data) -> Bool {
        guard let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            return false
        }
        let remote = dict["public_key"] is Data && dict["private_key"] is Data && dict["identifier"] is String
        let lockdown = dict["HostID"] != nil && dict["DeviceCertificate"] != nil && dict["HostPrivateKey"] != nil
        return remote || lockdown
    }

    /// Checks and keeps a pairing file, owner-only and out of backups.
    func save(_ data: Data) throws {
        guard Self.isPairingFile(data) else {
            throw "That isn't a pairing file. Use a .mobiledevicepairing or .plist pairing file."
        }
        var folder = URL(fileURLWithPath: LCBuiltInJIT.directory(), isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        let path = LCBuiltInJIT.ownPairingPath()
        try data.write(to: URL(fileURLWithPath: path), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
        LCDiagLog.info(.jit, "saved a pairing file (\(data.count) bytes)")
        refresh()
    }

    /// From the Files app (a security-scoped URL).
    func importPairing(from url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            try save(try Data(contentsOf: url))
            status = "Pairing file imported."
        } catch {
            status = error.localizedDescription
        }
    }

    func removePairing() {
        try? FileManager.default.removeItem(atPath: LCBuiltInJIT.ownPairingPath())
        status = ""
        refresh()
    }

    // MARK: Getting ready

    /// Everything that can be done before an app is opened: finds the RemotePairing port, checks
    /// the pairing file and the VPN, and downloads and mounts the developer disk image when the
    /// debug service is missing. Returns nil when ready, else what is wrong.
    func prepare(_ say: @escaping @MainActor (String) -> Void = { _ in }) async -> String? {
        guard LCBuiltInJIT.isIncluded(), let kit = LCBuiltInJITKit.shared else {
            return "This build has no built-in JIT enabler."
        }
        guard #available(iOS 17.4, *) else { return "Built in JIT needs iOS 17.4 or later." }
        guard let pairing = Self.loadPairing() else {
            return "There is no pairing file. Pair this device or import one in LiveContainer's Settings, under JIT."
        }
        busy = true
        defer { busy = false; refresh() }

        say("Connecting to this device…")
        // the guest boot reads the port from here too
        let port = await LCRemotePairingPort.resolve()
        LCUtils.appGroupUserDefault.set(Int(port), forKey: "LCBuiltInJITPort")

        var outcome = await Self.run(kit, LCBuiltInJIT.config(pid: 0, stayAttached: false), pairing)
        if outcome.stage == "needs_ddi" {
            do {
                try await LCDeveloperDiskImage.download { line in
                    Task { @MainActor in say(line) }
                }
            } catch {
                return error.localizedDescription
            }
            say("Mounting the developer disk image…")
            outcome = await Self.run(kit, LCBuiltInJIT.config(pid: 0, stayAttached: false), pairing)
        }
        return outcome.ok ? nil : Self.explain(outcome)
    }

    // MARK: Attaching (multitask)

    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<String?, Never>?
        init(_ continuation: CheckedContinuation<String?, Never>) { self.continuation = continuation }
        func resume(_ problem: String?) {
            lock.lock()
            defer { lock.unlock() }
            continuation?.resume(returning: problem)
            continuation = nil
        }
    }

    /// The container of the app being opened, which waits for the debugger before it loads.
    private var waiting: String?

    /// The app about to be opened in this container waits for the debugger (LCBuiltInJIT).
    func expectDebugger(container: String) {
        waiting = container
        LCBuiltInJIT.expectDebugger(container: container)
    }

    /// Attaches to an app running in its own process. With TXM the debugger stays, on its own
    /// thread, until the app exits: LiveContainer must stay open. Returns nil once attached.
    func attach(pid: Int32) async -> String? {
        let container = waiting
        waiting = nil
        guard let kit = LCBuiltInJITKit.shared, let pairing = Self.loadPairing() else {
            container.map { LCBuiltInJIT.stopExpectingDebugger(container: $0) }
            return "Built in JIT isn't ready. Check it in LiveContainer's Settings, under JIT."
        }
        let stay = LCBuiltInJIT.hasTXM()
        let config = LCBuiltInJIT.config(pid: pid, stayAttached: stay)
        let problem: String? = await withCheckedContinuation { continuation in
            let once = Once(continuation)
            Thread.detachNewThread {
                let outcome = kit.run(config, pairing: pairing) { level, line in
                    LCDiagLog.info(.jit, "built-in: \(line)")
                    if level == LCBuiltInJITKit.attachedLevel { once.resume(nil) }
                }
                if !outcome.ok { LCDiagLog.error(.jit, "built-in: pid \(pid): \(outcome.message)") }
                once.resume(outcome.ok ? nil : Self.explain(outcome))
            }
        }
        // don't leave the app waiting for a debugger that isn't coming
        if problem != nil, let container { LCBuiltInJIT.stopExpectingDebugger(container: container) }
        return problem
    }

    // MARK: Helpers

    private static func loadPairing() -> Data? {
        LCBuiltInJIT.pairingPath().flatMap { FileManager.default.contents(atPath: $0) }
    }

    private nonisolated static func run(_ kit: LCBuiltInJITKit, _ config: String, _ pairing: Data) async -> LCBuiltInJITKit.Outcome {
        await withCheckedContinuation { continuation in
            Thread.detachNewThread {
                continuation.resume(returning: kit.run(config, pairing: pairing) { _, line in
                    LCDiagLog.info(.jit, "built-in: \(line)")
                })
            }
        }
    }

    private nonisolated static func explain(_ outcome: LCBuiltInJITKit.Outcome) -> String {
        switch outcome.stage {
        case "connect":
            "Couldn't reach this device. Turn on LocalDevVPN (on Wi-Fi or airplane mode), then try again."
        case "pair":
            "The pairing file wasn't accepted. Pair again or import a new one. (\(outcome.message))"
        case "tunnel":
            "The device answered but the tunnel didn't open. Turn LocalDevVPN off and on, then try again. (\(outcome.message))"
        case "debug":
            "The debugger isn't available. Turn on Developer Mode in Settings → Privacy & Security. (\(outcome.message))"
        default:
            outcome.message
        }
    }
}
