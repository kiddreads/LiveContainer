import AVFoundation
import Foundation
import Network
import UIKit
import UserNotifications

/// Pairs this device with LiveContainer, on the device itself (iOS 27 and later), and keeps the
/// pairing file for "Built in" JIT. JITKit announces LiveContainer as a computer to pair with; the
/// user taps it in Settings → Privacy & Security → Developer Mode (JITKit/include/bit_jit.h).
///
/// LiveContainer has to keep running while Settings is in front, so it plays silence for as long
/// as it waits. The way it waits follows PocketJ Launcher's PocketJPairingHost.m (GPL-3.0,
/// https://github.com/EricoEC/PocketJLauncher).
@MainActor
final class LCBuiltInPairingHost: ObservableObject {
    static let shared = LCBuiltInPairingHost()

    static let name = "LiveContainer"
    private static let serviceType = "_remotepairing-pairable-host._tcp"
    private static let codeNotification = "livecontainer.builtinjit.pairing"

    enum Phase: Equatable { case idle, waiting, paired, failed }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var status = ""
    /// The code of the current attempt, once the device has connected.
    @Published private(set) var code: String?

    static var isSupported: Bool {
        if #available(iOS 27.0, *) { return true }
        return false
    }

    var running: Bool { phase == .waiting }

    private struct Event: Decodable, Sendable {
        var state: String
        var pin: String?
        var pinless: Bool?
        var message: String?
    }

    /// What JITKit's callback is handed: kept alive until the pairing is freed.
    private final class Box: @unchecked Sendable {
        let session: Int
        init(session: Int) { self.session = session }
    }

    private var api: LCBuiltInJITKit?
    private var handle: OpaquePointer?
    private var box: Unmanaged<Box>?
    private var session = 0
    private var browser: NWBrowser?
    private var player: AVAudioPlayer?
    private var audioBefore: (AVAudioSession.Category, AVAudioSession.Mode, AVAudioSession.CategoryOptions)?
    private var task = UIBackgroundTaskIdentifier.invalid

    private init() {}

    // MARK: Start and stop

    func start() {
        guard !running else { return }
        guard Self.isSupported else {
            fail("Pairing on this device needs iOS 27 or later. Import a pairing file instead.")
            return
        }
        guard let api = LCBuiltInJITKit.shared else {
            fail("This build has no built-in JIT enabler.")
            return
        }
        self.api = api
        session += 1
        phase = .waiting
        code = nil
        status = "Starting. Allow Local Network access if asked."

        // the code can be read while Settings is in front; refusing only loses that
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        askForLocalNetwork()
        keepRunning()

        let box = Unmanaged.passRetained(Box(session: session))
        let callback: LCBuiltInJITKit.PairEventFn = { context, json, bytes, count in
            guard let context, let json else { return }
            let box = Unmanaged<Box>.fromOpaque(context).takeUnretainedValue()
            guard let event = try? JSONDecoder().decode(Event.self, from: Data(String(cString: json).utf8)) else { return }
            let file = bytes.map { Data(bytes: $0, count: count) }
            // never synchronously: stopping waits for this thread
            DispatchQueue.main.async {
                MainActor.assumeIsolated { LCBuiltInPairingHost.shared.receive(event, file, session: box.session) }
            }
        }
        let config = #"{"name":"\#(Self.name)","timeout_secs":300}"#
        handle = config.withCString { api.pairStart($0, callback, box.toOpaque()) }
        guard handle != nil else {
            box.release()
            fail("Pairing couldn't start.")
            return
        }
        self.box = box
        LCDiagLog.info(.jit, "waiting to be paired from Settings")
    }

    func cancel() {
        guard running else { return }
        stop()
        phase = .idle
        status = ""
        code = nil
        LCDiagLog.info(.jit, "pairing cancelled")
    }

    /// Settings opens at its top, or at LiveContainer's own page where iOS doesn't allow that.
    static func openSettings() async {
        for link in ["App-prefs:", UIApplication.openSettingsURLString] {
            if let url = URL(string: link), await UIApplication.shared.open(url) { return }
        }
    }

