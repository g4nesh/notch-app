import NotchCore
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

    var eventNames: [String] {
        ["UserPromptSubmit", "PreToolUse", "Stop", "SessionEnd", self == .codex ? "Interrupt" : "StopFailure"]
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

    init(_ provider: Provider) throws {
        url = provider.settings
        original = try readIfPresent(url)
        root = [:]
        hooks = [:]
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
        for name in provider.eventNames {
            if let existing = hooks[name] {
                guard let groups = existing as? [Object], groups.allSatisfy({ $0["hooks"] is [Object] }) else {
                    throw BridgeError("Expected an array of \(name) hook groups at \(url.path).")
                }
            }
        }
    }

    func contains(_ provider: Provider, event: String) -> Bool {
        let groups = hooks[event] as? [Object] ?? []
        return groups.contains { group in
            let handlers = group["hooks"] as? [Object] ?? []
            return handlers.contains { matches($0, provider) }
        }
    }

    mutating func add(_ provider: Provider, event: String) {
        var groups = hooks[event] as? [Object] ?? []
        groups.append(["hooks": [["type": "command", "command": provider.command]]])
        hooks[event] = groups
    }

    mutating func remove(_ provider: Provider, event: String) {
        let groups = hooks[event] as? [Object] ?? []
        let remaining: [Object] = groups.compactMap { group in
            guard let handlers = group["hooks"] as? [Object] else { return group }
            let keep = handlers.filter { !matches($0, provider) }
            guard keep.count < handlers.count else { return group }
            guard !keep.isEmpty else { return nil }
            var edited = group
            edited["hooks"] = keep
            return edited
        }
        if remaining.isEmpty { hooks.removeValue(forKey: event) }
        else { hooks[event] = remaining }
    }

    private func matches(_ handler: Object, _ provider: Provider) -> Bool {
        handler["type"] as? String == "command" && handler["command"] as? String == provider.command
    }

    mutating func save() throws {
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
    let events = Dictionary(uniqueKeysWithValues: provider.eventNames.map {
        ($0, configuration.contains(provider, event: $0))
    })
    let helper = files.isExecutableFile(atPath: installedHelper.path)
    switch action {
    case "install":
        try ensureHelperInstalled()
        let missing = provider.eventNames.filter { events[$0] != true }
        for name in missing { configuration.add(provider, event: name) }
        if !missing.isEmpty { try configuration.save() }
        print("installed")
    case "remove":
        let installed = provider.eventNames.filter { events[$0] == true }
        for name in installed { configuration.remove(provider, event: name) }
        if !installed.isEmpty { try configuration.save() }
        print("not installed")
    case "inspect":
        let current = Bundle.main.executableURL.map { files.contentsEqual(atPath: $0.path, andPath: installedHelper.path) } ?? false
        let data = try JSONSerialization.data(withJSONObject: ["events": events, "helper": helper, "helperCurrent": current])
        print(String(decoding: data, as: UTF8.self))
    default:
        print(helper && events.values.allSatisfy { $0 } ? "installed" : "not installed")
    }
}

struct HookInput: Decodable {
    let hook_event_name: String
    let cwd: String?
    let session_id: String?
    let turn_id: String?
    let agent_id: String?
    let tool_name: String?
    let last_assistant_message: String?

    var session: String? {
        guard let id = session_id, !id.isEmpty, id.utf8.count <= 256 else { return nil }
        return id
    }

    var project: String {
        let name = ((cwd ?? "") as NSString).lastPathComponent
            .components(separatedBy: .controlCharacters).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty || name == "/" ? "Workspace" : String(name.prefix(120))
    }

    // Keep a small, local vocabulary. Custom tool names, commands, paths, and arguments stay out of the file.
    var toolStep: String {
        switch tool_name?.lowercased() {
        case "bash", "shell", "exec_command", "functions.exec_command": return "Shell requested"
        case "edit", "write", "apply_patch", "functions.apply_patch": return "File edit requested"
        case "read", "read_file": return "File read requested"
        case "glob", "grep", "websearch", "web_search": return "Search requested"
        case "agent", "spawn_agent": return "Agent requested"
        default: return "Tool requested"
        }
    }
}

let activityDirectory = inbox.deletingLastPathComponent().appendingPathComponent("Activity", isDirectory: true)

func withActivityLock(_ body: () throws -> Void) throws {
    // Serialize the read/modify/rename with the app's expired-session cleanup.
    let directory = activityDirectory.deletingLastPathComponent()
    try makeDirectory(directory)
    let descriptor = open(directory.appendingPathComponent(".activity-lock").path, O_CREAT | O_RDWR, 0o600)
    guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    defer { close(descriptor) }
    guard flock(descriptor, LOCK_EX) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    try body()
}

private struct ActiveTurn: Codable {
    let id: UUID
    let source: String
    let project: String
    let sessionID: String
    let turnID: String?
    let startedAt: Date
    var updatedAt: Date
    var lastTool: String?
}

func updateActivity(_ input: HookInput, _ provider: Provider) throws {
    guard let session = input.session else { return }
    let id = stableID([provider.rawValue, session])
    let url = activityDirectory.appendingPathComponent("\(id.uuidString.lowercased()).json")
    try withActivityLock {
        let current = try readIfPresent(url).flatMap { try? JSONDecoder().decode(ActiveTurn.self, from: $0) }
        let now = Date()
        switch input.hook_event_name {
        case "UserPromptSubmit":
            if let turn = input.turn_id, current?.turnID == turn { return }
            let next = ActiveTurn(id: id, source: provider.rawValue, project: input.project, sessionID: session,
                                  turnID: input.turn_id, startedAt: now, updatedAt: now)
            try writeAtomically(JSONEncoder().encode(next), to: url, mode: 0o600)
        case "PreToolUse":
            guard var next = current, input.turn_id == nil || next.turnID == input.turn_id else { return }
            next.lastTool = input.toolStep
            next.updatedAt = now
            try writeAtomically(JSONEncoder().encode(next), to: url, mode: 0o600)
        default:
            guard let current,
                  input.hook_event_name == "SessionEnd" || input.turn_id == nil || input.turn_id == current.turnID else { return }
            try files.removeItem(at: url)
        }
    }
}

func saveCompletion(_ input: HookInput, _ provider: Provider) throws {
    let id: UUID
    let env = ProcessInfo.processInfo.environment
    if provider == .codex, let session = input.session, let turn = input.turn_id, !turn.isEmpty {
        id = stableID(["codex", session.lowercased(), turn])
    } else if env["NOTCH_REPLY_PROVIDER"] == provider.rawValue,
       let session = input.session, env["NOTCH_REPLY_SESSION_ID"] == session.lowercased(),
       let raw = env["NOTCH_REPLY_ID"], let replyID = UUID(uuidString: raw) {
        id = replyID
    } else if let session = input.session, let turn = input.turn_id, !turn.isEmpty {
        id = stableID([provider.rawValue, session, turn])
    } else { id = UUID() }
    let clock = ISO8601DateFormatter()
    clock.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    var event = ["id": id.uuidString.lowercased(), "source": provider.rawValue, "project": input.project,
                 "finishedAt": clock.string(from: Date())]
    event["sessionID"] = input.session
    if let cwd = input.cwd, cwd.hasPrefix("/"), !cwd.contains("\u{0}"), cwd.utf8.count <= 4_096 {
        event["workingDirectory"] = cwd
    }
    event["summary"] = ResultText.excerpt(input.last_assistant_message)
    let target = inbox.appendingPathComponent("\(id.uuidString.lowercased()).json")
    if !files.fileExists(atPath: target.path) {
        try writeAtomically(JSONEncoder().encode(event), to: target, mode: 0o600)
    }
}

func deliver(_ provider: Provider) throws {
    let input = try JSONDecoder().decode(HookInput.self, from: FileHandle.standardInput.readDataToEndOfFile())
    if provider.eventNames.contains(input.hook_event_name), input.agent_id == nil {
        if input.hook_event_name == "Stop" { try saveCompletion(input, provider) }
        try updateActivity(input, provider)
    }
    print("{}")
}

do {
    let arguments = Array(CommandLine.arguments.dropFirst())
    // Upgrade the executable for existing connections. New installations remain opt-in.
    if arguments == ["update-helper"] {
        if files.fileExists(atPath: installedHelper.path) { try withSetupLock { try ensureHelperInstalled() } }
        exit(0)
    }
    guard arguments.count == 2, let provider = Provider(rawValue: arguments[1]) else {
        throw BridgeError("Usage: turnbell-hook <install|remove|status|inspect|deliver> <codex|claude>")
    }
    switch arguments[0] {
    case "deliver": try deliver(provider)
    case "status", "inspect": try configure(arguments[0], provider)
    case "install", "remove": try withSetupLock { try configure(arguments[0], provider) }
    default: throw BridgeError("Unknown action. Choose install, remove, status, inspect, or deliver.")
    }
} catch {
    FileHandle.standardError.write(Data("Hook: \(error.localizedDescription)\n".utf8))
    exit(1)
}
