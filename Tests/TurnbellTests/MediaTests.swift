import Foundation
import Testing
@testable import Turnbell

private final class MediaFixture: @unchecked Sendable {
    private let lock = NSLock()
    private var allowed = false
    private var prompts = 0
    private var queries = 0
    private var commands = [String]()
    private var track = MediaTrack(player: .spotify, title: "New day", artist: "Evening", isPlaying: true)

    var client: MediaPlayerClient {
        MediaPlayerClient(running: { $0 == .spotify ? 101 : 102 }, installed: { _ in nil },
            access: { [self] _, ask in lock.withLock {
                if ask { allowed = true; prompts += 1 }
                return allowed ? .allowed : .ask
            } },
            read: { [self] player, _ in lock.withLock { queries += 1; return player == .spotify ? track : nil } },
            send: { [self] player, pid, command in lock.withLock {
                commands.append("\(player.name) \(pid) \(command.rawValue)")
                if command == .pause { track.isPlaying = false }
            } })
    }

    var calls: (asked: Int, read: Int, sent: [String]) { lock.withLock { (prompts, queries, commands) } }
}

@MainActor private func eventually(_ predicate: () -> Bool) async -> Bool {
    for _ in 0..<150 {
        if predicate() { return true }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
    return false
}

@Test @MainActor func idleProbeNeverRequestsAutomationOrStartsPlayback() async {
    let fixture = MediaFixture()
    let media = MediaController(client: fixture.client, observe: false)
    media.refresh()
    #expect(await eventually { media.permissions[.spotify] == .ask && media.permissions[.music] == .ask })
    #expect(media.running == [.spotify, .music])
    #expect(media.nowPlaying == nil)
    #expect(fixture.calls.asked == 0)
    #expect(fixture.calls.read == 0)
    #expect(fixture.calls.sent.isEmpty)
    media.connect(.spotify)
    #expect(await eventually { media.isPlaying && media.nowPlaying?.title == "New day" })
    #expect(fixture.calls.asked == 1)
    #expect(fixture.calls.sent.isEmpty)
    media.control(.pause, in: .spotify)
    #expect(await eventually { media.nowPlaying?.isPlaying == false })
    #expect(fixture.calls.sent == ["Spotify 101 Paus"])
}

@Test @MainActor func playingBroadcastWinsOverAnInactivePlayerAndPreservesPauseMetadata() {
    let media = MediaController(client: MediaFixture().client, observe: false)
    media.receive(["Player State": "Playing", "Name": "First", "Artist": "One"], from: .spotify)
    media.receive(["Player State": "Paused", "Name": "Second", "Artist": "Two"], from: .music)
    #expect(media.nowPlaying?.player == .spotify)
    media.receive(["Player State": "Playing"], from: .music)
    #expect(media.nowPlaying == MediaTrack(player: .music, title: "Second", artist: "Two", isPlaying: true))
    media.receive(["Player State": "Stopped"], from: .music)
    #expect(media.nowPlaying?.player == .spotify)
    media.receive(["Player State": "Paused"], from: .spotify)
    #expect(media.nowPlaying == MediaTrack(player: .spotify, title: "First", artist: "One", isPlaying: false))
    media.receive(["Player State": "Stopped"], from: .spotify)
    #expect(media.nowPlaying == nil)
}

@Test @MainActor func compactPlayerUsesOutputOwnerUntilTransportReportsItStopped() {
    let media = MediaController(client: MediaFixture().client, observe: false)
    #expect(media.compactPlayer(outputPlayers: []) == nil)
    #expect(media.compactPlayer(outputPlayers: [.spotify]) == .spotify)
    media.receive(["Player State": "Playing"], from: .spotify)
    #expect(media.isPlaying && media.compactPlayer(outputPlayers: []) == .spotify)
    media.receive(["Player State": "Paused"], from: .spotify)
    #expect(!media.isPlaying)
    #expect(media.compactPlayer(outputPlayers: [.spotify]) == nil)
    #expect(media.compactPlayer(outputPlayers: [.spotify, .music]) == .music)
    media.receive(["Player State": "Stopped"], from: .music)
    #expect(media.compactPlayer(outputPlayers: [.spotify, .music]) == nil)
}

@Test @MainActor func closedOutputRetiresPlayingMetadataWithoutWaitingForAPlayerQuery() {
    let media = MediaController(client: MediaFixture().client, observe: false)
    media.receive(["Player State": "Playing", "Name": "Track"], from: .spotify)
    media.outputChanged([.spotify])
    media.outputChanged([])
    #expect(media.compactPlayer(outputPlayers: []) == nil)
    #expect(media.compactPlayer(outputPlayers: [.music]) == .music)
    media.outputChanged([.spotify])
    #expect(media.compactPlayer(outputPlayers: [.spotify]) == .spotify)
    media.outputChanged([])
    media.receive(["Player State": "Playing"], from: .spotify)
    #expect(media.compactPlayer(outputPlayers: []) == .spotify)
    media.outputChanged([.spotify])
    media.receive(["Player State": "Paused"], from: .spotify)
    #expect(media.compactPlayer(outputPlayers: [.spotify]) == nil)
    media.outputChanged([])
    media.outputChanged([.spotify])
    #expect(media.compactPlayer(outputPlayers: [.spotify]) == .spotify)
}

@Test @MainActor func pauseCommandAcknowledgementSettlesWithoutReadingTrackMetadataAgain() async {
    let fixture = MediaFixture()
    let media = MediaController(client: fixture.client, observe: false)
    media.connect(.spotify)
    #expect(await eventually { media.isPlaying && media.permissions[.music] == .allowed })
    let queries = fixture.calls.read
    media.control(.pause, in: .spotify)
    #expect(await eventually { !media.busy })
    #expect(media.compactPlayer(outputPlayers: [.spotify]) == nil)
    #expect(media.nowPlaying == MediaTrack(player: .spotify, title: "New day", artist: "Evening", isPlaying: false))
    #expect(fixture.calls.read == queries)
}

@Test @MainActor func newerTransportBroadcastWinsOverAnEarlierControlAcknowledgement() async {
    let fixture = MediaFixture()
    let media = MediaController(client: fixture.client, observe: false)
    media.connect(.spotify)
    #expect(await eventually { media.isPlaying })
    media.control(.pause, in: .spotify)
    media.receive(["Player State": "Playing", "Name": "Next track"], from: .spotify)
    #expect(await eventually { !media.busy })
    #expect(media.nowPlaying?.isPlaying == true && media.nowPlaying?.title == "Next track")
}

@Test @MainActor func sleepDiscardsUnansweredControlAndRestoresPlayerAfterWake() async {
    let gate = DispatchSemaphore(value: 0)
    let lock = NSLock()
    var waiting = false, finished = false, sent = false
    let client = MediaPlayerClient(running: { $0 == .spotify ? 101 : nil }, installed: { _ in nil },
        access: { _, ask in
            if ask {
                lock.withLock { waiting = true }
                _ = gate.wait(timeout: .now() + 5)
                lock.withLock { finished = true }
            }
            return .allowed
        }, read: { player, _ in MediaTrack(player: player, title: "After wake", artist: "", isPlaying: true) },
        send: { _, _, _ in lock.withLock { sent = true } })
    let media = MediaController(client: client, observe: false)
    media.control(.pause, in: .spotify)
    #expect(await eventually { lock.withLock { waiting } })
    media.suspend()
    media.receive(["Player State": "Playing", "Name": "Old broadcast"], from: .spotify)
    #expect(!media.busy && media.nowPlaying == nil)
    media.resume()
    #expect(await eventually { media.nowPlaying?.title == "After wake" })
    gate.signal()
    #expect(await eventually { lock.withLock { finished } })
    #expect(!media.busy && media.isPlaying)
    #expect(lock.withLock { !sent })
}

@Test @MainActor func rapidWakeCyclesCoalesceUnansweredPlayerReadsAndRefreshOnce() async {
    let gate = DispatchSemaphore(value: 0)
    let lock = NSLock()
    var count = 0
    let client = MediaPlayerClient(running: { $0 == .spotify ? 101 : nil }, installed: { _ in nil },
        access: { _, _ in .allowed }, read: { player, _ in
            let first = lock.withLock { count += 1; return count == 1 }
            if first { _ = gate.wait(timeout: .now() + 5) }
            return .init(player: player, title: first ? "Before" : "After", artist: "", isPlaying: true)
        }, send: { _, _, _ in })
    let media = MediaController(client: client, observe: false)
    media.refresh()
    #expect(await eventually { lock.withLock { count == 1 } })
    for _ in 0..<40 { media.suspend(); media.resume() }
    await Task.yield()
    #expect(lock.withLock { count == 1 })
    #expect(media.nowPlaying == nil)
    gate.signal()
    #expect(await eventually { media.nowPlaying?.title == "After" })
    #expect(lock.withLock { count == 2 })
}
