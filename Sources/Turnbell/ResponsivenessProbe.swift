import Darwin
import Foundation

/// Opt-in measurement of how long the running app takes to service its main dispatch queue.
enum ResponsivenessProbe {
    struct Sample: Encodable {
        let unixTime: TimeInterval
        let roundTripMS: Double
        let timedOut: Bool
    }

    private struct Start: Encodable {
        let event = "notch-responsiveness-started"
        let pid = ProcessInfo.processInfo.processIdentifier
        let durationSeconds = 30.0
    }

    private struct Report: Encodable {
        let event = "notch-responsiveness-finished"
        let samples: [Sample]
    }

    static func startIfRequested() {
        guard CommandLine.arguments.contains("--measure-responsiveness") else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            // A shell pipeline may close before the measurement finishes. Ignore SIGPIPE on this FD.
            _ = fcntl(STDOUT_FILENO, F_SETNOSIGPIPE, 1)
            func writeLine(_ record: some Encodable) throws {
                var data = try JSONEncoder().encode(record)
                data.append(0x0A)
                try FileHandle.standardOutput.write(contentsOf: data)
            }
            let start = Start()
            do {
                try writeLine(start)
                let samples = measure(on: .main, duration: start.durationSeconds, interval: 0.025)
                try writeLine(Report(samples: samples))
            } catch {
                return // The calling shell can close stdout without affecting the app.
            }
        }
    }

    static func measure(on queue: DispatchQueue, duration: TimeInterval, interval: TimeInterval) -> [Sample] {
        let deadline = DispatchTime.now() + duration
        let reply = DispatchSemaphore(value: 0)
        var samples: [Sample] = []
        while DispatchTime.now() < deadline {
            let unixTime = Date().timeIntervalSince1970
            let start = DispatchTime.now().uptimeNanoseconds
            queue.async { reply.signal() }
            // A stalled UI must leave at most one pending ping and the probe must still finish.
            let timedOut = reply.wait(timeout: deadline) == .timedOut
            let ms = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            samples.append(Sample(unixTime: unixTime, roundTripMS: ms, timedOut: timedOut))
            if timedOut { break }
            Thread.sleep(forTimeInterval: interval)
        }
        return samples
    }
}
