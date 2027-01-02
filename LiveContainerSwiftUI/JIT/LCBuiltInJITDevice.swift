// The two things LiveContainer's side of "Built in" JIT needs from this device before
// running JITKit. Both are the same as in Blockintouch (github.com/kiddreads/blockintouch).

import Foundation
import Network

/// Finds this iPad's RemotePairing port (`_remotepairing._tcp`, preferring the loopback
/// interface), as StikDebug does. Falls back to 49152. Needs Local Network access.
final class LCRemotePairingPort: @unchecked Sendable {
    static let fallback: UInt16 = 49152

    private let queue = DispatchQueue(label: "livecontainer.builtinjit.bonjour")
    private var browser: NWBrowser?
    private var connection: NWConnection?
    private var selectedLoopback = false
    private var finished = false
    private var port: UInt16?
    private var continuation: CheckedContinuation<UInt16, Never>?

    static func resolve(timeout: TimeInterval = 4) async -> UInt16 {
        let worker = LCRemotePairingPort()
        return await withCheckedContinuation { continuation in
            worker.queue.async {
                worker.continuation = continuation
                worker.start()
                worker.queue.asyncAfter(deadline: .now() + timeout) { worker.finish() }
            }
        }
    }

    private func start() {
        let parameters = NWParameters.tcp
        parameters.includePeerToPeer = true
        let browser = NWBrowser(for: .bonjour(type: "_remotepairing._tcp", domain: "local."), using: parameters)
        self.browser = browser
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            guard let self, !self.finished else { return }
            let candidates = results.compactMap { result -> (NWEndpoint, Bool)? in
                guard case .service = result.endpoint else { return nil }
                return (result.endpoint, result.interfaces.contains { $0.name.hasPrefix("lo") })
            }
            guard let pick = candidates.first(where: { $0.1 }) ?? candidates.first,
                  self.connection == nil || (!self.selectedLoopback && pick.1) else { return }
            self.selectedLoopback = pick.1
            self.connection?.cancel()
            let connection = NWConnection(to: pick.0, using: parameters)
            self.connection = connection
            connection.stateUpdateHandler = { [weak self, weak connection] state in
                guard let self, let connection, self.connection === connection, !self.finished else { return }
                switch state {
                case .ready, .waiting: self.record(connection)
                case .failed: self.finish()
                default: break
                }
            }
            connection.start(queue: self.queue)
        }
        browser.stateUpdateHandler = { [weak self] state in
            if case .failed = state { self?.finish() }
        }
        browser.start(queue: queue)
    }

    private func record(_ connection: NWConnection) {
        guard case .hostPort(_, let port) = connection.currentPath?.remoteEndpoint, port.rawValue != 0 else { return }
        self.port = port.rawValue
        finish()
    }

    private func finish() {
        guard !finished else { return }
        finished = true
        browser?.cancel()
        connection?.cancel()
        let value = port ?? Self.fallback
        LCDiagLog.info(.jit, "RemotePairing port \(value) (\(port == nil ? "fallback" : "Bonjour"))")
        continuation?.resume(returning: value)
        continuation = nil
    }
}

/// The Developer Disk Image the debug service comes from, downloaded once from the public
/// doronz88/DeveloperDiskImage repository (the source StikDebug and SideStore use) and kept in
/// Application Support (excluded from backup). iOS 26.4 and later install it as a cryptex.
enum LCDeveloperDiskImage {
    enum Kind: String {
        case personalized = "Xcode_iOS_DDI_Personalized"
        case cryptex = "Xcode_iOS_DDI_Cryptex"

        var files: [String] {
            let common = ["BuildManifest.plist", "Image.dmg", "Image.dmg.trustcache"]
            return self == .cryptex ? common + ["Image.dmg.cryptex_info", "Image.dmg.root_hash"] : common
        }
    }

    /// Where LCBuiltInJIT looks for it; the folder's name says which kind this iOS takes.
    static var directory: URL { URL(fileURLWithPath: LCBuiltInJIT.diskImageDirectory(), isDirectory: true) }
    static var kind: Kind { Kind(rawValue: directory.lastPathComponent) ?? .personalized }

    static var isCached: Bool {
        kind.files.allSatisfy { FileManager.default.fileExists(atPath: directory.appendingPathComponent($0).path) }
    }

    /// Downloads what's missing and returns the folder.
    static func download(progress: @escaping @Sendable (String) -> Void) async throws {
        let kind = kind
        let folder = directory
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var excluded = folder.deletingLastPathComponent()
        try? excluded.setResourceValues(values)
        for (index, name) in kind.files.enumerated() {
            let target = folder.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: target.path) { continue }
            progress("Developer disk image \(index + 1) of \(kind.files.count): \(name)")
            let url = URL(string: "https://raw.githubusercontent.com/doronz88/DeveloperDiskImage/main/PersonalizedImages/\(kind.rawValue)/\(name)")!
            let (temporary, response) = try await URLSession.shared.download(from: url)
            defer { try? FileManager.default.removeItem(at: temporary) }
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw "The developer disk image didn't download (\(name)). Check your connection."
            }
            try? FileManager.default.removeItem(at: target)
            try FileManager.default.moveItem(at: temporary, to: target)
        }
        LCDiagLog.info(.jit, "developer disk image \(kind.rawValue) cached")
    }
}
