import AppKit
import Foundation
import Testing
@testable import IPTVCore
@testable import IPTVPlayback

/// End-to-end reliability tests: real engines against the local fault-injecting harness.
///
/// Start the harness first, then run:
///   python3 Tools/StreamHarness/harness.py --port 8098 --quiet &
///   swift test --filter HarnessIntegrationTests
/// The suite is skipped when the harness isn't running.
@Suite("Harness integration (real engines)", .serialized, .enabled(if: Harness.isRunning))
@MainActor
struct HarnessIntegrationTests {
    let provider = ProviderID("harness")

    func controller(settings: PlaybackSettings = PlaybackSettings()) -> PlaybackController {
        PlaybackController(purpose: .main, settings: settings, dependencies: PlaybackDependencies(
            connections: ConnectionManager(defaultLimit: 2), resolver: HarnessResolver(),
            makeEngine: { kind in
                kind == .mpv ? MPVEngine(headless: true) as any PlaybackEngine : AVPlayerEngine()
            }))
    }

    func item(_ channel: Int, formats: [StreamFormat] = [.ts, .m3u8]) -> PlaybackItem {
        PlaybackItem(id: "harness:\(channel)", title: "Harness \(channel)", content: .live, sources: [
            PlaybackSource(providerID: provider, itemID: String(channel), providerName: "Harness", allowedFormats: formats),
        ])
    }

    func waitFor(_ seconds: Double, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return condition()
    }

    init() async throws {
        // Every test starts from a healthy harness, even if an earlier run was interrupted.
        try await Harness.control("normal")
    }

    @Test(arguments: [1, 2, 3])
    func mpvPlaysEachChannelQuickly(channel: Int) async throws {
        try await Harness.control("normal")
        let player = controller()
        let started = Date()
        player.play(item(channel, formats: [.ts]))
        #expect(await waitFor(10) { player.phase == .playing })
        let elapsed = Date().timeIntervalSince(started)
        print("Harness channel \(channel): first frame after \(String(format: "%.2f", elapsed)) s")
        #expect(elapsed < 4)
        try await Task.sleep(for: .seconds(2))
        let metrics = try #require(player.metrics)
        print("Harness channel \(channel): \(metrics)")
        #expect(metrics.videoCodec == ["1": "h264", "2": "hevc", "3": "h264"]["\(channel)"])
        #expect((metrics.position ?? 0) > 0)
        await player.stop()
        await player.shutdown()
    }

    /// Joining a running channel starts between keyframes, where the first pictures can't be decoded.
    /// That mustn't push the whole channel onto software decoding.
    @Test(arguments: [1, 2, 3])
    func joiningARunningChannelKeepsHardwareDecoding(channel: Int) async throws {
        // Two viewers fill the harness's usual limit, and the last case's may still be closing.
        try await Harness.control("maxconn?n=6")
        let first = controller(), second = controller()
        first.play(item(channel, formats: [.ts]))
        #expect(await waitFor(10) { first.phase == .playing })
        try await Task.sleep(for: .seconds(5)) // until the stream's start is out of the server's backlog
        second.play(item(channel, formats: [.ts]))
        #expect(await waitFor(10) { second.phase == .playing })
        #expect(await waitFor(3) { second.metrics?.hardwareDecoder != nil })
        #expect(second.metrics?.hardwareDecoder?.hasPrefix("videotoolbox") == true)
        for player in [first, second] {
            await player.stop()
            await player.shutdown()
        }
        // The server notices closed connections a moment later; they'd count against the next test.
        for _ in 0..<50 where try await Harness.openStreams() > 0 { try await Task.sleep(for: .milliseconds(100)) }
        try await Harness.control("maxconn?n=2")
    }

