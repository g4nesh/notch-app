import AppKit
import SwiftUI
import UniformTypeIdentifiers

private struct NotchBodyHeights: PreferenceKey {
    static let defaultValue: [NotchPage: CGFloat] = [:]
    static func reduce(value: inout [NotchPage: CGFloat], nextValue: () -> [NotchPage: CGFloat]) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}

extension View {
    func measureNotchBody(_ page: NotchPage) -> some View {
        background(GeometryReader { area in
            Color.clear.preference(key: NotchBodyHeights.self, value: [page: area.size.height])
        })
    }
}

struct NotchActivityHeader: View {
    @Environment(\.notchAccent) private var accent
    let count: Int
    let cameraWidth: CGFloat

    var body: some View {
        let active = count > 0
        let secondary = Color(white: 0.66)
        HStack(spacing: 0) {
            HStack(spacing: 6) {
                Circle().fill(active ? accent : Color(white: 0.48)).frame(width: 5, height: 5)
                Text(active ? "\(count) running" : "Idle")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(active ? accent : secondary)
            }.frame(maxWidth: .infinity, alignment: .leading)
            Color.clear.frame(width: cameraWidth)
            PowerIndicator().frame(maxWidth: .infinity, alignment: .trailing)
        }
    }
}

struct NotchSurface: View {
    @Environment(\.notchAccent) private var accent
    let content: NotchContent
    let layout: NotchLayout
    let page: NotchPage
    let fullHeight: Bool
    let activities: [ActivitySession]
    let activeProviders: [AgentSource]
    let history: [CompletionEvent]
    let select: (NotchPage) -> Void
    let toggleHeight: () -> Void
    let dismiss: () -> Void
    let open: () -> Void
    let settings: () -> Void
    let openShelf: () -> Void
    let showResult: (CompletionEvent) -> Void
    let backToActivity: () -> Void
    let conversations: NotchConversationModel
    @ObservedObject var media: MediaController
    @ObservedObject var audio: SystemAudio
    let openSound: () -> Void
    let compactPlayback: CompactPlayback?
    let bodyHeightChanged: (NotchPage, CGFloat) -> Void
    let shelfCountChanged: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let secondary = Color(white: 0.66)
    private var active: Bool { !activities.isEmpty }
    private var soundPlaying: Bool { media.compactPlayer(outputPlayers: audio.outputPlayers) != nil || audio.hasOtherOutput }

    var body: some View {
        VStack(spacing: 0) {
            switch content {
            case .idle: handle
            case .completion(let event): completion(event)
            case .appReminder(let reminder):
                AppReminderView(reminder: reminder, layout: layout, dismiss: dismiss)
            case .activity: expanded
            case .conversation(let event):
                NotchConversationView(event: event, layout: layout, model: conversations,
                    back: backToActivity, dismiss: dismiss)
                    .id(event.id)
            }
        }
        .frame(width: layout.frame.width, height: layout.frame.height, alignment: .top)
        .foregroundStyle(Color.white)
        .environment(\.colorScheme, .dark)
        .contentShape(Rectangle())
        .contextMenu {
            Button("Settings…", action: settings)
            Divider()
            Button("Quit Notch", action: quit)
                .keyboardShortcut("q", modifiers: .command)
        }
        .onDrop(of: [.fileURL], delegate: NotchDrop(openShelf: openShelf))
    }

    private func quit() {
        NSApp.terminate(nil)
    }

