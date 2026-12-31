import Foundation
import GRDB
import Testing
@testable import IPTVCore

@Suite("Audit regressions")
struct AuditRegressionTests {
    @Test func connectionWaitForChangeReturnsWhenCancelled() async throws {
        let manager = ConnectionManager()
        let done = Flag()
        let waiter = Task {
            await manager.waitForChange()
            done.set()
        }
        try await Task.sleep(for: .milliseconds(30))
        waiter.cancel()
        try await Task.sleep(for: .milliseconds(100))
        let cancelledPromptly = done.isSet
        if !cancelledPromptly {
            // Wake any leaked waiter so the test itself does not hang.
            await manager.setLimit(1, for: ProviderID("wake"))
        }
        await waiter.value
        #expect(cancelledPromptly)
    }

    @Test func cancelledSyncDoesNotRecordCancellationAsProviderError() async throws {
        let database = try AppDatabase.inMemory()
        let provider = try ProviderRepository(database: database).insert(TestData.provider("Main"))
        let clock = ManualClock(Date())

        final class SlowSource: SourceProvider, @unchecked Sendable {
            let providerID: ProviderID
            var redactionCredentials: [ProviderCredentials] { [] }
            let started = AsyncStream<Void>.makeStream()
            init(providerID: ProviderID) { self.providerID = providerID }
            func fetchAccount() async throws -> AccountInfo {
                started.continuation.yield()
                try await Task.sleep(for: .seconds(10))
                return AccountInfo(status: "Active", expiresAt: nil, isTrial: false, maxConnections: 1,
                                   activeConnections: 0, allowedOutputFormats: ["ts"], createdAt: nil,
                                   serverTimezone: nil, message: nil)
            }
            func fetchCategories(_ kind: ContentKind) async throws -> [IPTVCore.Category] { [] }
            func fetchChannels() async throws -> [Channel] { [] }
            func fetchMovies() async throws -> [Movie] { [] }
            func fetchSeries() async throws -> [Series] { [] }
            func fetchMovieDetails(streamID: Int) async throws -> MovieDetails { MovieDetails() }
            func fetchSeriesDetails(seriesID: Int) async throws -> SeriesDetails { SeriesDetails(seasons: [], episodes: []) }
            func fetchShortEPG(streamID: Int, limit: Int) async throws -> [Programme] { [] }
            func downloadGuide() async throws -> URL? { nil }
            func liveStreamURL(streamID: Int, format: StreamFormat) -> URL { URL(string: "http://example.invalid/live/1.ts")! }
            func movieURL(streamID: Int, containerExtension: String?) -> URL { URL(string: "http://example.invalid/movie/1.mp4")! }
            func episodeURL(episodeID: String, containerExtension: String?) -> URL { URL(string: "http://example.invalid/series/1.mp4")! }
        }

        struct Factory: SourceFactory {
            let source: SlowSource
            func source(for provider: Provider) throws -> any SourceProvider { source }
        }

        let source = SlowSource(providerID: provider.id)
        let sync = CatalogSyncService(database: database, sources: Factory(source: source),
                                      connections: ConnectionManager(), clock: clock)
        let refreshTask = Task { await sync.refresh(provider.id, parts: .catalog) }
        for await _ in source.started.stream { break }
        await sync.cancel(provider.id)
        _ = await refreshTask.value

        let stored = try #require(try ProviderRepository(database: database).provider(id: provider.id))
        #expect(stored.lastError == nil)
    }

