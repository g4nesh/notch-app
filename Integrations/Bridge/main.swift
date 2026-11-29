import CryptoKit
import Darwin
import Foundation

typealias Object = [String: Any]

struct BridgeError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

enum Provider: String {
    case codex, claude

    var settings: URL {
        let directory: URL
        switch self {
        case .codex:
            directory = directoryFromEnvironment("CODEX_HOME") ?? home.appendingPathComponent(".codex")
            return directory.appendingPathComponent("hooks.json").resolvingSymlinksInPath()
        case .claude:
            directory = directoryFromEnvironment("CLAUDE_CONFIG_DIR") ?? home.appendingPathComponent(".claude")
            return directory.appendingPathComponent("settings.json").resolvingSymlinksInPath()
        }
    }

    var command: String {
        // Hook hosts run this through a shell. A user's home path may include spaces or quotes.
        let quotedPath = installedHelper.path.replacingOccurrences(of: "'", with: "'\\''")
        return "'\(quotedPath)' deliver \(rawValue)"
    }
}

let files = FileManager.default
func directoryFromEnvironment(_ key: String) -> URL? {
    guard let path = ProcessInfo.processInfo.environment[key], path.hasPrefix("/") else { return nil }
    return URL(fileURLWithPath: path, isDirectory: true)
}

let home = directoryFromEnvironment("HOME") ?? files.homeDirectoryForCurrentUser
let support = home.appendingPathComponent("Library/Application Support/Turnbell", isDirectory: true)
let installedHelper = support.appendingPathComponent("bin/turnbell-hook")
let inbox = directoryFromEnvironment("TURNBELL_INBOX") ?? support.appendingPathComponent("Inbox", isDirectory: true)

func makeDirectory(_ directory: URL) throws {
    try files.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
}

func readIfPresent(_ url: URL) throws -> Data? {
    do { return try Data(contentsOf: url) }
    catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {
        return nil
    }
}

