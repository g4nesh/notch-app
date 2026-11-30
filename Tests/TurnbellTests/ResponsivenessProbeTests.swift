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
    DispatchQueue.global().asyncAfter(deadline: .now() + 0.07) { release.signal() }
    let samples = ResponsivenessProbe.measure(on: target, duration: 0.25, interval: 0.01)
    #expect(samples.count > 1)
    #expect(samples.first.map { $0.roundTripMS >= 40 } == true)
    #expect(!samples.contains { $0.timedOut })
}

@Test func responsivenessProbeReturnsEvenWhenTheQueueNeverAnswers() {
    let target = DispatchQueue(label: "test.notch.probe.suspended")
    target.suspend()
    defer { target.resume() }
    let samples = ResponsivenessProbe.measure(on: target, duration: 0.04, interval: 0.005)
    #expect(samples.count == 1)
    #expect(samples.first?.timedOut == true)
}
