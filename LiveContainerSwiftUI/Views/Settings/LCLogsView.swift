//
//  LCLogsView.swift
//  LiveContainerSwiftUI
//
//  Added 2026-12 for a personal build.
//

import SwiftUI

private struct LCLogFile: Identifiable {
    let url: URL
    let size: Int
    var id: String { url.path }
}

struct LCLogsView: View {
    @AppStorage("LCVerboseLogging") private var verbose = false
    @AppStorage("LCDisableCrashHandlers") private var disableCrashHandlers = false

    @State private var files: [LCLogFile] = []
    @State private var showShareSheet = false
    @State private var showClearAlert = false

    // LiveContainer's own logs, plus the app group folder used by LiveProcess (multitask)
    private var directories: [URL] {
        let own = LCPath.docPath.appendingPathComponent("Logs")
        let shared = LCPath.lcGroupDocPath.appendingPathComponent("Logs")
        return own.path == shared.path ? [own] : [own, shared]
    }

    var body: some View {
        List {
            Section {
                Toggle("Verbose logging", isOn: $verbose)
                Toggle("Disable crash catching", isOn: $disableCrashHandlers)
            } footer: {
                Text("Passwords, tokens and certificates are not logged. Crash catching also covers guest apps; disabling it takes effect after a relaunch. Logs are also visible in the Files app.")
            }

            Section {
                if files.isEmpty {
                    Text("No logs yet.")
                        .foregroundStyle(.secondary)
                }
                ForEach(files) { file in
                    NavigationLink {
                        LCLogFileView(url: file.url)
                    } label: {
                        HStack {
                            Text(file.url.lastPathComponent)
                            Spacer()
                            Text(ByteCountFormatter.string(fromByteCount: Int64(file.size), countStyle: .file))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            Section {
                Button("Share all logs") {
                    showShareSheet = true
                }
                .disabled(files.isEmpty)
                Button("Clear logs", role: .destructive) {
                    showClearAlert = true
                }
                .disabled(files.isEmpty)
            }
        }
        .navigationTitle("Logs")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            reload()
        }
        .onChange(of: verbose) { value in
            LCDiagLog.verbose = value
            // LiveProcess reads the setting from the app group
            LCUtils.appGroupUserDefault.set(value, forKey: "LCVerboseLogging")
        }
        .onChange(of: disableCrashHandlers) { value in
            LCUtils.appGroupUserDefault.set(value, forKey: "LCDisableCrashHandlers")
        }
        .sheet(isPresented: $showShareSheet) {
            ActivityViewController(activityItems: files.map { $0.url })
        }
        .alert("Clear logs?", isPresented: $showClearAlert) {
            Button("Clear logs", role: .destructive) {
                for directory in directories {
                    LCDiagLog.clearDirectory(directory.path)
                }
                reload()
            }
            Button("lc.common.cancel".loc, role: .cancel) {}
        }
    }

    private func reload() {
        var result: [LCLogFile] = []
        for directory in directories {
            let urls = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey])) ?? []
            for url in urls where url.pathExtension == "log" || url.pathExtension == "txt" {
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                // the crash marker stays around empty
                if size > 0 {
                    result.append(LCLogFile(url: url, size: size))
                }
            }
        }
        files = result.sorted { $0.url.lastPathComponent < $1.url.lastPathComponent }
    }
}

private struct LCLogFileView: View {
    let url: URL

    @State var text = ""
    @State var showShareSheet = false

    var body: some View {
        LCLogTextView(text: text)
            .navigationTitle(url.lastPathComponent)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        load()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showShareSheet = true
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                    }
                }
            }
            .onAppear {
                load()
            }
            .sheet(isPresented: $showShareSheet) {
                ActivityViewController(activityItems: [url])
            }
    }

    private func load() {
        let data = (try? Data(contentsOf: url)) ?? Data()
        // only show the end of big files, the whole file can be shared
        text = String(decoding: data.suffix(256 * 1024), as: UTF8.self)
    }
}

private struct LCLogTextView: UIViewRepresentable {
    let text: String

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        guard view.text != text else { return }
        view.text = text
        view.scrollRangeToVisible(NSRange(location: (text as NSString).length, length: 0))
    }
}