    @Test func backupMatchesDistinctProvidersSharingAServerURLAndSwappedLogicalEPG() async throws {
        let sharedURL = URL(string: "http://shared.example.invalid")!
        let sourceDB = try AppDatabase.inMemory()
        let repo1 = ProviderRepository(database: sourceDB)
        let pA = try repo1.insert(Provider(id: ProviderID("prov-a"), name: "Account 1", serverURL: sharedURL, priority: 0))
        let pB = try repo1.insert(Provider(id: ProviderID("prov-b"), name: "Account 2", serverURL: sharedURL, priority: 1))
        try await sourceDB.writer.write { db in
            try Favorite(providerID: pA.id, itemKind: .channel, itemID: "101").insert(db)
            try Favorite(providerID: pB.id, itemKind: .channel, itemID: "202").insert(db)
            try LogicalEPGOverride(logicalChannelID: "solo:\(pA.id.rawValue):101", epgProviderID: pA.id, epgID: "epg.a").insert(db)
            try LogicalEPGOverride(logicalChannelID: "solo:\(pB.id.rawValue):202", epgProviderID: pB.id, epgID: "epg.b").insert(db)
        }
        let data = try await BackupService(database: sourceDB).export()

        // Destination has two providers on the same shared URL with swapped IDs and different names.
        let destDB = try AppDatabase.inMemory()
        let repo2 = ProviderRepository(database: destDB)
        let d1 = try repo2.insert(Provider(id: ProviderID("prov-b"), name: "Renamed 1", serverURL: sharedURL, priority: 0))
        let d2 = try repo2.insert(Provider(id: ProviderID("prov-a"), name: "Renamed 2", serverURL: sharedURL, priority: 1))

        let summary = try await BackupService(database: destDB).importBackup(data)
        #expect(summary.matchedProviders.count == 2)
        #expect(summary.unmatchedProviders.isEmpty)

        // Favorites must stay separated across the two local providers, not merged onto one.
        let favs = try await destDB.reader.read { db in try Favorite.fetchAll(db) }
        #expect(Set(favs.map(\.providerID)) == [d1.id, d2.id])

        // Swapped IDs (prov-a -> prov-b, prov-b -> prov-a) must not double-replace back.
        let overrides = try await destDB.reader.read { db in try LogicalEPGOverride.fetchAll(db) }
        let byEPG = Dictionary(uniqueKeysWithValues: overrides.map { ($0.epgID, $0.logicalChannelID) })
        #expect(byEPG["epg.a"] == "solo:\(d1.id.rawValue):101")
        #expect(byEPG["epg.b"] == "solo:\(d2.id.rawValue):202")
    }

