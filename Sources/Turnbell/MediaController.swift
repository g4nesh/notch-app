import AppKit
import Combine
import OSLog
import SwiftUI

@MainActor
final class MediaController: ObservableObject {
    static let shared = MediaController()

    @Published private(set) var nowPlaying: MediaTrack?
    @Published private(set) var running: [MediaPlayer] = []
    @Published private(set) var installed: [MediaPlayer] = []
    @Published private(set) var permissions: [MediaPlayer: MediaAccess] = [:]
    @Published private(set) var busy = false
    @Published private(set) var error: String?
    var isPlaying: Bool { nowPlaying?.isPlaying == true }

    private let client: MediaPlayerClient
    // An explicitly paused or stopped player can keep its Core Audio stream open.
    @Published private var inactivePlayers = Set<MediaPlayer>()
    // Once a player's output closes, its last "playing" metadata can outlive
    // the sound. A new output or an explicit play event starts the wings again.
    @Published private var endedOutputs = Set<MediaPlayer>()
    private var previousOutputs = Set<MediaPlayer>()
    private var tracks: [MediaTrack] = [] // Most recently changed first; playing takes priority over paused.
    private var versions: [MediaPlayer: UInt] = [:]
    private var processes: [MediaPlayer: pid_t] = [:]
    private var reading: [MediaPlayer: (request: UUID, pid: pid_t)] = [:]
    private var readGeneration = 0
    private var tokens: [(NotificationCenter, NSObjectProtocol)] = []
    private var outputSubscription: AnyCancellable?
    private var suspended = false
    private var commandRequest: UUID?
    private var commandTask: Task<(MediaAccess, String?), Never>?

