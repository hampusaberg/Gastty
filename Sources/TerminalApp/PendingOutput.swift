import GhosttyKit
import os

final class PendingOutput: Sendable {
    struct Batch {
        var shape: ghostty_action_mouse_shape_e?
        var link: String?
        var progress: PaneProgress?
        var attention = false
        var notification: (title: String, body: String)?

        mutating func report(_ value: PaneProgress) {
            if let progress, progress.percent != nil || progress.state == .remove || progress.state == .indeterminate {
                self.progress = value.following(progress)
            } else {
                progress = value
            }
        }
    }

    private let metadata = OSAllocatedUnfairLock(initialState: PaneMetadata())

    var pendingMetadata: PaneMetadata.Batch? { metadata.withLock { $0.pending } }

    func enqueueMetadata(for host: SurfaceHostView, title: String? = nil, directory: String? = nil) {
        guard let deadline = metadata.withLock({ $0.record(title: title, directory: directory) }) else { return }
        DispatchQueue.main.asyncAfter(deadline: deadline) { [weak host, self] in
            guard let batch = metadata.withLock({ $0.drain() }), let host, !host.closing else { return }
            if let directory = batch.directory { host.workingDirectory = directory }
            if batch.sawTitle { host.sampleForegroundAfterTitle() }
            if let title = batch.title { host.session?.applyTitle(title, from: host) }
        }
    }

    private let pending = OSAllocatedUnfairLock<Batch?>(initialState: nil)

    func enqueue(for host: SurfaceHostView, _ update: @Sendable (inout Batch) -> Void) {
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