    @Test func backdropPathRejectsNonWebURLsAndEscapesSpaces() throws {
        let vodJSON = #"""
        {"info": {"backdrop_path": ["file:///etc/passwd"]}}
        """#
        let vodBad = try JSONDecoder().decode(XtreamVODInfo.self, from: Data(vodJSON.utf8))
        #expect(vodBad.info?.backdrop == nil)

        let vodGoodJSON = #"""
        {"info": {"backdrop_path": ["https://img.example/my backdrop.jpg"]}}
        """#
        let vodGood = try JSONDecoder().decode(XtreamVODInfo.self, from: Data(vodGoodJSON.utf8))
        #expect(vodGood.info?.backdrop?.absoluteString == "https://img.example/my%20backdrop.jpg")

        let seriesJSON = #"""
        {"info": {"backdrop_path": ["javascript:alert(1)"]}, "seasons": [], "episodes": {}}
        """#
        let seriesBad = try JSONDecoder().decode(XtreamSeriesInfo.self, from: Data(seriesJSON.utf8))
        #expect(seriesBad.info?.backdrop == nil)
    }

    @Test func searchEscapesLikeWildcardsInRenamedChannelsAndHidesDisabledProviderProgrammes() async throws {
        let database = try AppDatabase.inMemory()
        let enabled = try ProviderRepository(database: database).insert(TestData.provider("Enabled"))
        var disabled = try ProviderRepository(database: database).insert(TestData.provider("Disabled"))
        disabled.isEnabled = false
        try ProviderRepository(database: database).updateSettings(disabled)

        let catalog = CatalogRepository(database: database)
        try catalog.replaceChannels([
            Channel(providerID: enabled.id, streamID: 1, name: "News One", epgChannelID: "news.1"),
        ], providerID: enabled.id)
        try LogicalChannelStore(database: database).rebuild()

        let library = LibraryRepository(database: database)
        let channel = try #require(try await LiveCatalog(database: database).allChannels().first)
        try await library.rename(channel, to: "News Alpha")

        try await database.writer.write { [disabled] db in
            var prog = Programme(providerID: disabled.id, epgID: "disabled.epg",
                                 start: Date().addingTimeInterval(3600),
                                 stop: Date().addingTimeInterval(7200),
                                 title: "Secret Disabled Match")
            try prog.insert(db)
        }

        let search = SearchRepository(database: database)
        // "%" and "_" must not act as SQL LIKE wildcards matching "News Alpha".
        let wildcard = try await search.search("100%")
        #expect(wildcard.channels.isEmpty)
        let underscore = try await search.search("News_Alpha")
        #expect(underscore.channels.isEmpty)

        // Programmes belonging to a disabled provider must not show up in Search.
        let disabledHits = try await search.search("Secret Disabled")
        #expect(disabledHits.programmes.isEmpty)
    }

    @Test func xmltvStagingStopsWhenCancelledAndRemovesTempFile() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lumio-stage-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let input = dir.appendingPathComponent("guide.xml")
        // Larger than one 256 KiB staging chunk so the cancellation check triggers mid-copy.
        let mark = Data(UUID().uuidString.utf8)
        let payload = mark + Data(repeating: UInt8(ascii: "A"), count: 600_000)
        try payload.write(to: input)

        var chunks = 0
        #expect(throws: CancellationError.self) {
            _ = try XMLTVStaging.stage(input, shouldContinue: {
                chunks += 1
                return chunks == 1
            })
        }

        // Other tests stage guides at the same time: only this one's start with the mark.
        let folder = FileManager.default.temporaryDirectory
        let staged = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix("xmltv-") }
        let leaked = staged.filter { name in
            let handle = try? FileHandle(forReadingFrom: folder.appendingPathComponent(name))
            return (try? handle?.read(upToCount: mark.count)) == mark
        }
        #expect(leaked.isEmpty)
    }

    @Test func channelsStoredByAStoppedRefreshAreStillMerged() async throws {
        let database = try AppDatabase.inMemory()
        let provider = try ProviderRepository(database: database).insert(TestData.provider("A"))
        let transport = StubTransport.healthyProvider()
        let service = CatalogSyncService(database: database, sources: StubSourceFactory(transports: [provider.id: transport]),
                                         connections: ConnectionManager(), clock: ManualClock(.fixtureNow))
        await service.refresh(provider.id, parts: .catalog)

        // The provider adds a channel, and the refresh that stores it is stopped during the movies.
        var streams = try #require(try JSONSerialization.jsonObject(with: Fixture.data("xtream/live_streams.json")) as? [[String: Any]])
        streams.append(["stream_id": 987654, "name": "Brand New Channel", "category_id": "1", "num": 99])
        transport.set("get_live_streams", body: String(decoding: try JSONSerialization.data(withJSONObject: streams), as: UTF8.self))
        transport.delay = .milliseconds(150)
        let events = await service.events()
        let stopped = Task { await service.refresh(provider.id, parts: .catalog) }
        for await event in events {
            if case .step(_, .movies) = event { break }
        }
        await service.cancel(provider.id)
        _ = await stopped.value

        transport.delay = nil
        await service.refresh(provider.id, parts: .catalog)
        let (channels, merged) = try await database.reader.read { db in
            (try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM channel WHERE streamID = 987654"),
             try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM logicalChannelMember WHERE streamID = 987654"))
        }
        #expect(channels == 1)
        #expect(merged == 1)
    }

    @Test(arguments: [["Two"], ["Other", "Two"]])
    func aBackupPutsAnAccountOnTheOneWithItsName(local: [String]) async throws {
        let url = URL(string: "http://shared.example.com")!
        let source = try AppDatabase.inMemory()
        for (index, name) in ["One", "Two"].enumerated() {
            let provider = try ProviderRepository(database: source).insert(Provider(id: ProviderID("old-\(name)"), name: name, serverURL: url, priority: index))
            try await source.writer.write { db in
                try Favorite(providerID: provider.id, itemKind: .channel, itemID: name).insert(db)
            }
        }
        let data = try await BackupService(database: source).export()

        let library = try AppDatabase.inMemory()
        for (index, name) in local.enumerated() {
            _ = try ProviderRepository(database: library).insert(Provider(id: ProviderID("new-\(name)"), name: name, serverURL: url, priority: index))
        }
        _ = try await BackupService(database: library).importBackup(data)
        let favorites = try await library.reader.read { db in try Favorite.fetchAll(db) }
        #expect(favorites.first { $0.itemID == "Two" }?.providerID == ProviderID("new-Two"))
    }
}
