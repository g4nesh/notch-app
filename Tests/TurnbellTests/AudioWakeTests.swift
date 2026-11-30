import AVFAudio
import CoreAudio
import Foundation
import Testing
@testable import Turnbell

private func listenerKey(_ object: AudioObjectID) -> AudioListenerKey {
    .init(object, .init(mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
                        mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain))
}

@Test func repeatedAudioTopologyChangesOnlyRegisterTheDifference() {
    var registry = AudioListenerRegistry()
    var additions = 0, removals = 0
    func install(_ key: AudioListenerKey) -> (() -> Void)? {
        additions += 1
        return { removals += 1 }
    }
    let devices = Set((1...96).map { listenerKey(UInt32($0)) })
    for _ in 0..<1000 { registry.update(to: devices, install: install) }
    #expect(additions == devices.count)
    #expect(removals == 0)
    registry.update(to: devices.subtracting([listenerKey(7)]).union([listenerKey(98)]), install: install)
    #expect(additions == devices.count + 1)
    #expect(removals == 1)
    registry.update(to: [], install: install)
    #expect(additions == removals)
}

@Test @MainActor func blockedAudioQueueLeavesUIResponsiveAndLateResultsCannotReviveSuspendedAudio() async throws {
    let queue = DispatchQueue(label: "test.notch.stalled-driver")
    let gate = DispatchSemaphore(value: 0)
    queue.async { _ = gate.wait(timeout: .now() + 10) }
    let audio = SystemAudio(observe: false, queue: queue)
    let started = ContinuousClock.now
    audio.resume()
    audio.toggleMute()
    audio.setVolume(0.4) // No device has been published yet.
    audio.suspend()
    #expect(started.duration(to: .now) < .milliseconds(250))
    #expect(!audio.hasOutput && !audio.isPlaying)
    gate.signal()
    await withCheckedContinuation { done in queue.async { DispatchQueue.main.async { done.resume() } } }
    #expect(audio.state == AudioSnapshot())
}

/// Start one disposable, silent audio client after removing a real process-list subscription.
/// The second registration witnesses a real HAL change even if unrelated audio was already playing.
@Test(.enabled(if: ProcessInfo.processInfo.environment["NOTCH_TEST_AUDIO_STOP"] == "1"))
func removingCoreAudioRegistrationActuallyStopsCallbacks() async throws {
    guard #available(macOS 14.2, *) else { return }
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".caf")
    defer { try? FileManager.default.removeItem(at: file) }
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1))
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8820))
    buffer.frameLength = buffer.frameCapacity
    let samples = try #require(buffer.floatChannelData?[0])
    samples.update(repeating: 0, count: Int(buffer.frameLength))
    try AVAudioFile(forWriting: file, settings: format.settings).write(from: buffer)

    let key = AudioListenerKey(AudioObjectID(kAudioObjectSystemObject),
        .init(mSelector: kAudioHardwarePropertyProcessObjectList, mScope: kAudioObjectPropertyScopeGlobal,
              mElement: kAudioObjectPropertyElementMain))
    let queue = DispatchQueue(label: "test.notch.hal-removal")
    var retired = 0, live = 0
    let removeFirst = try #require(key.observe(on: queue) { _, _ in retired += 1 })
    let removeSecond = try #require(key.observe(on: queue) { _, _ in live += 1 })
    defer { removeSecond() }
    removeFirst()
    let before = queue.sync { (retired, live) }
    let player = Process()
    player.executableURL = URL(fileURLWithPath: "/usr/bin/afplay")
    player.arguments = [file.path]
    try player.run()
    while player.isRunning { try await Task.sleep(for: .milliseconds(20)) }
    try #require(player.terminationStatus == 0)
    for _ in 0..<100 where queue.sync(execute: { live == before.1 }) { try await Task.sleep(for: .milliseconds(10)) }
    let after = queue.sync { (retired, live) }
    #expect(after.1 > before.1)
    #expect(after.0 == before.0)
}

@Test func blockedDriverSkipsEveryRetiredStartupBeforeRegisteringForTheLatestWake() async throws {
    let queue = DispatchQueue(label: "test.notch.hardware-epochs")
    let gate = DispatchSemaphore(value: 0)
    queue.async { _ = gate.wait(timeout: .now() + 10) }
    var sampledEpochs: [Int] = []
    for epoch in 0..<40 {
        let retired = AudioHardwareMonitor(queue: queue) { _ in sampledEpochs.append(epoch) }
        retired.start()
        retired.stop()
    }
    let current = AudioHardwareMonitor(queue: queue) { _ in sampledEpochs.append(40) }
    current.start()
    defer { current.stop() }
    gate.signal()
    // Each configure publishes its first HAL scan, including when no device is attached.
    let epochs: [Int] = await withCheckedContinuation { done in
        queue.async { done.resume(returning: sampledEpochs) }
    }
    #expect(Set(epochs) == [40])
}
