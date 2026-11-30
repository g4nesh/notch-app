import AppKit
import IOKit.ps
import SwiftUI
import UniformTypeIdentifiers

struct ShelfFile: Codable, Identifiable, Equatable {
    let id: UUID
    let location: URL
    let bookmark: Data?

    var url: URL {
        guard let bookmark else { return location }
        var stale = false
        return (try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting],
                         relativeTo: nil, bookmarkDataIsStale: &stale)) ?? location
    }
}

@MainActor
final class FileShelf: ObservableObject {
    static let shared = FileShelf(defaults: .standard)
    @Published private(set) var items: [ShelfFile]
    private let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
        items = defaults.data(forKey: "shelfFiles").flatMap { try? JSONDecoder().decode([ShelfFile].self, from: $0) } ?? []
    }

    func add(_ urls: [URL]) async {
        let snapshot = items
        let (resolved, candidates) = await Task.detached(priority: .utility) {
            let resolved = Dictionary(snapshot.map { ($0.id, $0.url.standardizedFileURL.path) },
                                      uniquingKeysWith: { first, _ in first })
            let candidates = urls.filter(\.isFileURL).compactMap { url -> ShelfFile? in
                let path = url.standardizedFileURL
                guard FileManager.default.fileExists(atPath: path.path) else { return nil }
                return ShelfFile(id: UUID(), location: path, bookmark: try? path.bookmarkData(
                    options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil))
            }
            return (resolved, candidates)
        }.value
        // A simultaneous drop or removal can change the shelf while a volume is being resolved.
        var paths = Set(items.map { resolved[$0.id] ?? $0.location.path })
        let additions = candidates.filter { paths.insert($0.location.path).inserted }
        guard !additions.isEmpty else { return }
        items.insert(contentsOf: additions, at: 0)
        save()
    }

    func forget(_ item: ShelfFile) {
        items.removeAll { $0.id == item.id }
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(items) { defaults.set(data, forKey: "shelfFiles") }
    }
}

enum ShelfLayout {
    static let padding: CGFloat = 9
    static let headerHeight: CGFloat = 16
    static let headerGap: CGFloat = 6
    static let rowHeight: CGFloat = 31
    static let rowGap: CGFloat = 2

    static func height(count: Int) -> CGFloat {
        guard count > 0 else { return 96 }
        let visible = CGFloat(min(count, 4))
        return 2 * padding + headerHeight + headerGap + visible * rowHeight + (visible - 1) * rowGap
    }
}

struct FileShelfView: View {
    @Environment(\.notchAccent) private var accent
    @ObservedObject private var shelf = FileShelf.shared
    @State private var targeted = false
    var countChanged: () -> Void = {}

    var body: some View {
        VStack(spacing: ShelfLayout.headerGap) {
            if shelf.items.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "square.stack.3d.up")
                        .font(.system(size: 25, weight: .light)).foregroundStyle(accent)
                    Text("Drop files here").font(.system(size: 15, weight: .medium))
                    Button("Choose files…", action: chooseFiles).buttonStyle(.plain)
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack {
                    Text(shelf.items.count == 1 ? "1 file" : "\(shelf.items.count) files")
                    Spacer()
                    Button(action: chooseFiles) { Image(systemName: "plus") }
                        .buttonStyle(.plain).help("Add files")
                        .accessibilityLabel("Add files")
                }
                .font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                .frame(height: ShelfLayout.headerHeight)
                ScrollView {
                    LazyVStack(spacing: ShelfLayout.rowGap) {
                        ForEach(shelf.items) { item in ShelfRow(item: item) { shelf.forget(item) } }
                    }
                }
            }
        }
        .padding(ShelfLayout.padding)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 13).fill(targeted ? accent.opacity(0.13) : .white.opacity(0.055)))
        .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(
            targeted ? accent : .white.opacity(0.12),
            style: StrokeStyle(lineWidth: 1, dash: shelf.items.isEmpty ? [4, 4] : [])))
        .contentShape(Rectangle())
        .onDrop(of: [.fileURL], isTargeted: $targeted, perform: Self.receiveDrop)
        .onChange(of: shelf.items.count) { _ in countChanged() }
    }

    static func receiveDrop(_ providers: [NSItemProvider]) -> Bool {
        let files = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        for file in files {
            file.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                let url: URL?
                if let data = item as? Data { url = URL(dataRepresentation: data, relativeTo: nil) }
                else { url = item as? URL }
                if let url { Task { await FileShelf.shared.add([url]) } }
            }
        }
        return !files.isEmpty
    }

    private func chooseFiles() {
        let picker = NSOpenPanel()
        picker.canChooseDirectories = true
        picker.allowsMultipleSelection = true
        picker.prompt = "Add to Shelf"
        NSApp.activate(ignoringOtherApps: true)
        picker.begin { response in
            if response == .OK { Task { await shelf.add(picker.urls) } }
        }
    }
}

