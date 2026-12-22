import Foundation

/// Whether mpv should ask for VideoToolbox. On Apple silicon it decodes H.264 and HEVC at once, but
/// when the system's decoder service is stuck, opening it hangs for about 15 seconds before mpv
/// falls back to software, and every new player (each channel change, each multiview tile) would
/// wait again. After one such hang, players use software decoding until the app restarts.
enum HardwareDecoding {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var avoidValue =
        ProcessInfo.processInfo.environment["IPTV_SOFTWARE_DECODING"] != nil  // testing: force software

    static var avoid: Bool {
        get { lock.withLock { avoidValue } }
        set { lock.withLock { avoidValue = newValue } }
    }

    /// How many pictures in a row VideoToolbox may fail on before mpv switches to software decoding,
    /// for as long as the channel plays. A live channel is joined partway through, where nothing can
    /// be decoded until the next complete picture (a keyframe, usually 1 to 5 seconds away). mpv's own
    /// limit of 3 gave up before that, so most channels were decoded in software, which uses far more
    /// battery. (Newer mpv versions wait for the keyframe themselves.) 300 is 5 seconds at 60 fps and
    /// 12 at 25 fps, inside the 15 seconds a channel gets to start.
    static let failuresAllowed = 300

    /// Formats VideoToolbox always handles here, so software decoding for them means it failed.
    static let alwaysHardware: Set<String> = ["h264", "hevc"]

    /// True when a stream VideoToolbox should have decoded ended up on software after a long wait
    /// for the first frame (a hang, not a slow server: a slow server leaves mpv on VideoToolbox).
    static func hung(codec: String?, decoder: String?, secondsToFirstFrame: Double) -> Bool {
        guard let codec, alwaysHardware.contains(codec) else { return false }
        return decoder == "no" && secondsToFirstFrame >= 5
    }
}