    private func fail(_ message: String) {
        stop()
        phase = .failed
        status = message
        code = nil
        LCDiagLog.error(.jit, "pairing failed: " + message)
    }

    private func stop() {
        session += 1 // events still on their way are ignored
        if let handle, let api { api.pairFree(handle) }
        handle = nil
        box?.release() // nothing calls back after free
        box = nil
        browser?.cancel()
        browser = nil
        stopKeepingRunning()
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [Self.codeNotification])
    }

    private func receive(_ event: Event, _ file: Data?, session: Int) {
        guard session == self.session else { return }
        switch event.state {
        case "waiting":
            status = "In Settings, open Privacy & Security → Developer Mode, scroll to the bottom and tap “Pair with \(Self.name)”."
        case "connected":
            status = "This device connected. Enter your passcode in Settings if asked."
        case "pin":
            code = event.pin
            if event.pinless == true {
                notify("Pairing with LiveContainer", "If Settings asks for a code, enter \(event.pin ?? "000000").")
            } else {
                status = "Type this code in Settings."
                notify("Pairing code", event.pin ?? "")
            }
        case "retry":
            code = nil
            status = event.message ?? "Tap Pair again."
        case "paired":
            guard let file else { return fail("No pairing file came back. Try again.") }
            do {
                try LCBuiltInJITService.shared.save(file)
            } catch {
                return fail(error.localizedDescription)
            }
            let away = UIApplication.shared.applicationState != .active
            stop()
            phase = .paired
            code = nil
            status = "Paired. Turn on LocalDevVPN, then tap Check Built-in JIT."
            if away { notify("Paired", "Go back to LiveContainer.") }
        case "failed":
            fail(event.message ?? "Pairing failed.")
        default:
            break
        }
    }

    private func notify(_ title: String, _ body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        let center = UNUserNotificationCenter.current()
        center.add(UNNotificationRequest(identifier: Self.codeNotification, content: content, trigger: nil))
    }

    // MARK: Staying alive behind Settings

    /// Announcing alone doesn't always bring up the Local Network question; browsing does.
    private func askForLocalNetwork() {
        let browser = NWBrowser(for: .bonjour(type: Self.serviceType, domain: nil), using: .tcp)
        browser.start(queue: .main)
        self.browser = browser
    }

    private func keepRunning() {
        task = UIApplication.shared.beginBackgroundTask { [weak self] in
            MainActor.assumeIsolated { self?.endTask() }
        }
        let audio = AVAudioSession.sharedInstance()
        audioBefore = (audio.category, audio.mode, audio.categoryOptions)
        do {
            try audio.setCategory(.playback, options: .mixWithOthers)
            try audio.setActive(true)
            let player = try AVAudioPlayer(data: Self.silence)
            player.numberOfLoops = -1
            player.play()
            self.player = player
        } catch {
            LCDiagLog.error(.jit, "couldn't play silence while pairing: \(error.localizedDescription)")
        }
    }

    private func stopKeepingRunning() {
        player?.stop()
        player = nil
        if let (category, mode, options) = audioBefore {
            let audio = AVAudioSession.sharedInstance()
            try? audio.setActive(false, options: .notifyOthersOnDeactivation)
            try? audio.setCategory(category, mode: mode, options: options)
            audioBefore = nil
        }
        endTask()
    }

    private func endTask() {
        guard task != .invalid else { return }
        UIApplication.shared.endBackgroundTask(task)
        task = .invalid
    }

    /// One second of silence as a WAV file: 8 kHz, 16-bit, mono.
    private static let silence: Data = {
        func le<T: FixedWidthInteger>(_ value: T) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
        let samples = Data(count: 16_000)
        var wav = Data("RIFF".utf8) + le(UInt32(36 + samples.count)) + Data("WAVEfmt ".utf8)
        wav += le(UInt32(16)) + le(UInt16(1)) + le(UInt16(1)) + le(UInt32(8_000)) + le(UInt32(16_000))
        wav += le(UInt16(2)) + le(UInt16(16)) + Data("data".utf8) + le(UInt32(samples.count))
        return wav + samples
    }()
}