    init(client: MediaPlayerClient = .system, observe: Bool = true) {
        self.client = client
        installed = MediaPlayer.allCases.filter { client.installed($0) != nil }
        if observe {
            let broadcasts = DistributedNotificationCenter.default()
            for player in MediaPlayer.allCases {
                let token = broadcasts.addObserver(forName: player.broadcast, object: nil, queue: .main) { [weak self] note in
                    MainActor.assumeIsolated { self?.receive(note.userInfo ?? [:], from: player) }
                }
                tokens.append((broadcasts, token))
            }
            let workspace = NSWorkspace.shared.notificationCenter
            for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
                let token = workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                    let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                    if MediaPlayer(rawValue: app?.bundleIdentifier ?? "") != nil {
                        MainActor.assumeIsolated { self?.refresh() }
                    }
                }
                tokens.append((workspace, token))
            }
            refresh()
            let audio = SystemAudio.shared
            previousOutputs = audio.outputPlayers
            outputSubscription = audio.$state.map(\.outputPlayers).removeDuplicates().dropFirst().sink { [weak self] players in
                self?.outputChanged(players)
            }
        }
    }

    convenience init(preview track: MediaTrack) {
        let sandbox = MediaPlayerClient(running: { $0 == track.player ? 1 : nil }, installed: { _ in nil },
            access: { _, _ in .allowed }, read: { _, _ in track }, send: { _, _, _ in })
        self.init(client: sandbox, observe: false)
        tracks = [track]
        nowPlaying = track
        running = [track.player]
    }

    deinit { for (center, token) in tokens { center.removeObserver(token) } }

    func suspend() {
        guard !suspended else { return }
        suspended = true
        commandTask?.cancel()
        commandTask = nil
        commandRequest = nil
        // Keep an outstanding probe's slot until its call actually returns. A slow
        // player can otherwise accumulate a new Apple Event on every lid cycle.
        readGeneration &+= 1
        processes.removeAll()
        tracks.removeAll()
        inactivePlayers.removeAll()
        endedOutputs.removeAll()
        previousOutputs.removeAll()
        nowPlaying = nil
        running = []
        busy = false
        error = nil
    }

    func resume() {
        guard suspended else { return }
        suspended = false
        refresh()
    }

    func compactPlayer(outputPlayers: Set<MediaPlayer>) -> MediaPlayer? {
        if let current = nowPlaying, current.isPlaying, !endedOutputs.contains(current.player) { return current.player }
        return MediaPlayer.allCases.first { outputPlayers.contains($0) && !inactivePlayers.contains($0) }
    }

    func outputChanged(_ outputs: Set<MediaPlayer>) {
        guard !suspended, outputs != previousOutputs else { return }
        // A pause suppresses a stream left running, but a genuinely reopened
        // stream is fresh evidence when a player's resume broadcast is late.
        let inactive = inactivePlayers.subtracting(endedOutputs.intersection(outputs))
        if inactive != inactivePlayers { inactivePlayers = inactive }
        let ended = endedOutputs.union(previousOutputs.subtracting(outputs)).subtracting(outputs)
        previousOutputs = outputs
        if ended != endedOutputs { endedOutputs = ended }
        refresh()
    }

    func refresh() {
        guard !suspended else { return }
        var available: [MediaPlayer] = []
        for player in MediaPlayer.allCases {
            let pid = client.running(player)
            if processes[player] != pid {
                processes[player] = pid
                if endedOutputs.contains(player) { endedOutputs.remove(player) }
                versions[player, default: 0] &+= 1
                permissions[player] = nil
                if reading[player]?.pid != pid { reading[player] = nil }
                update(nil, for: player, observed: false)
            }
            guard let pid else { continue }
            available.append(player)
            guard !busy, reading[player] == nil else { continue }
            let request = UUID()
            reading[player] = (request, pid)
            let generation = readGeneration
            let version = versions[player, default: 0]
            Task {
                let (access, track, didRead) = await Self.snapshot(client, player, pid, requestAccess: false)
                guard reading[player]?.request == request else { return }
                reading[player] = nil
                guard !suspended else { return }
                guard readGeneration == generation, client.running(player) == pid else { refresh(); return }
                if permissions[player] != access { permissions[player] = access }
                // A newer song broadcast wins over an earlier metadata query.
                if didRead, versions[player, default: 0] == version { update(track, for: player) }
            }
        }
        if running != available { running = available }
    }

    // Public player notifications deliver track changes even before the user grants control permission.
    func receive(_ info: [AnyHashable: Any], from player: MediaPlayer) {
        guard !suspended, let pid = client.running(player), let state = (info["Player State"] as? String)?.lowercased() else { return }
        if processes[player] != pid { refresh() }
        versions[player, default: 0] &+= 1
        switch state {
        case "stopped": update(nil, for: player)
        case "playing", "paused":
            if state == "playing", endedOutputs.contains(player) { endedOutputs.remove(player) }
            let known = tracks.first { $0.player == player }
            let title = (info["Name"] as? String).flatMap({ $0.isEmpty ? nil : $0 }) ?? known?.title ?? ""
            let artist = info["Artist"] as? String ?? (title == known?.title ? known?.artist : nil) ?? ""
            update(MediaTrack(player: player, title: title, artist: artist, isPlaying: state == "playing"), for: player)
            if title.isEmpty { refresh() }
        default: refresh()
        }
    }

    private func update(_ track: MediaTrack?, for player: MediaPlayer, observed: Bool = true) {
        let inactive = observed && track?.isPlaying != true
        if inactive != inactivePlayers.contains(player) {
            if inactive { inactivePlayers.insert(player) } else { inactivePlayers.remove(player) }
        }
        guard tracks.first(where: { $0.player == player }) != track else { return }
        tracks.removeAll { $0.player == player }
        if let track { tracks.insert(track, at: 0) }
        let selected = tracks.first(where: \.isPlaying) ?? tracks.first
        if selected != nowPlaying { nowPlaying = selected }
    }

    private static func snapshot(_ client: MediaPlayerClient, _ player: MediaPlayer, _ pid: pid_t,
                                 requestAccess: Bool) async -> (MediaAccess, MediaTrack?, Bool) {
        await Task.detached(priority: .utility) {
            let access = client.access(pid, requestAccess)
            guard access == .allowed else { return (access, nil, false) }
            do { return (access, try client.read(player, pid), true) }
            catch { return (access, nil, false) }
        }.value
    }

    func connect(_ player: MediaPlayer) { perform(nil, in: player) }
    func control(_ command: MediaCommand, in player: MediaPlayer) { perform(command, in: player) }

    private func perform(_ command: MediaCommand?, in player: MediaPlayer) {
        guard !suspended, !busy, let pid = client.running(player) else { refresh(); return }
        busy = true
        reading[player] = nil
        error = nil
        versions[player, default: 0] &+= 1
        let version = versions[player]
        let client = self.client
        let request = UUID()
        commandRequest = request
        let task = Task.detached(priority: .userInitiated) { () -> (MediaAccess, String?) in
            guard !Task.isCancelled else { return (.unavailable, nil) }
            let access = client.access(pid, true)
            guard access == .allowed, !Task.isCancelled else { return (access, nil) }
            do {
                if let command { try client.send(player, pid, command) }
                return (access, nil)
            } catch {
                return (access, "\(player.name) couldn’t complete the playback command.")
            }
        }
        commandTask = task
        Task {
            let (access, result) = await task.value
            guard commandRequest == request else { return }
            commandRequest = nil
            commandTask = nil
            busy = false
            guard client.running(player) == pid else { refresh(); return }
            permissions[player] = access
            if command == nil {
                let log = Logger(subsystem: "com.g4nesh.Turnbell", category: "MediaConnection")
                log.notice("\(player.name, privacy: .public) control permission: \(String(describing: access), privacy: .public)")
            }
            error = result
            if access == .unavailable { error = "\(player.name) is unavailable." }
            if access == .allowed, result == nil, command == .play || command == .pause {
                // The command's reply confirms the transport state. A newer
                // broadcast may already have confirmed or superseded it.
                guard versions[player] == version else { return }
                let playing = command == .play
                if playing, endedOutputs.contains(player) { endedOutputs.remove(player) }
                if var track = tracks.first(where: { $0.player == player }) {
                    track.isPlaying = playing
                    update(track, for: player)
                    return
                }
                if !playing { update(nil, for: player); return }
                update(MediaTrack(player: player, title: "", artist: "", isPlaying: true), for: player)
            }
            refresh()
        }
    }

    func open(_ player: MediaPlayer) {
        guard let url = client.installed(player) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: .init()) { _, error in
            if error != nil { Task { @MainActor in self.error = "Couldn’t open \(player.name)." } }
        }
    }

    func openAutomationSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") {
            NSWorkspace.shared.open(url)
        }
    }
}
