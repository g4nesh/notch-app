import AppKit
import Carbon

enum MediaPlayer: String, CaseIterable {
    case spotify = "com.spotify.client"
    case music = "com.apple.Music"

    var name: String { self == .spotify ? "Spotify" : "Music" }
    var broadcast: Notification.Name {
        .init(self == .spotify ? "com.spotify.client.PlaybackStateChanged" : "com.apple.Music.playerInfo")
    }
    var eventClass: String { self == .spotify ? "spfy" : "hook" }

    static func audioSource(bundleID: String?) -> MediaPlayer? {
        guard let id = bundleID?.lowercased() else { return nil }
        if id == spotify.rawValue || id == "com.spotify.client.helper" || id.hasPrefix("com.spotify.client.helper.") {
            return .spotify
        }
        return id == music.rawValue.lowercased() ? .music : nil
    }
}

struct MediaTrack: Equatable {
    let player: MediaPlayer
    let title: String
    let artist: String
    var isPlaying: Bool
}

enum MediaCommand: String { case previous = "Prev", play = "Play", pause = "Paus", next = "Next" }

enum MediaAccess: Equatable { case allowed, ask, denied, unavailable }

/// Both players publish these event and property codes in the scripting dictionaries shipped in their apps.
/// Address the running process itself so a query cannot relaunch a player that quits between checks.
struct MediaPlayerClient {
    var running: (MediaPlayer) -> pid_t?
    var installed: (MediaPlayer) -> URL?
    var access: (pid_t, Bool) -> MediaAccess
    var read: (MediaPlayer, pid_t) throws -> MediaTrack?
    var send: (MediaPlayer, pid_t, MediaCommand) throws -> Void

    static let system = MediaPlayerClient(
        running: { NSRunningApplication.runningApplications(withBundleIdentifier: $0.rawValue).first(where: { !$0.isTerminated })?.processIdentifier },
        installed: { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0.rawValue) },
        access: { pid, ask in
            let target = NSAppleEventDescriptor(processIdentifier: pid)
            guard let desc = target.aeDesc else { return .unavailable }
            switch AEDeterminePermissionToAutomateTarget(desc, typeWildCard, typeWildCard, ask) {
            case noErr: return .allowed
            case OSStatus(errAEEventWouldRequireUserConsent): return .ask
            case OSStatus(errAEEventNotPermitted): return .denied
            default: return .unavailable
            }
        },
        read: { player, pid in
            let state = try property("pPlS", pid: pid)?.enumCodeValue
            guard state == code("kPSP") || state == code("kPSp") else { return nil }
            let title = try? property("pnam", parent: "pTrk", pid: pid)?.stringValue
            let artist = try? property("pArt", parent: "pTrk", pid: pid)?.stringValue
            return MediaTrack(player: player, title: title ?? "", artist: artist ?? "", isPlaying: state == code("kPSP"))
        },
        send: { player, pid, command in
            _ = try event(player.eventClass, command.rawValue, pid: pid)
        })

    private static func code(_ text: String) -> FourCharCode {
        text.utf8.reduce(0) { ($0 << 8) | UInt32($1) }
    }

    private static func property(_ name: String, parent: String? = nil, pid: pid_t) throws -> NSAppleEventDescriptor? {
        func reference(_ name: String, in container: NSAppleEventDescriptor?) throws -> NSAppleEventDescriptor {
            let spec = NSAppleEventDescriptor.record()
            spec.setDescriptor(.init(typeCode: typeProperty), forKeyword: AEKeyword(keyAEDesiredClass))
            spec.setDescriptor(.init(enumCode: OSType(formPropertyID)), forKeyword: AEKeyword(keyAEKeyForm))
            spec.setDescriptor(.init(typeCode: code(name)), forKeyword: AEKeyword(keyAEKeyData))
            spec.setDescriptor(container ?? .null(), forKeyword: AEKeyword(keyAEContainer))
            guard let value = spec.coerce(toDescriptorType: typeObjectSpecifier) else { throw CocoaError(.coderInvalidValue) }
            return value
        }
        let container = try parent.map { try reference($0, in: nil) }
        return try event("core", "getd", pid: pid, direct: reference(name, in: container))
    }

    private static func event(_ suite: String, _ command: String, pid: pid_t,
                              direct: NSAppleEventDescriptor? = nil) throws -> NSAppleEventDescriptor? {
        let descriptor = NSAppleEventDescriptor(eventClass: code(suite), eventID: code(command),
            targetDescriptor: .init(processIdentifier: pid), returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID))
        if let direct { descriptor.setParam(direct, forKeyword: keyDirectObject) }
        let noPrompt = NSAppleEventDescriptor.SendOptions(rawValue: UInt(kAEDoNotPromptForUserConsent))
        let reply = try descriptor.sendEvent(options: [.waitForReply, .neverInteract, .dontRecord, noPrompt], timeout: 2)
        if let status = reply.paramDescriptor(forKeyword: keyErrorNumber)?.int32Value, status != 0 {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
        return reply.paramDescriptor(forKeyword: keyDirectObject)
    }
}
