import Foundation
import Testing
@testable import Turnbell

@Test func audioSourcesRecognizeOnlyThePlayerOrItsOwnHelpers() {
    #expect(MediaPlayer.audioSource(bundleID: "com.spotify.client") == .spotify)
    #expect(MediaPlayer.audioSource(bundleID: "com.spotify.client.helper") == .spotify)
    #expect(MediaPlayer.audioSource(bundleID: "com.spotify.client.helper.renderer") == .spotify)
    #expect(MediaPlayer.audioSource(bundleID: "com.apple.Music") == .music)
    for id in [nil, "", "com.spotify.clienthelper", "com.spotify.client.helperish", "com.apple.MusicMaker", "com.apple.Safari"] {
        #expect(MediaPlayer.audioSource(bundleID: id) == nil)
    }
}

@Test func nestedAudioServicesUseTheOutermostApplication() {
    for name in ["Google Chrome", "ChatGPT", "Discord"] {
        let app = URL(fileURLWithPath: "/Applications/\(name).app", isDirectory: true)
        let helper = app.appendingPathComponent("Contents/Frameworks/\(name) Helper.app/Contents/MacOS/Helper")
        #expect(AppAudioSource.outerApplication(at: helper)?.path == app.path)
        #expect(AppAudioSource.outerApplication(at: app)?.path == app.path)
    }
    #expect(AppAudioSource.outerApplication(at: URL(fileURLWithPath: "/usr/libexec/coreaudiod")) == nil)
    #expect(AppAudioSource.outerApplication(at: nil) == nil)
}

/// With Chrome playing, run NOTCH_AUDIO_EXPECT_BUNDLE=com.google.Chrome swift test --filter liveAppAudio.
@Test(.enabled(if: ProcessInfo.processInfo.environment["NOTCH_AUDIO_EXPECT_BUNDLE"] != nil))
@MainActor func liveAppAudioReportsExpectedOutput() async throws {
    let expected = try #require(ProcessInfo.processInfo.environment["NOTCH_AUDIO_EXPECT_BUNDLE"])
    let audio = SystemAudio.shared
    for _ in 0..<60 {
        if let app = audio.outputApps.first(where: { $0.bundleID == expected }) {
            #expect(!app.name.isEmpty)
            #expect(FileManager.default.fileExists(atPath: app.url.path))
            #expect(audio.isPlaying && audio.hasOtherOutput)
            return
        }
        try await Task.sleep(nanoseconds: 100_000_000)
    }
    Issue.record("Core Audio did not report active output from \(expected).")
}
