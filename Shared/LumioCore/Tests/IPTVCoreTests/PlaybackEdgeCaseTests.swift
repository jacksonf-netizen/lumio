import Foundation
import Testing
@testable import IPTVCore

/// Things people do at awkward moments: pausing and closing the lid, changing channel on an account
/// with one connection, closing a tile while it's opening.
@Suite("Playback at awkward moments")
@MainActor
struct PlaybackEdgeCaseTests {
    /// The server can still be counting the stream Lumio just closed, so "all connections in use" is
    /// asked again a moment later before giving up.
    @Test func aFullConnectionLimitIsTriedAgainShortly() async throws {
        let world = PlaybackWorld()
        world.scripts[.mpv] = [.fail(EngineFailure(.httpStatus(458))), .fail(EngineFailure(.httpStatus(458))), .play]
        let controller = world.makeController()
        controller.play(TestItems.live(sources: [TestItems.source(TestItems.a, 1, formats: [.ts])]))
        #expect(await world.run(until: { controller.phase == .playing }, limit: 6))
        #expect(world.history.failures.isEmpty)
        await controller.stop()
    }

    @Test func aLimitThatStaysFullIsReported() async throws {
        let world = PlaybackWorld()
        world.scripts[.mpv] = [.fail(EngineFailure(.httpStatus(458)))]
        world.scripts[.avPlayer] = [.fail(EngineFailure(.httpStatus(458)))]
        let controller = world.makeController()
        controller.play(TestItems.live())
        #expect(await world.run(until: { if case .failed = controller.phase { true } else { false } }, limit: 12))
        #expect(await world.connections.totalInUse == 0)
    }

    /// Closing the lid on a paused film and opening it again mustn't start the sound.
    @Test func pausedStaysPausedAfterSleep() async throws {
        let world = PlaybackWorld()
        let controller = world.makeController()
        controller.play(TestItems.movie())
        #expect(await world.run(until: { controller.phase == .playing }))
        await world.run(seconds: 30)
        controller.pause()
        await world.settle()
        world.system.send(.willSleep)
        await world.settle()
        #expect(await world.connections.totalInUse == 0)
        world.system.send(.didWake)
        await world.run(seconds: 60)
        #expect(controller.phase == .paused)
        #expect(world.engine(.mpv)?.loads.count == 1)

        controller.resume()
        #expect(await world.run(until: { controller.phase == .playing }))
        #expect((world.engine(.mpv)?.loads.last?.startPosition ?? 0) > 25)
        await controller.stop()
    }

    @Test func aStreamThatBreaksWhilePausedComesBackOnPlay() async throws {
        let world = PlaybackWorld()
        let controller = world.makeController()
        controller.play(TestItems.live())
        #expect(await world.run(until: { controller.phase == .playing }))
        controller.pause()
        await world.settle()
        world.engine(.mpv)?.emitFailure(EngineFailure(.network))
        await world.run(seconds: 30)
        #expect(controller.phase == .paused)
        controller.resume()
        #expect(await world.run(until: { controller.phase == .playing }))
        await controller.stop()
    }

    /// Pausing before the first picture and playing on goes back to opening. If that stream then never
    /// comes, it's tried again like any other: the user has already asked for it to play.
    @Test func pausingWhileItOpensCanBeUndone() async throws {
        let world = PlaybackWorld()
        world.scripts[.mpv] = [.hang, .play]
        let controller = world.makeController()
        controller.play(TestItems.live())
        #expect(await world.run(until: { world.engine(.mpv)?.loads.count == 1 }))
        controller.pause()
        #expect(controller.phase == .paused)
        await world.run(seconds: 3)
        #expect(controller.phase == .paused)
        controller.resume()
        #expect(controller.phase == .connecting)
        #expect(await world.run(until: { controller.phase == .playing }))
        #expect(world.engine(.mpv)?.loads.count == 2)
        await controller.stop()
    }

