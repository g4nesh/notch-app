import Foundation
import NotchCore
import Darwin

private let origin = "chrome-extension://dodhlgagbfelkankchplgnhkpkelligh/"

private struct BrowserState: Decodable {
    let version: Int
    let youtubePlaying: Bool
    let otherAudible: Bool
    let youtubeTabs: Int
    let lastYouTubeStop: Double?
}

private struct Snapshot: Encodable {
    let version = 1
    let youtubePlaying: Bool
    let otherAudible: Bool
    let youtubeTabs: Int
    let lastYouTubeStop: Double?
    let updatedAt: Double
    let browserPID: Int32?
    let browserBundleID: String?
}

private enum HostError: Error { case malformedFrame, invalidState }

private func readExactly(_ count: Int, allowEOF: Bool = false) throws -> Data? {
    var bytes = Data()
    while bytes.count < count {
        guard let next = try FileHandle.standardInput.read(upToCount: count - bytes.count), !next.isEmpty else {
            if allowEOF && bytes.isEmpty { return nil }
            throw HostError.malformedFrame
        }
        bytes.append(next)
    }
    return bytes
}

// Chrome native messaging prefixes each UTF-8 JSON message with a native-endian UInt32.
private func readMessage() throws -> BrowserState? {
    guard let header = try readExactly(4, allowEOF: true) else { return nil }
    let length = header.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
    guard length > 0, length <= 4096, let body = try readExactly(Int(length)) else { throw HostError.malformedFrame }
    let state = try JSONDecoder().decode(BrowserState.self, from: body)
    guard state.version == 1, (0...100000).contains(state.youtubeTabs),
          !state.youtubePlaying || state.youtubeTabs > 0 else { throw HostError.invalidState }
    return state
}

private func run() throws {
    guard CommandLine.arguments.dropFirst().first == origin else { throw HostError.invalidState }
    // The override keeps integration tests isolated from the user's installed app.
    let directory: URL
    if let path = ProcessInfo.processInfo.environment["NOTCH_CHROME_STATE_DIR"], !path.isEmpty {
        directory = URL(fileURLWithPath: path, isDirectory: true)
    } else {
        directory = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                appropriateFor: nil, create: false)
            .appendingPathComponent("Turnbell/BrowserPlayback", isDirectory: true)
    }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                           attributes: [.posixPermissions: 0o700])
    let file = directory.appendingPathComponent("\(getpid()).json")
    defer { try? FileManager.default.removeItem(at: file) }
    let browser = ChromeInstance.owning(getppid())
    let encoder = JSONEncoder()
    var lastStop: Double?
    var previousPlaying: Bool?
    while let state = try readMessage() {
        let now = Date().timeIntervalSince1970
        if previousPlaying == true && !state.youtubePlaying {
            lastStop = now
        } else if previousPlaying == nil, let reported = state.lastYouTubeStop, (0...30).contains(now - reported) {
            // Recover a stop that occurred while the native host was restarting.
            lastStop = reported
        }
        let snapshot = Snapshot(youtubePlaying: state.youtubePlaying, otherAudible: state.otherAudible,
                                youtubeTabs: state.youtubeTabs, lastYouTubeStop: lastStop, updatedAt: now,
                                browserPID: browser?.pid, browserBundleID: browser?.bundle)
        try encoder.encode(snapshot).write(to: file, options: .atomic)
        if previousPlaying == nil {
            let body = Data(#"{"ready":true}"#.utf8)
            var length = UInt32(body.count)
            var frame = Data(bytes: &length, count: MemoryLayout<UInt32>.size)
            frame.append(body)
            try FileHandle.standardOutput.write(contentsOf: frame)
        }
        previousPlaying = state.youtubePlaying
    }
}

umask(0o077)
signal(SIGPIPE, SIG_IGN)
do { try run() } catch { exit(1) }