private struct ShelfRow: View {
    let item: ShelfFile
    let forget: () -> Void
    @State private var file: (url: URL, available: Bool, icon: CGImage?)?
    private var url: URL { file?.url ?? item.location }

    var body: some View {
        HStack(spacing: 9) {
            Group {
                if let icon = file?.icon { Image(decorative: icon, scale: 2).resizable() }
                else { Image(systemName: "doc") }
            }.scaledToFit().frame(width: 24, height: 24)
            Text(url.lastPathComponent).font(.system(size: 12, weight: .medium))
                .lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 4)
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } label: { Image(systemName: "magnifyingglass") }
                .disabled(file?.available != true).help("Reveal in Finder").accessibilityLabel("Reveal in Finder")
            Button(action: forget, label: { Image(systemName: "xmark") })
                .help("Remove from shelf").accessibilityLabel("Remove from shelf")
        }
        .buttonStyle(.plain).padding(.horizontal, 3).frame(height: ShelfLayout.rowHeight)
        .opacity(file?.available == false ? 0.55 : 1).contentShape(Rectangle())
        .onDrag { NSItemProvider(object: url as NSURL) }
        .task(id: item.id) {
            let value = await Task.detached(priority: .utility) { [item] in
                let resolved = item.url
                var iconBounds = CGRect(x: 0, y: 0, width: 48, height: 48)
                let icon = NSWorkspace.shared.icon(forFile: resolved.path)
                    .cgImage(forProposedRect: &iconBounds, context: nil, hints: nil)
                return (resolved, FileManager.default.fileExists(atPath: resolved.path),
                        icon)
            }.value
            if !Task.isCancelled { file = value }
        }
    }

}

struct BatteryReading: Equatable {
    let percent: Int
    let charging: Bool
    let pluggedIn: Bool

    static func current() -> Self? {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for source in sources {
            guard let info = IOPSGetPowerSourceDescription(snapshot, source)?.takeUnretainedValue() as? [String: Any],
                  info[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let capacity = info[kIOPSCurrentCapacityKey] as? Int,
                  let maximum = info[kIOPSMaxCapacityKey] as? Int, maximum > 0 else { continue }
            return Self(percent: min(100, max(0, Int((Double(capacity) * 100 / Double(maximum)).rounded()))),
                        charging: info[kIOPSIsChargingKey] as? Bool ?? false,
                        pluggedIn: info[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue)
        }
        return nil
    }
}

struct PowerIndicator: View {
    @Environment(\.notchAccent) private var accent
    @State private var power: BatteryReading?

    var body: some View {
        HStack {
            if let power {
                let level = min(100, 25 * Int((Double(power.percent) / 25).rounded()))
                let symbol = power.charging ? "battery.100.bolt" : "battery.\(level)"
                HStack(spacing: 4) {
                    Image(systemName: symbol)
                    Text("\(power.percent)%").monospacedDigit()
                }
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(power.pluggedIn ? accent : .secondary)
                .fixedSize()
                .help(power.charging ? "Battery charging" : (power.pluggedIn ? "Connected to power" : "On battery"))
                .accessibilityLabel("Battery \(power.percent) percent")
            }
        }
        .task {
            while !Task.isCancelled {
                let reading = await Task.detached(priority: .utility) { BatteryReading.current() }.value
                guard !Task.isCancelled else { return }
                power = reading
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }
}
