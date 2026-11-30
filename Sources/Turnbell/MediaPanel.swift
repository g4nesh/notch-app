import SwiftUI

struct MediaPanel: View {
    @Environment(\.notchAccent) private var accent
    @ObservedObject var media: MediaController
    @ObservedObject var audio: SystemAudio

    private var showingAppAudio: Bool {
        audio.hasOtherOutput && media.compactPlayer(outputPlayers: audio.outputPlayers) == nil
    }

    private var primaryApp: AppAudioSource? {
        showingAppAudio ? audio.outputApps.first : nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                if showingAppAudio {
                    PlayerMark(player: nil, size: 32, app: primaryApp)
                        .frame(width: 35, height: 35).accessibilityHidden(true)
                } else if let player = media.nowPlaying?.player {
                    PlayerMark(player: player, size: 32)
                        .frame(width: 35, height: 35).accessibilityHidden(true)
                } else {
                    Image(systemName: "music.note")
                        .font(.system(size: 17, weight: .medium)).foregroundStyle(accent)
                        .frame(width: 35, height: 35)
                        .background(RoundedRectangle(cornerRadius: 9).fill(accent.opacity(0.13)))
                        .accessibilityHidden(true)
                }
                if showingAppAudio {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: primaryApp?.name ?? "System audio").font(.system(size: 13, weight: .semibold))
                        Text("Playing audio").font(.system(size: 10)).foregroundStyle(.secondary)
                    }.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    if let app = primaryApp {
                        Button("Open") { open(app) }
                            .buttonStyle(.plain).foregroundStyle(accent)
                            .font(.system(size: 11, weight: .semibold))
                            .accessibilityLabel("Open \(app.name)")
                    }
                } else if let track = media.nowPlaying {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: track.title.isEmpty ? track.player.name : track.title)
                            .font(.system(size: 13, weight: .semibold))
                        Text(verbatim: track.title.isEmpty ? (track.isPlaying ? "Playing" : "Paused") :
                                (track.artist.isEmpty ? track.player.name : "\(track.artist) · \(track.player.name)"))
                            .font(.system(size: 10)).foregroundStyle(.secondary)
                    }.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: 1) {
                        command(.previous, "backward.end.fill", "Previous track", track.player)
                        command(track.isPlaying ? .pause : .play, track.isPlaying ? "pause.fill" : "play.fill",
                                track.isPlaying ? "Pause" : "Play", track.player)
                        command(.next, "forward.end.fill", "Next track", track.player)
                    }.disabled(media.busy)
                } else {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Now playing").font(.system(size: 13, weight: .semibold))
                        Text(emptyMessage).font(.system(size: 10)).foregroundStyle(.secondary)
                    }.lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                    if let player = media.running.first ?? media.installed.first {
                        HStack(spacing: 3) {
                            Button(media.running.isEmpty ? "Open \(player.name)" : buttonTitle(player)) { activate(player) }
                                .buttonStyle(.plain).foregroundStyle(accent)
                                .font(.system(size: 11, weight: .semibold))
                            let others = media.installed.filter { $0 != player }
                            if !others.isEmpty {
                                Menu {
                                    ForEach(others, id: \.self) { other in
                                        Button("\(buttonTitle(other)) \(other.name)") { activate(other) }
                                    }
                                } label: { Image(systemName: "chevron.down").font(.system(size: 9)) }
                                    .menuIndicator(.hidden).menuStyle(.borderlessButton).fixedSize()
                                    .accessibilityLabel("Other music players")
                            }
                        }.disabled(media.busy)
                    }
                }
            }
            let others = audio.outputApps.filter { $0 != primaryApp }
            if !others.isEmpty {
                Menu {
                    ForEach(others) { app in Button("Open \(app.name)") { open(app) } }
                } label: {
                    Text("Also playing · \(others.map(\.name).joined(separator: ", "))")
                        .font(.system(size: 10)).lineLimit(1)
                }.menuStyle(.borderlessButton).fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(.secondary)
            } else if !showingAppAudio, let error = media.error {
                Text(error).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(2)
            } else if !showingAppAudio, let player = media.nowPlaying?.player, media.permissions[player] == .denied {
                Button("Allow playback controls in Automation settings") { media.openAutomationSettings() }
                    .font(.system(size: 10)).buttonStyle(.plain).foregroundStyle(accent)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(.white.opacity(0.055)))
        .onAppear { media.refresh() }
    }

    private func open(_ app: AppAudioSource) {
        NSWorkspace.shared.openApplication(at: app.url, configuration: .init())
    }

    private var emptyMessage: String {
        guard let first = media.running.first else {
            return media.installed.isEmpty ? "No supported music player installed" : "Open a player to choose music."
        }
        switch media.permissions[first] {
        case .ask: return "Connect to \(first.name) to see this track."
        case .denied: return "\(first.name) access is off in Automation settings."
        default: return "\(first.name) is open."
        }
    }

    private func buttonTitle(_ player: MediaPlayer) -> String {
        guard media.running.contains(player) else { return "Open" }
        switch media.permissions[player] {
        case .denied: return "Settings"
        case .ask: return "Connect"
        default: return "Open"
        }
    }

    private func activate(_ player: MediaPlayer) {
        guard media.running.contains(player) else { media.open(player); return }
        switch media.permissions[player] {
        case .ask: media.connect(player)
        case .denied: media.openAutomationSettings()
        default: media.open(player)
        }
    }

    private func command(_ action: MediaCommand, _ symbol: String, _ label: String, _ player: MediaPlayer) -> some View {
        Button { media.control(action, in: player) } label: {
            Image(systemName: symbol).font(.system(size: 12, weight: .semibold))
                .frame(width: 24, height: 30).contentShape(Rectangle())
        }.buttonStyle(.plain).help(label).accessibilityLabel("\(label) in \(player.name)")
    }
}
