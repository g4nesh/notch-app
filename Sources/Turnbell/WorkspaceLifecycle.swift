import AppKit

/// These notifications can overlap. Restore the panel once, after the last reason
/// for suspending it clears, regardless of the order reported by the Mac.
@MainActor
final class WorkspaceLifecycle {
    private enum Reason: Hashable { case system, displays, session }
    private var sleeping = Set<Reason>()
    var isSuspended: Bool { !sleeping.isEmpty }
    private let changed: (Bool) -> Void
    private let center: NotificationCenter
    private var observers: [NSObjectProtocol] = []
    private let displayIsAwake: @Sendable () async -> Bool
    private var wakeCheck: Task<Void, Never>?

    init(center: NotificationCenter,
         displayIsAwake: @escaping @Sendable () async -> Bool = { await WorkspaceLifecycle.hasActiveDisplay() },
         changed: @escaping (Bool) -> Void) {
        self.center = center
        self.displayIsAwake = displayIsAwake
        self.changed = changed
        let notifications: [(Notification.Name, Reason, Bool)] = [
            (NSWorkspace.willSleepNotification, .system, true),
            (NSWorkspace.didWakeNotification, .system, false),
            (NSWorkspace.screensDidSleepNotification, .displays, true),
            (NSWorkspace.screensDidWakeNotification, .displays, false),
            (NSWorkspace.sessionDidResignActiveNotification, .session, true),
            (NSWorkspace.sessionDidBecomeActiveNotification, .session, false)
        ]
        for (name, reason, suspended) in notifications {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.set(reason, suspended: suspended) }
            })
        }
    }

    private func set(_ reason: Reason, suspended: Bool) {
        wakeCheck?.cancel()
        wakeCheck = nil
        let previous = isSuspended
        if suspended { sleeping.insert(reason) } else { sleeping.remove(reason) }
        if previous != isSuspended { changed(isSuspended) }
        // On some display changes only one of the two wake notifications arrives.
        // Allow WindowServer to settle before trusting its current display list.
        if !suspended, isSuspended, !sleeping.contains(.session) {
            let check = displayIsAwake
            wakeCheck = Task { [weak self] in
                var delay = 250
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
                    let active = await check()
                    guard !Task.isCancelled else { return }
                    if active { self?.userDidOpen(); return }
                    delay = min(delay * 2, 4_000)
                }
            }
        }
    }

    nonisolated private static func hasActiveDisplay() async -> Bool {
        let display = CGMainDisplayID()
        return display != kCGNullDirectDisplay && CGDisplayIsActive(display) != 0 && CGDisplayIsAsleep(display) == 0
    }

    /// Recover from incomplete power notifications when there is evidence the display is awake.
    func userDidOpen() {
        wakeCheck?.cancel()
        wakeCheck = nil
        let wasSuspended = isSuspended
        sleeping.subtract([.system, .displays])
        if wasSuspended && !isSuspended { changed(false) }
    }

    deinit {
        wakeCheck?.cancel()
        observers.forEach(center.removeObserver)
    }
}