    private var handle: some View {
        let metrics = layout.compact
        let wingHeight = layout.compactRowHeight
        let names = activeProviders.map(\.displayName).joined(separator: " and ")
        return Button(action: open) {
            ZStack(alignment: .leading) {
                Color.clear
                ForEach(metrics.placements, id: \.indicator) { mark in
                    if case .agent(let index) = mark.indicator, activeProviders.indices.contains(index) {
                        CompactAgentMark(source: activeProviders[index], size: mark.size)
                            .offset(x: mark.start)
                    }
                }
                if !active && !layout.attached && compactPlayback == nil {
                    Capsule().fill(Color(white: 0.44)).frame(width: 24, height: 2)
                        .frame(maxWidth: .infinity)
                }
            }
            .frame(width: layout.frame.width, height: wingHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(active ? "Open Activity, \(names) running, \(activities.count) active" : "Open agent activity")
        .overlay(alignment: .topLeading) {
            if let compactPlayback {
                ZStack(alignment: .leading) {
                    ForEach(metrics.placements, id: \.indicator) { mark in
                        if mark.indicator.opensSound {
                            Button(action: openSound) {
                                Group {
                                    if mark.indicator == .player {
                                        PlayerMark(player: compactPlayback.player, size: mark.size, app: compactPlayback.app)
                                    } else {
                                        PlaybackBars(playing: true).frame(width: mark.size, height: mark.size)
                                    }
                                }
                                .padding(.leading, mark.start - mark.hit.lowerBound)
                                .frame(width: mark.hit.upperBound - mark.hit.lowerBound, height: wingHeight,
                                       alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .accessibilityLabel("Open \(compactPlayback.player?.name ?? compactPlayback.app?.name ?? "audio") controls")
                            .offset(x: mark.hit.lowerBound)
                        }
                    }
                }
                .frame(width: layout.frame.width, height: wingHeight, alignment: .leading)
                .buttonStyle(.plain)
            }
        }
    }

    private func completion(_ event: CompletionEvent) -> some View {
        let belowCamera = layout.headerTopInset > 0
        return ZStack(alignment: belowCamera ? .topTrailing : .bottomTrailing) {
            Button { showResult(event) } label: {
                Group {
                    if belowCamera { completionBelowCamera(event) }
                    else { cameraCompletion(event) }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(event.source.displayName) finished in \(event.project). Read result and reply.")
            control("xmark", label: "Close", action: dismiss)
                .padding(belowCamera ? .top : .bottom, belowCamera ? layout.headerTopInset : 8)
        }
        .padding(.horizontal, layout.attached ? NotchLayout.completionInset : 16)
    }

    private func completionBelowCamera(_ event: CompletionEvent) -> some View {
        VStack(alignment: .leading, spacing: NotchLayout.completionExcerptGap) {
            HStack(spacing: 8) {
                NotchAgentMark(source: event.source, size: 18)
                HStack(spacing: 4) {
                    Text(verbatim: event.project).font(.system(size: 15, weight: .semibold))
                        .lineLimit(1).truncationMode(.middle)
                    Image(systemName: "chevron.right").font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(secondary)
                }
                Spacer(minLength: 0)
                HStack(spacing: 4) {
                    Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(accent)
                    Text("\(event.source.displayName) finished").font(.system(size: 10, weight: .medium))
                        .foregroundStyle(secondary).lineLimit(1)
                }.fixedSize()
            }
            .padding(.trailing, 32) // Leave the separate Close button a full 24pt target.
            .frame(height: layout.headerRowHeight)
            if let excerpt = event.previewText {
                Text(verbatim: excerpt).font(.system(size: 11)).foregroundStyle(secondary)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, NotchLayout.completionTextIndent)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.top, layout.headerTopInset)
    }

    private func cameraCompletion(_ event: CompletionEvent) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                HStack(spacing: 6) {
                    NotchAgentMark(source: event.source, size: 13)
                    Text(event.source.displayName).font(.system(size: 11, weight: .semibold))
                }.frame(maxWidth: .infinity, alignment: .leading)
                Color.clear.frame(width: layout.headerCameraWidth)
                HStack(spacing: 4) {
                    Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(accent)
                    Text("Finished").font(.system(size: 10, weight: .medium))
                }.frame(maxWidth: .infinity, alignment: .trailing)
            }
            .frame(height: layout.headerRowHeight)
            .padding(.top, layout.headerTopInset)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(event.project)
                        .font(.system(size: 15, weight: .semibold))
                        .lineLimit(1).truncationMode(.middle)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8, weight: .semibold)).foregroundStyle(secondary)
                    Spacer(minLength: 0)
                }
                if let excerpt = event.previewText {
                    Text(verbatim: excerpt)
                        .font(.system(size: 11)).foregroundStyle(secondary)
                        .lineLimit(1)
                }
            }
            .padding(.trailing, 29)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
    }

