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

    func add(_ urls: [URL]) {
        var paths = Set(items.map { $0.url.standardizedFileURL.path })
        var additions: [ShelfFile] = []
        for url in urls where url.isFileURL {
            let path = url.standardizedFileURL
            guard FileManager.default.fileExists(atPath: path.path),
                  paths.insert(path.path).inserted else { continue }
            additions.append(ShelfFile(id: UUID(), location: path,
                bookmark: try? path.bookmarkData(options: .minimalBookmark,
                                                includingResourceValuesForKeys: nil, relativeTo: nil)))
        }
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

struct FileShelfView: View {
    @ObservedObject private var shelf = FileShelf.shared
    @State private var targeted = false
    private let accent = Color(red: 0.64, green: 0.87, blue: 0.80)

    var body: some View {
        VStack(spacing: 6) {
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
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(shelf.items) { item in row(item) }
                    }
                }
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 13).fill(targeted ? accent.opacity(0.13) : .white.opacity(0.055)))
        .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(
            targeted ? accent : .white.opacity(0.12),
            style: StrokeStyle(lineWidth: 1, dash: shelf.items.isEmpty ? [4, 4] : [])))
        .contentShape(Rectangle())
        .onDrop(of: [.fileURL], isTargeted: $targeted, perform: Self.receiveDrop)
    }

    private func row(_ item: ShelfFile) -> some View {
        let url = item.url
        let available = FileManager.default.fileExists(atPath: url.path)
        return HStack(spacing: 9) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                .resizable().scaledToFit().frame(width: 24, height: 24)
            Text(url.lastPathComponent).font(.system(size: 12, weight: .medium))
                .lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 4)
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } label: { Image(systemName: "magnifyingglass") }
                .disabled(!available).help("Reveal in Finder").accessibilityLabel("Reveal in Finder")
            Button { shelf.forget(item) } label: { Image(systemName: "xmark") }
                .help("Remove from shelf").accessibilityLabel("Remove from shelf")
        }
        .buttonStyle(.plain).padding(.horizontal, 3).frame(height: 31)
        .opacity(available ? 1 : 0.55).contentShape(Rectangle())
        .onDrag { NSItemProvider(object: url as NSURL) }
    }

    static func receiveDrop(_ providers: [NSItemProvider]) -> Bool {
        let files = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        for file in files {
            file.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                let url: URL?
                if let data = item as? Data { url = URL(dataRepresentation: data, relativeTo: nil) }
                else { url = item as? URL }
                if let url { DispatchQueue.main.async { FileShelf.shared.add([url]) } }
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
            if response == .OK { shelf.add(picker.urls) }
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
    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { _ in
            if let power = BatteryReading.current() {
                let level = min(100, 25 * Int((Double(power.percent) / 25).rounded()))
                let symbol = power.charging ? "battery.100.bolt" : "battery.\(level)"
                HStack(spacing: 4) {
                    Image(systemName: symbol)
                    Text("\(power.percent)%").monospacedDigit()
                }
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(power.pluggedIn ? Color(red: 0.65, green: 0.86, blue: 0.73) : .secondary)
                .fixedSize()
                .help(power.charging ? "Battery charging" : (power.pluggedIn ? "Connected to power" : "On battery"))
                .accessibilityLabel("Battery \(power.percent) percent")
            }
        }
    }
}