    /// Going to full screen or resizing the window must not stop the picture: restarting the decoder made
    /// it wait for the next complete picture (seconds, on a live channel) and then rush to catch up.
    @Test(arguments: [1, 2, 3])
    func resizingKeepsThePictureMoving(channel: Int) async throws {
        let engine = MPVEngine()
        engine.isMuted = true
        engine.videoView.setFrameSize(NSSize(width: 640, height: 360))
        let player = PlaybackController(purpose: .main, settings: PlaybackSettings(), dependencies: PlaybackDependencies(
            connections: ConnectionManager(defaultLimit: 2), resolver: HarnessResolver(), makeEngine: { _ in engine }))
        player.play(item(channel, formats: [.ts]))
        #expect(await waitFor(10) { player.phase == .playing })
        try await Task.sleep(for: .seconds(4))
        let output = { "\(engine.debugProperty("osd-width") ?? "-")x\(engine.debugProperty("osd-height") ?? "-")" }
        // Three times, as every second resize goes another way.
        for size in [NSSize(width: 960, height: 540), NSSize(width: 800, height: 500), NSSize(width: 640, height: 360)] {
            let before = output()
            engine.videoView.setFrameSize(size)
            var last = engine.debugProperty("time-pos"), movedAt = Date(), still = 0.0
            let started = Date()
            while Date().timeIntervalSince(started) < 4 {
                try await Task.sleep(for: .milliseconds(20))
                let position = engine.debugProperty("time-pos")
                if position != last { (last, movedAt) = (position, Date()) }
                still = max(still, Date().timeIntervalSince(movedAt))
            }
            let drawable = try #require(engine.videoView.layer as? CAMetalLayer).drawableSize
            print("Harness channel \(channel): \(before) → \(output()), picture still for \(String(format: "%.2f", still)) s")
            #expect(output() == "\(Int(drawable.width))x\(Int(drawable.height))")
            #expect(output() != before)
            #expect(still < 0.5)
        }
        await player.stop()
        await player.shutdown()
    }

    /// Pausing belongs to what was playing: the next channel plays.
    @Test func aChannelChosenWhilePausedPlays() async throws {
        let player = controller()
        player.play(item(1, formats: [.ts]))
        #expect(await waitFor(10) { player.phase == .playing })
        player.pause()
        #expect(await waitFor(3) { player.phase == .paused })
        player.play(item(3, formats: [.ts]))
        #expect(await waitFor(8) { player.phase == .playing })
        await player.stop()
        await player.shutdown()
    }

    /// With one connection, the server may still count the last channel's stream when the next one opens.
    @Test func changingChannelsWorksWithOneConnection() async throws {
        try await Harness.control("maxconn?n=1")
        let player = controller()
        var failed = 0
        for turn in 0..<8 {
            player.play(item([1, 3][turn % 2], formats: [.ts]))
            if await !waitFor(8, { player.phase == .playing }) { failed += 1 }
        }
        #expect(failed == 0)
        await player.stop()
        await player.shutdown()
        for _ in 0..<50 where try await Harness.openStreams() > 0 { try await Task.sleep(for: .milliseconds(100)) }
        try await Harness.control("maxconn?n=2")
    }

    /// Pausing before the first picture, then playing, must end up playing (not stuck on "paused").
    /// The picture can come within 50 ms when the harness is already sending the channel, so this pauses
    /// the moment the engine has the stream, not at the next `waitFor` look.
    @Test(arguments: [EngineKind.mpv, .avPlayer])
    func pausingWhileItOpensCanBeUndone(engine: EngineKind) async throws {
        var settings = PlaybackSettings()
        settings.defaultEngine = engine
        let player = controller(settings: settings)
        player.play(item(1, formats: [engine == .mpv ? .ts : .m3u8]))
        let deadline = Date().addingTimeInterval(5)
        while player.engine == nil, Date() < deadline { await Task.yield() }
        #expect(player.engine?.kind == engine)
        #expect(player.phase == .connecting)
        player.pause()
        #expect(await waitFor(1) { player.phase == .paused })
        try await Task.sleep(for: .seconds(3))
        #expect(player.phase == .paused)
        player.resume()
        #expect(await waitFor(5) { player.phase == .playing })
        // It's the same stream going on, not a new one after a timeout.
        #expect(player.reconnectCount == 0)
        await player.stop()
        await player.shutdown()
    }

