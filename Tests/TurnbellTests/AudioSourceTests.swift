import AVFAudio
import CoreAudio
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

/// Exercise native stop delivery with a silent output stream on a real audio device.
/// Run NOTCH_TEST_AUDIO_STOP=1 swift test --filter nativeOutputStopsPromptly.
@Test(.enabled(if: ProcessInfo.processInfo.environment["NOTCH_TEST_AUDIO_STOP"] == "1"))
@MainActor func nativeOutputStopsPromptly() async throws {
    guard #available(macOS 14.2, *) else { return }
    let audio = SystemAudio.shared
    for _ in 0..<250 where !audio.hasOutput { try await Task.sleep(for: .milliseconds(10)) }
    try #require(audio.hasOutput, "An available audio output device is required.")
    let engine = AVAudioEngine()
    let source = AVAudioSourceNode { silence, _, _, data in
        silence.pointee = true
        for buffer in UnsafeMutableAudioBufferListPointer(data) {
            if let bytes = buffer.mData { memset(bytes, 0, Int(buffer.mDataByteSize)) }
        }
        return noErr
    }
    engine.attach(source)
    engine.connect(source, to: engine.mainMixerNode, format: nil)
    try engine.start()
    defer { engine.stop() }

    var pid = getpid(), object = AudioObjectID(kAudioObjectUnknown)
    var size = UInt32(MemoryLayout<AudioObjectID>.size)
    var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
                                             mScope: kAudioObjectPropertyScopeGlobal,
                                             mElement: kAudioObjectPropertyElementMain)
    try #require(AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                                            UInt32(MemoryLayout<pid_t>.size), &pid, &size, &object) == noErr)
    try #require(object != kAudioObjectUnknown)
    for _ in 0..<200 where !audio.activeOutputObjects.contains(object) { try await Task.sleep(nanoseconds: 10_000_000) }
    try #require(audio.activeOutputObjects.contains(object))
    let started = ContinuousClock.now
    engine.stop()
    for _ in 0..<60 where audio.activeOutputObjects.contains(object) { try await Task.sleep(nanoseconds: 5_000_000) }
    #expect(!audio.activeOutputObjects.contains(object))
    #expect(started.duration(to: .now) < .milliseconds(250))
}