// Create the temporary file with its final permissions before writing any content.
// rename(2) publishes the complete file in a single step on the same filesystem.
func writeAtomically(_ data: Data, to url: URL, mode: mode_t) throws {
    let directory = url.deletingLastPathComponent()
    try makeDirectory(directory)
    let temporary = directory.appendingPathComponent(".turnbell-\(UUID().uuidString).tmp")
    let descriptor = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
    guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    defer { _ = unlink(temporary.path) }
    let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    try file.write(contentsOf: data)
    guard fchmod(descriptor, mode) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    try file.close()
    guard rename(temporary.path, url.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
}

func ensureHelperInstalled() throws {
    guard let executable = Bundle.main.executableURL else { throw BridgeError("Could not locate the hook executable.") }
    let executableData = try Data(contentsOf: executable)
    if try readIfPresent(installedHelper) == executableData, files.isExecutableFile(atPath: installedHelper.path) { return }
    try writeAtomically(executableData, to: installedHelper, mode: 0o700)
}

func withSetupLock(_ perform: () throws -> Void) throws {
    try makeDirectory(support)
    let descriptor = open(support.appendingPathComponent(".integration-lock").path, O_CREAT | O_RDWR, 0o600)
    guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    defer { close(descriptor) }
    guard flock(descriptor, LOCK_EX) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    try perform()
}

struct Configuration {
    let url: URL
    let original: Data?
    var root: Object
    var hooks: Object
    var groups: [Object]

    init(_ provider: Provider) throws {
        url = provider.settings
        original = try readIfPresent(url)
        root = [:]
        hooks = [:]
        groups = []
        if let original {
            guard let object = (try? JSONSerialization.jsonObject(with: original)) as? Object else {
                throw BridgeError("Expected a JSON object at \(url.path). Correct its syntax and try again.")
            }
            root = object
        }
        if let existing = root["hooks"] {
            guard let object = existing as? Object else { throw BridgeError("Expected a hooks object at \(url.path).") }
            hooks = object
        }
        if let existing = hooks["Stop"] {
            guard let items = existing as? [Object], items.allSatisfy({ $0["hooks"] is [Object] }) else {
                throw BridgeError("Expected an array of Stop hook groups at \(url.path).")
            }
            groups = items
        }
    }

    func contains(_ provider: Provider) -> Bool {
        groups.contains { group in
            let handlers = group["hooks"] as? [Object] ?? []
            return handlers.contains { matches($0, provider) }
        }
    }

    mutating func remove(_ provider: Provider) {
        groups = groups.compactMap { group in
            guard let handlers = group["hooks"] as? [Object] else { return group }
            let keep = handlers.filter { !matches($0, provider) }
            guard keep.count < handlers.count else { return group }
            guard !keep.isEmpty else { return nil }
            var edited = group
            edited["hooks"] = keep
            return edited
        }
    }

    private func matches(_ handler: Object, _ provider: Provider) -> Bool {
        handler["type"] as? String == "command" && handler["command"] as? String == provider.command
    }

    mutating func save() throws {
        if groups.isEmpty { hooks.removeValue(forKey: "Stop") }
        else { hooks["Stop"] = groups }
        root["hooks"] = hooks
        var data = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        data.append(0x0a)
        guard try readIfPresent(url) == original else {
            throw BridgeError("\(url.lastPathComponent) changed during setup. Please retry.")
        }
        let attributes = try original.map { _ in try files.attributesOfItem(atPath: url.path) }
        let permissions = (attributes?[.posixPermissions] as? NSNumber)?.uint16Value ?? 0o600
        try writeAtomically(data, to: url, mode: permissions)
    }
}

func configure(_ action: String, _ provider: Provider) throws {
    var configuration = try Configuration(provider)
    let configured = configuration.contains(provider)
    switch action {
    case "install":
        try ensureHelperInstalled()
        if !configured {
            configuration.groups.append(["hooks": [["type": "command", "command": provider.command]]])
            try configuration.save()
        }
        print("installed")
    case "remove":
        if configured {
            configuration.remove(provider)
            try configuration.save()
        }
        print("not installed")
    default:
        print(configured && files.isExecutableFile(atPath: installedHelper.path) ? "installed" : "not installed")
    }
}

struct StopInput: Decodable {
    let hook_event_name: String
    let cwd: String?
    let session_id: String?
    let turn_id: String?
}

func eventID(_ input: StopInput, _ provider: Provider) -> UUID {
    // Newer hosts supply stable turn IDs, allowing the app to recognize a repeated delivery.
    guard let session = input.session_id, let turn = input.turn_id, !turn.isEmpty else { return UUID() }
    let key = [provider.rawValue, session, turn].joined(separator: "\u{0}")
    var bytes = Array(SHA256.hash(data: Data(key.utf8)).prefix(16))
    bytes[6] = (bytes[6] & 0x0f) | 0x80
    bytes[8] = (bytes[8] & 0x3f) | 0x80
    return bytes.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
}

func deliver(_ provider: Provider) throws {
    let input = try JSONDecoder().decode(StopInput.self, from: FileHandle.standardInput.readDataToEndOfFile())
    guard input.hook_event_name == "Stop" else { print("{}"); return }
    let id = eventID(input, provider).uuidString.lowercased()
    let name = ((input.cwd ?? "") as NSString).lastPathComponent
        .components(separatedBy: .controlCharacters).joined(separator: " ")
        .trimmingCharacters(in: .whitespacesAndNewlines)
    let clock = ISO8601DateFormatter()
    clock.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    var event = [
        "id": id,
        "source": provider.rawValue,
        "project": name.isEmpty || name == "/" ? "Workspace" : String(name.prefix(120)),
        "finishedAt": clock.string(from: Date())
    ]
    if let session = input.session_id, !session.isEmpty, session.utf8.count <= 256 {
        event["sessionID"] = session
    }
    let target = inbox.appendingPathComponent("\(id).json")
    if !files.fileExists(atPath: target.path) {
        try writeAtomically(JSONEncoder().encode(event), to: target, mode: 0o600)
    }
    // Both providers accept an empty JSON decision and may proceed with their normal flow.
    print("{}")
}

do {
    let arguments = Array(CommandLine.arguments.dropFirst())
    guard arguments.count == 2, let provider = Provider(rawValue: arguments[1]) else {
        throw BridgeError("Usage: turnbell-hook <install|remove|status|deliver> <codex|claude>")
    }
    switch arguments[0] {
    case "deliver": try deliver(provider)
    case "status": try configure("status", provider)
    case "install", "remove": try withSetupLock { try configure(arguments[0], provider) }
    default: throw BridgeError("Unknown action. Choose install, remove, status, or deliver.")
    }
} catch {
    FileHandle.standardError.write(Data("Turnbell: \(error.localizedDescription)\n".utf8))
    exit(1)
}
