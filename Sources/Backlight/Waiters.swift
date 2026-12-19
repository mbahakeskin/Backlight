import Foundation

/// Tasks waiting for something to happen, woken by the happening itself: no
/// looking again and again, and no guess at how long it takes. `atMost` is
/// the watchdog for the event that never comes, not a wait: when the event
/// comes first, nothing is waited for.
final class Waiters {
    private var parked: [UUID: CheckedContinuation<Void, Never>] = [:]

    func wait(atMost seconds: Double) async {
        let id = UUID()
        // The watchdog goes when the wait does: one left standing for every call an agent makes would hold, for as long
        // as `atMost`, what it captured. A task cancelled ends its wait at once, too.
        nonisolated(unsafe) let watchdog = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.parked.removeValue(forKey: id)?.resume() }
        }
        await withTaskCancellationHandler(operation: { @MainActor in
            await withCheckedContinuation { continuation in
                if Task.isCancelled { continuation.resume(); return }
                parked[id] = continuation
                DispatchQueue.main.asyncAfter(deadline: .now() + max(0, seconds), execute: watchdog)
            }
            watchdog.cancel()
        }, onCancel: {
            watchdog.cancel()
            DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.parked.removeValue(forKey: id)?.resume() } }
        })
    }

    /// Everything waiting goes on.
    func wake() {
        let all = parked
        parked = [:]
        for continuation in all.values { continuation.resume() }
    }
}

/// Tasks started for one call, cancelled together when the call is over (a wait on an event that never came would
/// otherwise sit parked, and hold the tab and window it names, until its time ran out).
@MainActor
final class TaskBag {
    private var tasks: [Task<Void, Never>] = []
    func add(_ task: Task<Void, Never>) { tasks.append(task) }
    func cancelAll() { for task in tasks { task.cancel() }; tasks = [] }
}
