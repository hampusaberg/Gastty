import GhosttyKit
import os

/// Borrowed strings are copied by the callback. Keep at most one main-queue
/// delivery outstanding per pane, including when a PTY floods progress reports.
final class PendingOutput: Sendable {
    struct Batch {
        var shape: ghostty_action_mouse_shape_e?
        var link: String?
        var progress: PaneProgress?
        var attention = false
        var notification: (title: String, body: String)?

        mutating func report(_ value: PaneProgress) {
            // Preserve a missing percentage across a burst of status-only
            // changes so the bar can inherit the last displayed value.
            if let progress, progress.percent != nil || progress.state == .remove || progress.state == .indeterminate {
                self.progress = value.following(progress)
            } else {
                progress = value
            }
        }
    }

    private let pending = OSAllocatedUnfairLock<Batch?>(initialState: nil)

    func enqueue(for host: SurfaceHostView, _ update: (inout Batch) -> Void) {
        let schedule = pending.withLock { batch in
            let first = batch == nil
            var next = batch ?? Batch()
            update(&next)
            batch = next
            return first
        }
        guard schedule else { return }
        DispatchQueue.main.async { [weak host, self] in
            let batch = pending.withLock { value in
                defer { value = nil }
                return value
            }
            guard let batch, let host, !host.closing else { return }
            if let progress = batch.progress { host.updateProgress(progress) }
            if let shape = batch.shape { host.pointer.update(shape, in: host) }
            if let link = batch.link { host.pointer.showLink(link, in: host) }
            if batch.attention { host.runtime.requestAttention(host, notification: batch.notification) }
        }
    }
}

extension PaneProgress {
    init?(_ report: ghostty_action_progress_report_s) {
        let state: State
        switch report.state {
        case GHOSTTY_PROGRESS_STATE_REMOVE: state = .remove
        case GHOSTTY_PROGRESS_STATE_SET: state = .set
        case GHOSTTY_PROGRESS_STATE_ERROR: state = .error
        case GHOSTTY_PROGRESS_STATE_INDETERMINATE: state = .indeterminate
        case GHOSTTY_PROGRESS_STATE_PAUSE: state = .pause
        default: return nil
        }
        self.init(state, percent: report.progress < 0 ? nil : Int(report.progress))
    }
}
