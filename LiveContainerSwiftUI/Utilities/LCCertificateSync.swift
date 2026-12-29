// Personal build (2026-12): keep LiveContainer's JIT-less certificate in step with the built-in SideStore.
//
// When the built-in SideStore re-provisions or refreshes (new certificate, new serial, new password),
// it writes the new PKCS#12 to the keychain (service "com.kdt.livecontainer"), but LiveContainer kept
// using the copy it imported earlier into the app group (LCCertificateData). Apps signed with the old,
// now revoked certificate then fail to launch in JIT-less mode until the user re-imports by hand.
//
// This checks the keychain on launch and whenever LiveContainer becomes active, and replaces the stored
// certificate when it differs. It only overwrites a certificate that came from the built-in SideStore
// (or one of unknown origin, imported by an older build); a certificate imported from a file is never
// replaced automatically. The new certificate must open with its password and belong to the same team.

import Foundation
import Security
import UIKit

@objc public final class LCCertificateSync: NSObject {
    static let sourceKey = "LCCertificateSource"
    static let builtInSource = "built-in SideStore"
    private static var observer: NSObjectProtocol?
    private static let queue = DispatchQueue(label: "com.kdt.livecontainer.certsync")

    /// Call once at startup. Runs a check now and on every return to the foreground.
    @objc public static func start() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification,
                                                          object: nil, queue: .main) { _ in
            DispatchQueue.global(qos: .utility).async { syncIfNeeded() }
        }
        DispatchQueue.global(qos: .utility).async { syncIfNeeded() }
    }

    static func readKeychain(_ account: String) -> (OSStatus, Data?) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecAttrService as String: "com.kdt.livecontainer",
            kSecAttrSynchronizable as String: kSecAttrSynchronizableAny
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        return (status, item as? Data)
    }

    /// Returns true if the stored certificate was replaced.
    @discardableResult
    @objc public static func syncIfNeeded() -> Bool {
        guard UserDefaults.sideStoreExist() else { return false }
        return queue.sync { () -> Bool in
            let defaults = LCUtils.appGroupUserDefault
            // Only keep an existing JIT-less setup current; never turn JIT-less on by surprise.
            guard let stored = defaults.data(forKey: "LCCertificateData") else { return false }
            let source = defaults.string(forKey: sourceKey)
            guard source == nil || source == builtInSource else { return false }

            let (status, keychainCert) = readKeychain("signingCertificate")
            guard status == errSecSuccess, let newCert = keychainCert, !newCert.isEmpty else {
                if status != errSecItemNotFound {
                    LCDiagLog.error(.signing, "cert sync: keychain status \(status)")
                }
                return false
            }
            var newPassword = ""
            let (pwStatus, pwData) = readKeychain("signingCertificatePassword")
            if pwStatus == errSecSuccess, let pwData, let pw = String(data: pwData, encoding: .utf8) {
                newPassword = pw
            }
            let storedPassword = defaults.string(forKey: "LCCertificatePassword") ?? ""
            if newCert == stored && newPassword == storedPassword {
                if source == nil { defaults.set(builtInSource, forKey: sourceKey) }
                return false
            }

            guard let newTeam = LCUtils.getCertTeamId(withKeyData: newCert, password: newPassword) else {
                LCDiagLog.error(.signing, "cert sync: built-in SideStore certificate (\(newCert.count) bytes) does not open with its password; keeping the old one")
                return false
            }
            if let lcTeam = LCSharedUtils.teamIdentifier(), lcTeam != newTeam {
                LCDiagLog.error(.signing, "cert sync: built-in SideStore certificate is for team \(newTeam), LiveContainer is \(lcTeam); keeping the old one")
                return false
            }

            defaults.set(newCert, forKey: "LCCertificateData")
            defaults.set(newPassword, forKey: "LCCertificatePassword")
            defaults.set(NSDate.now, forKey: "LCCertificateUpdateDate")
            defaults.set(builtInSource, forKey: sourceKey)
            UserDefaults.standard.set(LCSharedUtils.appGroupID(), forKey: "LCAppGroupID")
            LCDiagLog.info(.signing, "cert sync: picked up the new certificate from the built-in SideStore (team \(newTeam), \(stored.count) -> \(newCert.count) bytes); apps are re-signed on next launch")
            return true
        }
    }
}
