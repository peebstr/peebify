import BackgroundTasks
import UIKit

/// Asks iOS to keep Peebuz running for its Soulseek downloads, which shows their progress on the lock screen.
@MainActor
final class DownloadKeeper {
    private let name: String?
    private var task: BGContinuedProcessingTask?
    private var isRequested = false
    /// Everything downloaded since the task began, so the progress never goes back.
    private var batch: Set<String> = []
    private var shown = (text: "", at: ContinuousClock.now)

    var isRunning: Bool { task != nil }

    /// Has to be made once, before the app has finished launching.
    init() {
        // Signing tools can change the app's identifier, and iOS then refuses the task.
        let allowed = Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String]
        name = allowed?.first { $0.hasPrefix((Bundle.main.bundleIdentifier ?? "") + ".") }
        guard let name else { return }
        BGTaskScheduler.shared.register(forTaskWithIdentifier: name, using: .main) { [weak self] task in
            MainActor.assumeIsolated {
                guard let self, let task = task as? BGContinuedProcessingTask else { return task.setTaskCompleted(success: false) }
                self.started(task)
            }
        }
    }

    private func started(_ new: BGContinuedProcessingTask) {
        guard isRequested else { return new.setTaskCompleted(success: true) }
        task = new
        new.expirationHandler = { [weak self] in Task { @MainActor in self?.finish(success: false) } }
    }

    private func finish(success: Bool) {
        task?.setTaskCompleted(success: success)
        if task == nil, isRequested, let name { BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: name) }
        (task, isRequested, batch) = (nil, false, [])
    }

    /// Call when a download starts, moves or ends.
    func update(_ downloads: [Soulseek.Download]) {
        let active = downloads.filter(\.isActive)
        guard !active.isEmpty else { return finish(success: true) }
        batch.formUnion(active.map(\.id))
        let mine = downloads.filter { batch.contains($0.id) }
        let done = mine.count { !$0.isActive }
        let text = "\(done) of \(mine.count) \(mine.count == 1 ? "song" : "songs") done"
        request(text)
        guard let task else { return }
        let total = mine.reduce(0) { $0 + Int64(clamping: $1.find.size) }
        let received = mine.reduce(0) { $0 + Int64(clamping: $1.isActive ? $1.received : $1.find.size) }
        task.progress.totalUnitCount = max(total, 1)
        task.progress.completedUnitCount = min(received, total)
        if text != shown.text, ContinuousClock.now - shown.at > .seconds(1) {
            shown = (text, .now)
            task.updateTitle("Downloading from Soulseek", subtitle: text)
        }
    }

    private func request(_ text: String) {
        guard let name, !isRequested else { return }
        // iOS only accepts this while the app is open.
        guard UIApplication.shared.applicationState == .active else { return }
        isRequested = true
        shown = (text, .now)
        let request = BGContinuedProcessingTaskRequest(identifier: name, title: "Downloading from Soulseek", subtitle: text)
        // If iOS refuses, downloads still run while the app is open.
        try? BGTaskScheduler.shared.submit(request)
    }
}
