import AppKit
import SwiftUI

enum DesktopReminder {
    case notice(AppNotice)
    case calendar(NotchCalendarEvent)

    var id: String {
        switch self {
        case .notice(let notice): return notice.id.uuidString
        case .calendar(let event): return event.id
        }
    }

    var source: String {
        switch self {
        case .notice(let notice): return notice.appName
        case .calendar: return "Calendar"
        }
    }

    var title: String {
        switch self {
        case .notice(let notice): return notice.title.isEmpty ? notice.appName : notice.title
        case .calendar(let event): return event.title
        }
    }

    var detail: String {
        switch self {
        case .notice(let notice): return notice.body
        case .calendar(let event): return event.start.formatted(date: .omitted, time: .shortened) + " · " + event.calendarName
        }
    }

    var bundleID: String? {
        switch self {
        case .notice(let notice): return notice.bundleIdentifier
        case .calendar: return "com.apple.iCal"
        }
    }

    @MainActor var canOpen: Bool {
        switch self {
        case .notice:
            return bundleID.flatMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) } != nil
        case .calendar(let event): return event.calendarURL != nil
        }
    }

    var validUntil: Date {
        switch self {
        case .notice(let notice): return notice.receivedAt.addingTimeInterval(30)
        case .calendar(let event): return event.start
        }
    }

    @MainActor func open() {
        switch self {
        case .notice(let notice): _ = DesktopApps.notices.open(notice)
        case .calendar(let event): CalendarIntegration.shared.open(event)
        }
    }
}

@MainActor enum DesktopApps {
    static let notices = AppNoticeMonitor()
    static let messages = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.MobileSMS")
}

private struct AppMark: View {
    @Environment(\.notchAccent) private var accent
    let bundleID: String?
    let fallback: String
    let size: CGFloat
    var body: some View {
        Group {
            if let bundleID, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                    .resizable().interpolation(.high).scaledToFit()
            } else {
                Image(systemName: fallback).resizable().scaledToFit().foregroundStyle(accent)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

struct AppReminderView: View {
    @Environment(\.notchAccent) private var accent
    let reminder: DesktopReminder
    let layout: NotchLayout
    let dismiss: () -> Void

    var body: some View {
        Button {
            dismiss()
            reminder.open()
        } label: {
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    HStack(spacing: 5) {
                        AppMark(bundleID: reminder.bundleID, fallback: "bell", size: 15)
                        Text(reminder.source).font(.system(size: 10, weight: .semibold)).lineLimit(1)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    Color.clear.frame(width: layout.headerCameraWidth)
                    Image(systemName: reminder.canOpen ? "arrow.up.forward" : "xmark")
                        .font(.system(size: 11, weight: .semibold)).foregroundStyle(accent)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }.frame(height: layout.headerRowHeight)
                .padding(.top, layout.headerTopInset)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: reminder.title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    if !reminder.detail.isEmpty {
                        Text(verbatim: reminder.detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 21).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

@MainActor struct ConnectedAppsView: View {
    @Environment(\.notchAccent) private var accent
    @ObservedObject private var notices = DesktopApps.notices
    @ObservedObject private var calendar = CalendarIntegration.shared
    let settings: () -> Void
    @AppStorage(ChatGPTDot.preferenceKey) private var dotLink = ""
    @State private var launchError: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 7) {
                    if ChatGPTDot.applicationURL != nil {
                        Button(dotLink.isEmpty ? "ChatGPT Dots" : ChatGPTDot.displayName) {
                            Task {
                                do { try await ChatGPTDot.openSaved(); launchError = nil }
                                catch { launchError = error.localizedDescription }
                            }
                        }
                    }
                    if let url = DesktopApps.messages { shortcut("Messages", url: url) }
                    Button("Google Calendar") {
                        if let url = URL(string: "https://calendar.google.com/") { NSWorkspace.shared.open(url) }
                    }
                }.buttonStyle(.plain).font(.system(size: 11, weight: .medium)).foregroundStyle(accent)
                if let launchError { Text(launchError).font(.caption).foregroundStyle(.secondary) }
                if let recent = notices.latest {
                    row(.notice(recent))
                }
                Text("Upcoming").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                if calendar.upcoming.isEmpty {
                    Text(calendar.statusText).font(.system(size: 11)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if !calendar.enabled {
                        Button("Connect calendar", action: settings)
                            .buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(accent)
                    }
                } else {
                    ForEach(calendar.upcoming) { event in row(.calendar(event)) }
                }
                if !notices.enabled || !notices.hasAccess {
                    Button("Connect app notifications", action: settings)
                        .buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(accent)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .measureNotchBody(.apps)
        }
    }

    private func shortcut(_ name: String, url: URL) -> some View {
        Button { NSWorkspace.shared.open(url) } label: {
            HStack(spacing: 4) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 14, height: 14)
                Text(name)
            }
        }
    }

    private func row(_ reminder: DesktopReminder) -> some View {
        Button { reminder.open() } label: {
            HStack(spacing: 9) {
                AppMark(bundleID: reminder.bundleID, fallback: "bell", size: 20)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: reminder.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    Text(verbatim: reminder.detail.isEmpty ? reminder.source : reminder.detail)
                        .font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                if reminder.canOpen { Image(systemName: "arrow.up.forward").font(.system(size: 9)).foregroundStyle(.secondary) }
            }.padding(8).background(RoundedRectangle(cornerRadius: 9).fill(.white.opacity(0.065)))
        }.buttonStyle(.plain).disabled(!reminder.canOpen)
    }
}
