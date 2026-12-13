import Foundation
import IPTVCore
import Observation

/// Keeps the screen on (and the screen saver away) while something is being watched. macOS only
/// counts keys and the mouse as activity, so without this it turns the screen off mid-programme.
@MainActor
final class ScreenKeeper {
    /// How long the screen is still kept on after watching stops, so that a short network drop
    /// doesn't turn it off. After that macOS's own timer applies.
    var grace: Duration = .seconds(60)
    private var activity: (any NSObjectProtocol)?
    private var release: Task<Void, Never>?

    var isKeepingOn: Bool { activity != nil }

    /// Calls `isWatching` now, and again whenever something it read changes.
    func follow(_ isWatching: @escaping @MainActor () -> Bool) {
        let watching = withObservationTracking(isWatching) { [weak self] in
            Task { @MainActor in self?.follow(isWatching) }
        }
        update(watching)
    }

    private func update(_ watching: Bool) {
        if watching {
            release?.cancel()
            release = nil
            guard activity == nil else { return }
            activity = ProcessInfo.processInfo.beginActivity(options: .idleDisplaySleepDisabled, reason: "Watching in Lumio")
            Log.app.info("Keeping the screen on")
        } else if activity != nil, release == nil {
            release = Task { [weak self, grace] in
                try? await Task.sleep(for: grace)
                guard !Task.isCancelled else { return }
                self?.letGo()
            }
        }
    }

    private func letGo() {
        release = nil
        guard let activity else { return }
        ProcessInfo.processInfo.endActivity(activity)
        self.activity = nil
        Log.app.info("The screen may turn off again")
    }
}