    /// Left paused before the first picture, it stays paused, gives its connection back, and opens on play.
    @Test func pausedWhileItOpensStaysPaused() async throws {
        let world = PlaybackWorld()
        world.scripts[.mpv] = [.hang, .play]
        let controller = world.makeController()
        controller.play(TestItems.live())
        #expect(await world.run(until: { world.engine(.mpv)?.loads.count == 1 }))
        controller.pause()
        await world.run(seconds: 60)
        #expect(controller.phase == .paused)
        #expect(world.engine(.mpv)?.loads.count == 1)
        #expect(await world.connections.totalInUse == 0)
        controller.resume()
        #expect(await world.run(until: { controller.phase == .playing }))
        await controller.stop()
    }

    /// The numbers of the last thing played would otherwise be saved as this film's position.
    @Test func aNewItemStartsWithoutTheLastOnesNumbers() async throws {
        let world = PlaybackWorld()
        let controller = world.makeController()
        controller.play(TestItems.live())
        #expect(await world.run(until: { controller.phase == .playing }))
        await world.run(seconds: 5)
        #expect(controller.metrics != nil)
        controller.play(TestItems.movie())
        #expect(controller.metrics == nil)
        await controller.stop()
    }

    /// Three quick presses of → go 90 seconds on, not 30: the position follows at once.
    @Test func skipsInARowAddUp() async throws {
        let world = PlaybackWorld()
        let controller = world.makeController()
        controller.play(TestItems.movie())
        #expect(await world.run(until: { controller.phase == .playing }))
        await world.run(seconds: 10)
        let before = controller.position
        #expect(before > 5)
        for _ in 0..<3 { controller.seek(by: 30) }
        #expect(controller.position == before + 90)
        for _ in 0..<30 { controller.seek(by: -10) }
        #expect(controller.position == 0)
        controller.seek(by: 30)
        await controller.stop()
        #expect(controller.position == 0)
    }

    /// A film that failed to open and then played on Try Again is remembered like any other.
    @Test func progressIsSavedAfterTryAgain() async throws {
        let database = try AppDatabase.inMemory()
        let provider = try ProviderRepository(database: database).insert(TestData.provider())
        let world = PlaybackWorld()
        world.scripts[.mpv] = [.fail(EngineFailure(.httpStatus(404))), .play]
        world.scripts[.avPlayer] = [.fail(EngineFailure(.httpStatus(404)))]
        let controller = world.makeController()
        let tracker = VODProgressTracker()
        let film = TestItems.movie(ext: "mkv")
        controller.play(film)
        tracker.track(film, on: controller, kind: .movie, providerID: provider.id, itemID: "1", library: LibraryRepository(database: database))
        #expect(await world.run(until: { if case .failed = controller.phase { true } else { false } }))
        try await Task.sleep(for: .milliseconds(700)) // (the tracker runs on the real clock)
        controller.retry()
        #expect(await world.run(until: { controller.phase == .playing }))
        await world.run(seconds: 40)
        try await Task.sleep(for: .milliseconds(1200))
        await controller.stop()
        try await Task.sleep(for: .milliseconds(1300))
        let saved = try await VODCatalog(database: database).progress(kind: .movie, providerID: provider.id, itemID: "1")
        #expect((saved?.positionSeconds ?? 0) > 30)
    }

    /// However the clicks land, a tile that was closed isn't left playing.
    @Test func aClosedTileIsNeverLeftPlaying() async throws {
        let environment = AppEnvironment.preview()
        let provider = try environment.providers.repository.insert(TestData.provider())
        try environment.catalog.replaceChannels((1...2).map {
            Channel(providerID: provider.id, streamID: $0, name: "Channel \($0)", sortIndex: $0)
        }, providerID: provider.id)
        try environment.logicalChannels.rebuild()
        let channels = try await LiveCatalog(database: environment.database).allChannels()
        try #require(channels.count == 2)
        let world = PlaybackWorld(connections: environment.connections)
        let session = MultiviewSession(environment: environment) { world.makeController(.tile($0)) }
        session.start(with: nil) {}
        await world.settle()
        var left: [Int] = []
        for yields in 0..<60 {
            session.setChannel(channels[yields % 2], forTile: 0)
            for _ in 0..<yields { await Task.yield() }
            session.clearTile(0)
            for _ in 0..<5 { try await Task.sleep(for: .milliseconds(2)); await world.settle() }
            if world.counter.current > 0 { left.append(yields) }
        }
        #expect(left == [])
        await session.stopAll()
    }
}
