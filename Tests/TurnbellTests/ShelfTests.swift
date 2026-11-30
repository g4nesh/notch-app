import Foundation
import Testing
@testable import Turnbell

@Test @MainActor func shelfRestoresReferencesAndForgetsOnlyItsOwnEntry() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: directory)
    }
    let url = directory.appendingPathComponent("Notes.txt")
    try Data("original".utf8).write(to: url)
    let shelf = FileShelf(defaults: defaults)
    async let first: Void = shelf.add([url, url, directory.appendingPathComponent("nonexistent"), URL(string: "https://example.com")!])
    async let simultaneous: Void = shelf.add([url])
    _ = await (first, simultaneous)
    #expect(shelf.items.count == 1)
    let reopened = FileShelf(defaults: defaults)
    let item = try #require(reopened.items.first)
    #expect(item.url.lastPathComponent == "Notes.txt")
    reopened.forget(item)
    #expect(FileShelf(defaults: defaults).items.isEmpty)
    #expect(try String(contentsOf: url) == "original")
}
