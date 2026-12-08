import Foundation

struct DisplayProgress: Sendable {
    var phase: BatchPhase? = nil
    var fraction = 0.0

    var percent: Int { Int((fraction * 100).rounded()) }
}

// Model workers can report many tiles per percent. Keep only the latest update
// while a main-actor task is pending, and publish phase changes at the same percent.
final class DisplayProgressBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var latest = DisplayProgress()
    private var scheduled = false

    func offer(_ value: Double, phase: BatchPhase? = nil) -> Bool {
        guard value.isFinite, !Task.isCancelled else { return false }
        let incoming = DisplayProgress(phase: phase, fraction: min(max(value, 0), 1))
        lock.lock()
        defer { lock.unlock() }
        guard incoming.fraction >= latest.fraction else { return false }
        let changed = incoming.phase != latest.phase || incoming.percent != latest.percent
            || (incoming.fraction == 1 && latest.fraction < 1)
        latest = incoming
        guard changed, !scheduled else { return false }
        scheduled = true
        return true
    }

    func takeLatest() -> DisplayProgress {
        lock.lock()
        defer { lock.unlock() }
        scheduled = false
        return latest
    }
}