    private var expanded: some View {
        VStack(spacing: 0) {
            Group {
                if layout.attached {
                    // The passive backdrop draws this row across the whole camera width.
                    Color.clear
                } else {
                    NotchActivityHeader(count: activities.count, cameraWidth: 0)
                }
            }
            .frame(height: layout.headerRowHeight)
            .contentShape(Rectangle())
            .onTapGesture(perform: toggleHeight)
            .help(fullHeight ? "Compact view" : "Taller view")
            .padding(.top, layout.headerTopInset)
            HStack(spacing: 3) {
                ViewThatFits(in: .horizontal) {
                    tabs(iconOnly: false)
                    tabs(iconOnly: true)
                }
                Spacer(minLength: 2)
                if page == .activity || page == .apps {
                    control(fullHeight ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                            label: fullHeight ? "Compact view" : "Taller view", action: toggleHeight)
                }
                control("power", label: "Quit Notch", action: quit)
                control("slider.horizontal.3", label: "Settings and connection checks", action: settings)
                control("xmark", label: "Close", action: dismiss)
            }
            .frame(height: NotchLayout.toolbarHeight)
            .padding(.top, NotchLayout.toolbarTop)
            .padding(.bottom, NotchLayout.bodyGap)

            ZStack(alignment: .top) {
                pageBody.id(page)
                    .transition(reduceMotion ? .identity : .asymmetric(
                        insertion: .opacity.animation(.easeOut(duration: 0.10).delay(0.065)),
                        removal: .opacity.animation(.easeIn(duration: 0.065))))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.14), value: page)
            .onPreferenceChange(NotchBodyHeights.self) { heights in
                if let height = heights[page] { bodyHeightChanged(page, height) }
            }
        }
        .padding(.horizontal, layout.horizontalInset)
        .padding(.bottom, NotchLayout.contentInset)
    }

    @ViewBuilder private var pageBody: some View {
        switch page {
        case .apps:
            ConnectedAppsView(settings: settings)
        case .shelf:
            FileShelfView(countChanged: shelfCountChanged)
        case .sound:
            ScrollView {
                VStack(spacing: 4) {
                    MediaPanel(media: media, audio: audio)
                    SystemSoundControls(audio: audio)
                }
                .measureNotchBody(.sound)
            }
        case .activity:
            ScrollView {
                VStack(spacing: 0) {
                    if active {
                        sectionTitle("In progress", count: activities.count)
                        VStack(spacing: 4) {
                            ForEach(activities) { session in activityRow(session) }
                        }
                    } else {
                        HStack(spacing: 11) {
                            Image(systemName: "waveform.path")
                                .font(.system(size: 16, weight: .medium)).foregroundStyle(secondary)
                                .frame(width: 28)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("No active turns reported")
                                    .font(.system(size: 13, weight: .medium))
                                Button("Check agent connections", action: settings)
                                    .font(.system(size: 10)).foregroundStyle(accent)
                                    .buttonStyle(.plain)
                            }
                            Spacer()
                        }
                        .padding(.horizontal, 11).frame(height: 54)
                        .background(rowBackground)
                    }
                    if !history.isEmpty {
                        sectionTitle("Recent", count: nil).padding(.top, 6)
                        ForEach(history) { event in historyRow(event) }
                    }
                }
            }
            .scrollIndicators(.automatic)
        }
    }

    private func tabs(iconOnly: Bool) -> some View {
        HStack(spacing: 3) {
            tab(.activity, name: "Activity", symbol: "waveform.path.ecg", iconOnly: iconOnly)
            tab(.sound, name: "Sound", symbol: soundPlaying ? "waveform" : "speaker.wave.2", iconOnly: iconOnly)
            tab(.shelf, name: "Shelf", symbol: "tray", iconOnly: iconOnly)
            tab(.apps, name: "Apps", symbol: "bell", iconOnly: true)
        }
        .fixedSize()
    }

    private func tab(_ value: NotchPage, name: String, symbol: String, iconOnly: Bool) -> some View {
        Button { select(value) } label: {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(page == value || (value == .sound && soundPlaying) ? accent : secondary)
                if !iconOnly { Text(name).font(.system(size: 12, weight: .semibold)) }
            }
            .padding(.horizontal, iconOnly ? 6 : 4).frame(height: NotchLayout.toolbarHeight)
            .foregroundStyle(page == value ? Color.white : secondary)
            .background(Capsule().fill(page == value ? accent.opacity(0.15) : .clear))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name).help(name)
        .accessibilityAddTraits(page == value ? .isSelected : [])
    }

    private func control(_ symbol: String, label: String, selected: Bool = false,
                         action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 10, weight: .semibold))
                .frame(width: 24, height: 24)
                .foregroundStyle(selected ? accent : secondary)
                .background(Circle().fill(selected ? accent.opacity(0.13) : Color(white: 0.095)))
        }
        .buttonStyle(.plain).accessibilityLabel(label).help(label)
    }

    private func sectionTitle(_ name: String, count: Int?) -> some View {
        HStack(spacing: 6) {
            Text(name).font(.system(size: 10, weight: .semibold)).foregroundStyle(secondary)
            if let count {
                Text("\(count)").font(.system(size: 9, weight: .medium).monospacedDigit())
                    .foregroundStyle(accent)
            }
            Spacer()
        }.padding(.leading, 3).frame(height: 21)
    }

    private var rowBackground: some View {
        RoundedRectangle(cornerRadius: 11, style: .continuous)
            .fill(Color(white: 0.095))
    }

    private func activityRow(_ session: ActivitySession) -> some View {
        HStack(spacing: 9) {
            NotchAgentMark(source: session.source, size: 20)
            VStack(alignment: .leading, spacing: 3) {
                Text(session.project).font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                Text(session.lastTool.map { "\(session.source.displayName) · \($0)" } ?? "\(session.source.displayName) · Working")
                    .font(.system(size: 10)).foregroundStyle(secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            TimelineView(.periodic(from: .now, by: 1)) { tick in
                let seconds = max(0, Int(tick.date.timeIntervalSince(session.startedAt)))
                let text = seconds < 3600 ? String(format: "%d:%02d", seconds / 60, seconds % 60)
                    : String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
                HStack(spacing: 4) {
                    Circle().fill(accent).frame(width: 4, height: 4)
                    Text(text).font(.system(size: 10, weight: .medium).monospacedDigit())
                }
                .foregroundStyle(accent)
                .padding(.horizontal, 7).frame(height: 20)
                .background(Capsule().fill(accent.opacity(0.09)))
                .accessibilityLabel("Running for \(seconds) seconds")
            }
        }
        .padding(.horizontal, 10).frame(height: 44)
        .background(rowBackground)
        .accessibilityElement(children: .combine)
    }

    private func historyRow(_ event: CompletionEvent) -> some View {
        Button { showResult(event) } label: {
            HStack(spacing: 9) {
                NotchAgentMark(source: event.source, size: 14)
                VStack(alignment: .leading, spacing: 2) {
                    Text(event.project).font(.system(size: 12, weight: .medium))
                        .lineLimit(1).truncationMode(.middle)
                    Text(verbatim: event.previewText ?? event.source.displayName)
                        .font(.system(size: 10)).foregroundStyle(secondary).lineLimit(1)
                }
                Spacer(minLength: 6)
                Text(event.finishedAt, format: Calendar.current.isDateInToday(event.finishedAt)
                        ? .dateTime.hour().minute() : .dateTime.month(.abbreviated).day())
                    .font(.system(size: 10).monospacedDigit()).foregroundStyle(secondary).fixedSize()
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .medium))
                    .foregroundStyle(Color(white: 0.45))
            }
            .padding(.horizontal, 7).frame(height: 40).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Read \(event.source.displayName) result for \(event.project)")
        .help("Read result and reply")
        .contextMenu {
            if let action = NotchSessionAction(event: event) {
                if let link = action.link, NSWorkspace.shared.urlForApplication(toOpen: link) != nil {
                    Button("Open in Codex") { NSWorkspace.shared.open(link) }
                }
                Button("Copy resume command") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(action.command, forType: .string)
                }
            }
        }
    }

}

extension CompletionEvent {
    var previewText: String? {
        guard let summary else { return nil }
        let text = summary.prefix(280).split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return text.isEmpty ? nil : text
    }
}

private struct NotchDrop: DropDelegate {
    let openShelf: () -> Void

    func dropEntered(info: DropInfo) { openShelf() }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .copy) }
    func performDrop(info: DropInfo) -> Bool {
        FileShelfView.receiveDrop(info.itemProviders(for: [.fileURL]))
    }
}
