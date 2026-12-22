import Foundation
import MediaPlayer
import IPTVCore

/// Hardware media keys: play/pause, and next/previous track change channel.
@MainActor
final class MediaKeys {
    static let shared = MediaKeys()

    private weak var state: AppState?
    private var registered = false

    func attach(_ state: AppState) {
        self.state = state
        guard !registered else { return }
        registered = true
        let center = MPRemoteCommandCenter.shared()
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.state?.togglePause() }
            return .success
        }
        center.playCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.state?.heardPlayer.resume() }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.state?.heardPlayer.pause() }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.state?.zap(by: 1) }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.state?.zap(by: -1) }
            return .success
        }
    }
}
