import Foundation
import Testing
@testable import Turnbell

@Test func responsivenessProbeMeasuresAStallAndRecovers() {
    let target = DispatchQueue(label: "test.notch.probe.target")
    let started = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    target.async {
        started.signal()
        release.wait()
    }
    started.wait()
    // Release independently of the worker pool used by the concurrent test runner.
    Thread.detachNewThread {
        Thread.sleep(forTimeInterval: 0.10)
        release.signal()
    }
    let samples = ResponsivenessProbe.measure(on: target, duration: 6, interval: 0.025)
    let replies = samples.filter { !$0.timedOut }
    #expect(replies.count > 1)
    #expect(replies.first.map { $0.roundTripMS >= 40 } == true)
}

@Test func responsivenessProbeReturnsEvenWhenTheQueueNeverAnswers() {
    let target = DispatchQueue(label: "test.notch.probe.suspended")
    target.suspend()
    defer { target.resume() }
    let samples = ResponsivenessProbe.measure(on: target, duration: 0.04, interval: 0.005)
    #expect(samples.count == 1)
    #expect(samples.first?.timedOut == true)
}