    /// Stopping before mpv has said it's opening the stream must still close it: a stream nobody can
    /// see would go on making sound and hold one of the provider's connections.
    @Test func stoppingRightAfterOpeningClosesTheStream() async throws {
        let engine = MPVEngine(headless: true)
        let url = Harness.base.appending(path: "live/test/test/1.ts")
        for _ in 0..<5 {
            engine.load(EngineRequest(url: url, isLive: true, startPosition: nil, userAgent: "Lumio-Tests",
                                      buffer: .normal, secrets: []))
            await engine.stop()
            try await Task.sleep(for: .milliseconds(700))
            #expect(engine.debugProperty("idle-active") == "yes")
        }
        engine.shutdown()
    }

    @Test func stallTriggersReconnectAndRecovers() async throws {
        try await Harness.control("normal")
        var settings = PlaybackSettings()
        settings.stallTimeout = 4
        let player = controller(settings: settings)
        player.play(item(1, formats: [.ts]))
        #expect(await waitFor(10) { player.phase == .playing })

        try await Harness.control("stall")
        // The engine has a few seconds buffered, then the watchdog fires.
        #expect(await waitFor(20) { player.phase.isRecovering })
        try await Harness.control("normal")
        #expect(await waitFor(20) { player.phase == .playing })
        #expect(player.reconnectCount >= 1)
        await player.stop()
        await player.shutdown()
    }

    @Test func droppedConnectionReconnects() async throws {
        try await Harness.control("normal")
        let player = controller()
        player.play(item(1, formats: [.ts]))
        #expect(await waitFor(10) { player.phase == .playing })
        try await Harness.control("drop")
        #expect(await waitFor(20) { player.reconnectCount >= 1 })
        #expect(await waitFor(20) { player.phase == .playing })
        await player.stop()
        await player.shutdown()
    }

    @Test func httpErrorsProduceSpecificMessages() async throws {
        try await Harness.control("status?code=404")
        let player = controller()
        player.play(item(1, formats: [.ts]))
        #expect(await waitFor(30) { if case .failed = player.phase { true } else { false } })
        guard case .failed(let failure) = player.phase else {
            try await Harness.control("normal")
            return
        }
        print("404 message: \(failure.message)")
        #expect(failure.message.contains("404"))
        try await Harness.control("normal")
        await player.shutdown()
    }
}

enum Harness {
    static let base = URL(string: ProcessInfo.processInfo.environment["IPTV_HARNESS_URL"] ?? "http://127.0.0.1:8098")!

    static var isRunning: Bool {
        var request = URLRequest(url: base.appending(path: "control/state"))
        request.timeoutInterval = 1
        let semaphore = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var ok = false
        URLSession.shared.dataTask(with: request) { _, response, _ in
            ok = (response as? HTTPURLResponse)?.statusCode == 200
            semaphore.signal()
        }.resume()
        _ = semaphore.wait(timeout: .now() + 2)
        return ok
    }

    static func openStreams() async throws -> Int {
        let (data, _) = try await URLSession.shared.data(from: base.appending(path: "control/state"))
        return (try JSONSerialization.jsonObject(with: data) as? [String: Any])?["open_streams"] as? Int ?? 0
    }

    static func control(_ command: String) async throws {
        let url = URL(string: base.absoluteString + "/control/" + command)!
        _ = try await URLSession.shared.data(from: url)
    }
}

struct HarnessResolver: StreamURLResolver {
    func url(for source: PlaybackSource, content: PlaybackItem.Content, format: StreamFormat?) throws -> URL {
        Harness.base.appending(path: "live/test/test/\(source.itemID).\(format?.rawValue ?? "ts")")
    }
    func userAgent(for providerID: ProviderID) -> String { "Lumio-Tests" }
    func redactionCredentials(for providerID: ProviderID) -> [ProviderCredentials] {
        [ProviderCredentials(username: "test", password: "test")]
    }
}
