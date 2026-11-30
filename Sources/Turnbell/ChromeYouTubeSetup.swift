import AppKit
import SwiftUI

@MainActor final class ChromeYouTubeSetup: ObservableObject {
    static let shared = ChromeYouTubeSetup()
    static let hostName = "com.g4nesh.notch.youtube"
    static let extensionID = "dodhlgagbfelkankchplgnhkpkelligh"

    private let support = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
    var extensionFolder: URL { support.appendingPathComponent("Turnbell/YouTube") }
    private var registration: URL { support.appendingPathComponent("Google/Chrome/NativeMessagingHosts/\(Self.hostName).json") }
    @Published private(set) var ready = false
    @Published private(set) var error: String?

    func restore() {
        if FileManager.default.fileExists(atPath: registration.path) { prepare() }
    }

    // Chrome remembers the path selected in Load unpacked. Keep that path stable when the app is upgraded.
    func prepare() {
        do {
            let fm = FileManager.default
            let bundled = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/YouTube")
            let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/notch-chrome-host")
            guard fm.isExecutableFile(atPath: helper.path),
                  fm.fileExists(atPath: bundled.appendingPathComponent("manifest.json").path) else {
                throw CocoaError(.fileNoSuchFile)
            }
            try fm.createDirectory(at: extensionFolder, withIntermediateDirectories: true)
            // Publish the manifest after its scripts, including on a retry after an interrupted copy.
            for name in ["content.js", "background.js", "manifest.json"] {
                let data = try Data(contentsOf: bundled.appendingPathComponent(name))
                let target = extensionFolder.appendingPathComponent(name)
                if (try? Data(contentsOf: target)) != data { try data.write(to: target, options: .atomic) }
            }
            let config: [String: Any] = [
                "name": Self.hostName, "description": "Local YouTube playback state for the MacBook notch",
                "path": helper.path, "type": "stdio",
                "allowed_origins": ["chrome-extension://\(Self.extensionID)/"]
            ]
            let manifest = try JSONSerialization.data(withJSONObject: config, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            try fm.createDirectory(at: registration.deletingLastPathComponent(), withIntermediateDirectories: true)
            if (try? Data(contentsOf: registration)) != manifest { try manifest.write(to: registration, options: .atomic) }
            ready = true
            error = nil
        } catch {
            ready = false
            self.error = "Couldn’t prepare the Chrome connection. " + error.localizedDescription
        }
    }

    func openExtensions() {
        prepare()
        guard ready else { return }
        guard let chrome = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.google.Chrome") else {
            error = "Google Chrome is not installed."
            return
        }
        // Chrome accepts its extension manager URL through its regular command-line launcher even when already open.
        let launcher = Process()
        launcher.executableURL = chrome.appendingPathComponent("Contents/MacOS/Google Chrome")
        launcher.arguments = ["--new-tab", "chrome://extensions/"]
        do { try launcher.run() } catch { self.error = error.localizedDescription }
    }
}

@MainActor struct ChromeYouTubeSettings: View {
    @ObservedObject private var setup = ChromeYouTubeSetup.shared
    @ObservedObject private var audio = SystemAudio.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("YouTube in Chrome").fontWeight(.semibold)
                    Text(audio.browserConnected ? "Receiving playback signals" : "Use the video’s play and pause signals.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button(audio.browserConnected ? "Manage…" : "Set up…") { setup.openExtensions() }
            }
            if setup.ready && !audio.browserConnected {
                Text("In Chrome Extensions, turn on Developer mode and choose Load unpacked.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Copy extension folder path") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(setup.extensionFolder.path, forType: .string)
                }.buttonStyle(.link).font(.caption)
            }
            if let error = setup.error { Text(error).font(.caption).foregroundStyle(.orange) }
        }
    }
}
