import SwiftUI
import UniformTypeIdentifiers

/// Settings → JIT when the enabler is "Built in": the pairing file and what it can and can't do.
struct LCBuiltInJITSettingsView: View {
    @ObservedObject private var jit = LCBuiltInJITService.shared
    @ObservedObject private var pairing = LCBuiltInPairingHost.shared
    @State private var picking = false

    private static let types: [UTType] = [
        UTType(filenameExtension: "mobiledevicepairing", conformingTo: .data),
        UTType(filenameExtension: "mobiledevicepair", conformingTo: .data),
        .propertyList, .xml, .data,
    ].compactMap { $0 }

    var body: some View {
        Section {
            HStack {
                Text("Pairing file")
                Spacer()
                Text(jit.pairingSource).foregroundStyle(.secondary)
            }
            if pairing.running {
                Text(pairing.status)
                if let code = pairing.code {
                    HStack {
                        Text("Code, if Settings asks")
                        Spacer()
                        Text(code).monospacedDigit().textSelection(.enabled)
                    }
                }
                Button("Open Settings") { Task { await LCBuiltInPairingHost.openSettings() } }
                Button("Cancel pairing", role: .cancel) { pairing.cancel() }
            } else {
                if LCBuiltInPairingHost.isSupported {
                    Button("Pair on this device") { pairing.start() }
                    if !pairing.status.isEmpty { Text(pairing.status) }
                }
                Button("Import pairing file") { picking = true }
                Button(jit.busy ? "Checking…" : "Check Built-in JIT") { check() }
                    .disabled(jit.busy)
                if jit.hasOwnPairing {
                    Button("Remove LiveContainer's pairing file", role: .destructive) { jit.removePairing() }
                }
                if !jit.status.isEmpty { Text(jit.status) }
            }
        } header: {
            Text("Built in JIT")
        } footer: {
            Text(Self.explanation)
        }
        .onAppear { jit.refresh() }
        .fileImporter(isPresented: $picking, allowedContentTypes: Self.types) { result in
            if case .success(let url) = result { jit.importPairing(from: url) }
        }
    }

    private func check() {
        jit.status = ""
        Task {
            let problem = await jit.prepare { jit.status = $0 }
            jit.status = problem ?? "Ready."
        }
    }

    private static var explanation: String {
        var text = "Turns JIT on with no computer and no other app (iOS 17.4 or later). LocalDevVPN, or another loopback VPN at 10.7.0.1, must be connected, on Wi-Fi or airplane mode (not mobile data alone).\n\n"
        if LCBuiltInPairingHost.isSupported {
            text += "To pair: be on Wi-Fi with Developer Mode on, tap Pair on this device and allow Local Network and notifications. Then in Settings → Privacy & Security → Developer Mode, scroll down, tap “Pair with LiveContainer” and enter your passcode. The VPN isn't needed to pair."
        } else {
            text += "Pairing on the device needs iOS 27 or later. Here, import a pairing file made on a computer, or use the one SideStore has."
        }
        text += " Without its own file, LiveContainer uses SideStore's. From iOS 26.4 an old-style (lockdown) pairing file may not connect."
        if LCBuiltInJIT.hasTXM() {
            text += "\n\nThis device has TXM, so the debugger has to stay attached. Apps that need JIT open in multitask mode: keep LiveContainer open and the VPN on while you use them. Only apps that use the universal JIT script work. Classic Mode and 32-bit apps don't."
        }
        return text
    }
}
