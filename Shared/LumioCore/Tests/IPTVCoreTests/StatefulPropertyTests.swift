import Foundation
import GRDB
import Testing
@testable import IPTVCore

/// Rules that must hold after any sequence of events, not just one: random sequences are played
/// against the real database and player, and compared with a simple model of what should result.
@Suite("Properties: the stored catalog")
struct CatalogPropertyTests {
    static let searchIndexes = ["channelFTS", "movieFTS", "seriesFTS", "programmeFTS"]

    /// SQLite's own check that a search index holds exactly what its table does. Throws when it doesn't.
    static func checkSearchIndexes(_ database: AppDatabase) throws {
        try database.writer.write { db in
            for index in searchIndexes { try db.execute(sql: "INSERT INTO \(index)(\(index), rank) VALUES ('integrity-check', 1)") }
        }
    }

    /// Whatever a provider sends, in whatever order, what's stored is the last list it sent and
    /// search agrees with it. Covers the one-pass index rebuild for big lists.
    @Test func theCatalogIsAlwaysTheLastListSent() throws {
        try forAll(12, { random in
            random.list(2...5) { random -> [Int: String] in
                let many = random.chance(30)
                return Dictionary((0..<(many ? CatalogRepository.bulkInserts + 200 : random.int(0...30))).map { _ in
                    (random.int(0...(many ? 5_000 : 40)), random.pick(["ESPN", "BBC One", "Tom & Jerry", "Fílm"]) + " \(random.int(0...3))")
                }, uniquingKeysWith: { a, _ in a })
            }
        }) { lists in
            let database = try AppDatabase.inMemory()
            let provider = try ProviderRepository(database: database).insert(TestData.provider())
            let catalog = CatalogRepository(database: database)
            var before: [Int: String] = [:]
            for list in lists {
                let movies = list.sorted { $0.key < $1.key }.map { Movie(providerID: provider.id, streamID: $0.key, name: $0.value) }
                let stats = try catalog.replaceMovies(movies, providerID: provider.id)
                try catalog.replaceChannels(movies.map { Channel(providerID: provider.id, streamID: $0.streamID, name: $0.name) }, providerID: provider.id)
                let stored = try database.reader.read { db in try Movie.fetchAll(db) }
                if Dictionary(uniqueKeysWithValues: stored.map { ($0.streamID, $0.name) }) != list { return "stored \(stored.count) of \(list.count)" }
                let added = list.keys.filter { before[$0] == nil }.count, removed = before.keys.filter { list[$0] == nil }.count
                if stats.inserted != added || stats.deleted != removed { return "counted \(stats), really \(added) new and \(removed) gone" }
                try Self.checkSearchIndexes(database)
                before = list
            }
            return nil
        }
    }

    /// A stray empty answer once emptied Live TV. Only two in a row may.
    @Test func onlyTwoEmptyAnswersInARowEmptyTheCatalog() async throws {
        try await forAll(25, { $0.list(1...8) { $0.chance(50) } }) { answers in
            let database = try AppDatabase.inMemory()
            let provider = try ProviderRepository(database: database).insert(TestData.provider())
            let transport = StubTransport.healthyProvider()
            let service = CatalogSyncService(database: database, sources: StubSourceFactory(transports: [provider.id: transport]),
                                             connections: ConnectionManager(), clock: ManualClock(.fixtureNow))
            var stored = false, lastWasEmpty = false
            for isEmpty in answers {
                if isEmpty { transport.set("get_live_streams", body: "[]") } else { transport.set("get_live_streams", fixture: "xtream/live_streams.json") }
                _ = await service.refresh(provider.id, parts: .live)
                if !isEmpty { stored = true } else if lastWasEmpty { stored = false }
                // An empty answer that emptied the catalog (or found nothing to keep) starts afresh.
                lastWasEmpty = isEmpty && stored
                let count = try CatalogRepository(database: database).counts(providerID: provider.id).channels
                if (count > 0) != stored { return "after \(answers): \(count) channels, expected \(stored ? "some" : "none")" }
            }
            return nil
        }
    }

    /// 0.1.1: a refresh finishing after an edit put the old name or address back.
    @Test func editsAndRefreshesNeverUndoEachOther() throws {
        try forAll(150, { random in (0..<8).shuffled(using: &random) }) { order in
            let database = try AppDatabase.inMemory()
            let providers = ProviderRepository(database: database)
            let id = try providers.insert(TestData.provider("Old")).id
            // An edit and a refresh each read the provider, change their part, and write it later.
            var edit: Provider?, refresh: Provider?, edited = false, refreshed = false
            for step in order {
                switch step {
                case 0: edit = try providers.provider(id: id)
                case 1: refresh = try providers.provider(id: id)
                case 2: if var edit { edit.name = "New"; edit.epgTimeOffsetMinutes = 60; try providers.updateSettings(edit); edited = true }
                case 3: if var refresh { refresh.accountStatus = "Active"; refresh.maxConnections = 3; try providers.updateStatus(refresh); refreshed = true }
                default: break
                }
            }
            let now = try #require(try providers.provider(id: id))
            if edited, now.name != "New" || now.epgTimeOffsetMinutes != 60 { return "the edit was undone" }
            return refreshed && now.maxConnections != 3 ? "the refresh was undone" : nil
        }
    }

    /// A download cut off anywhere keeps every programme there was.
    @Test func aCutOffGuideNeverLosesProgrammes() async throws {
        let whole = Fixture.data("xmltv/guide.xml")
        let database = try AppDatabase.inMemory()
        let provider = try ProviderRepository(database: database).insert(TestData.provider())
        let ids = ["bbcone.uk", "skyspmainevhd.uk"]
        try CatalogRepository(database: database).replaceChannels(ids.enumerated().map {
            Channel(providerID: provider.id, streamID: $0, name: $1, epgChannelID: $1)
        }, providerID: provider.id)
        let clock = ManualClock(.fixtureNow)
        let importer = EPGImporter(database: database, clock: clock)
        func stored() throws -> Set<String> {
            Set(try database.reader.read { db in try String.fetchAll(db, sql: "SELECT epgID || start || title FROM programme") })
        }
        _ = try await importer.importGuide(file: Fixture.url("xmltv/guide.xml"), providerID: provider.id)
        let all = try stored()
        try #require(!all.isEmpty)
        try await forAll(60, { $0.int(0...(whole.count - 8)) }) { length in
            clock.advance(1)
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("cut-\(UUID().uuidString).xml")
            try whole.prefix(length).write(to: file)
            defer { try? FileManager.default.removeItem(at: file) }
            _ = try? await importer.importGuide(file: file, providerID: provider.id)
            let left = try stored()
            return left.isSuperset(of: all) ? nil : "cut at \(length) of \(whole.count) lost \(all.subtracting(left).count) programmes"
        }
        try Self.checkSearchIndexes(database)
    }

    /// Guides repeat programmes, change them and drop them. Whatever comes, what's stored is the last
    /// guide and search agrees with it (new programmes are added to the index together).
    @Test func theGuideIsAlwaysTheLastOneImported() async throws {
        struct Entry: Sendable { var channel: Int, slot: Int, title: String }
        try await forAll(25, { random in
            random.list(1...4) { random in random.list(1...60) { Entry(channel: $0.int(0...3), slot: $0.int(0...9), title: $0.pick(["News", "Film", "Match", "Quiz"])) } }
        }) { guides in
            let database = try AppDatabase.inMemory()
            let provider = try ProviderRepository(database: database).insert(TestData.provider())
            try CatalogRepository(database: database).replaceChannels((0...3).map {
                Channel(providerID: provider.id, streamID: $0, name: "C\($0)", epgChannelID: "c\($0)")
            }, providerID: provider.id)
            let clock = ManualClock(.fixtureNow)
            for guide in guides {
                clock.advance(60)
                func stamp(_ slot: Int) -> String {
                    let time = Date.fixtureNow.addingTimeInterval(Double(slot) * 1_800)
                    return time.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false)
                        .dateSeparator(.omitted).timeSeparator(.omitted)).filter(\.isNumber)
                }
                let xml = "<tv>" + guide.map {
                    "<programme start=\"\(stamp($0.slot))\" stop=\"\(stamp($0.slot + 1))\" channel=\"C\($0.channel)\"><title>\($0.title)</title></programme>"
                }.joined() + "</tv>"
                let file = FileManager.default.temporaryDirectory.appendingPathComponent("guide-\(UUID().uuidString).xml")
                try Data(xml.utf8).write(to: file)
                defer { try? FileManager.default.removeItem(at: file) }
                // Small batches, so repeats land both within one and across two.
                _ = try await EPGImporter(database: database, clock: clock, batchSize: 7).importGuide(file: file, providerID: provider.id)
                let wanted = Dictionary(guide.map { ("c\($0.channel)|\($0.slot)", $0.title) }, uniquingKeysWith: { _, last in last })
                let stored = try await database.reader.read { db in try Programme.fetchAll(db) }
                let got = Dictionary(uniqueKeysWithValues: stored.map { ("\($0.epgID)|\(Int($0.start.timeIntervalSince(.fixtureNow)) / 1_800)", $0.title) })
                if got != wanted { return "stored \(got.count) programmes, the guide has \(wanted.count)" }
                try Self.checkSearchIndexes(database)
            }
            return nil
        }
    }

    /// Only the merged channels that changed are written. The outcome is the same as starting over.
    @Test func mergingOnlyWhatChangedEqualsStartingOver() throws {
        try forAll(60, { random in
            random.list(1...4) { random in
                let inputs = MatchingPropertyTests.channels(&random)
                return inputs.filter { _ in random.chance(85) }
            }
        }) { rounds in
            let database = try AppDatabase.inMemory()
            let providers = try MatchingPropertyTests.providers.enumerated().map { index, id in
                var provider = TestData.provider(id.rawValue, id: id)
                provider.priority = index
                return try ProviderRepository(database: database).insert(provider)
            }
            let store = LogicalChannelStore(database: database), catalog = CatalogRepository(database: database)
            for inputs in rounds {
                for provider in providers { try catalog.replaceChannels(inputs.map(\.channel).filter { $0.providerID == provider.id }, providerID: provider.id) }
                let output = try store.rebuild()
                let (logical, members) = try database.reader.read { db in (try LogicalChannel.fetchSet(db), try LogicalChannelMember.fetchSet(db)) }
                if logical != Set(output.logicalChannels) || members != Set(output.members) { return "stored \(logical.count) groups of \(output.logicalChannels.count)" }
                let before = try database.reader.read { db in db.totalChangesCount }
                try store.rebuild()
                let changes = try database.reader.read { db in db.totalChangesCount } - before
                if changes != 0 { return "merging again wrote \(changes) rows" }
            }
            return nil
        }
    }

    /// Typed text is looked for as it is: "%" and "_" mean something else to the database.
    @Test func searchingMoviesFindsTheTextTyped() async throws {
        let database = try AppDatabase.inMemory()
        let provider = try ProviderRepository(database: database).insert(TestData.provider())
        let names = ["100% Wolf", "1000 Wolves", "Snake_Eyes", "Snake Eyes", "Back\\slash", "Up", "It's", "\"Quoted\""]
        try CatalogRepository(database: database).replaceMovies(names.enumerated().map { Movie(providerID: provider.id, streamID: $0, name: $1) }, providerID: provider.id)
        let vod = VODCatalog(database: database), search = SearchRepository(database: database)
        try await forAll(150, { $0.text(1...3, of: ["1", "0", "%", "_", "\\", "S", "e", "'", "\"", "up", "wol", "*", "(", "-", ":"]) }) { text in
            let found = try await vod.items(.movie, search: text).map(\.name)
            let wanted = names.filter { $0.lowercased().contains(text.lowercased()) }
            if found != wanted { return "“\(text)” found \(found), not \(wanted)" }
            // The search page has its own rules; any text must at least not fail.
            _ = try await search.search(text)
            return nil
        }
    }

    /// Restoring a backup onto the library it came from changes nothing.
    @Test func restoringYourOwnBackupChangesNothing() async throws {
        try await forAll(20, { ($0.int(1...3), $0.int(0...9_999)) }) { count, seed in
            let database = try AppDatabase.inMemory()
            var random = SeededGenerator(seed: UInt64(seed))
            for index in 0..<count {
                var provider = TestData.provider("P\(index)")
                provider.serverURL = URL(string: "http://p\(index).test")!
                _ = try ProviderRepository(database: database).insert(provider)
                let reorder = random.int(0...5), id = provider.id
                try await database.writer.write { db in
                    try TestData.seedEverything(for: id, in: db)
                    try db.execute(sql: "UPDATE favorite SET sortIndex = ?", arguments: [reorder])
                }
            }
            let tables = ["provider", "favorite", "watchProgress", "channelOverride", "categoryOverride", "customGroup", "customGroupMember",
                          "channelLinkOverride", "epgMappingOverride", "logicalEPGOverride"]
            func contents() async throws -> [String] {
                try await database.reader.read { db in try tables.flatMap { table in
                    // Backups keep dates to the second.
                    try Row.fetchAll(db, sql: "SELECT * FROM \(table)").map { $0.description.replacing(/(At:\d+)\.\d+/, with: { $0.output.1 }) }.sorted()
                } }
            }
            let before = try await contents()
            let backup = BackupService(database: database)
            let data = try await backup.export()
            let summary = try await backup.importBackup(data)
            let after = try await contents()
            if summary.skipped > 0 { return "skipped \(summary.skipped)" }
            return before == after ? nil : "changed \(zip(before, after).filter { $0 != $1 }.prefix(2))"
        }
    }

    /// 0.1.4: the provider ends up on the first link that works, and being offline marks nothing.
    @Test func aFullCheckPicksTheFirstLinkThatWorks() async throws {
        let hosts = ["a.test", "b.test", "c.test"]
        try await forAll(12, { random in random.list(1...5) { random in (random.chance(15), Set(hosts.filter { _ in random.chance(50) })) } }) { rounds in
            let world = try await ServerLinkTests.World(links: hosts.joined(separator: "\n"), up: [])
            for (offline, up) in rounds {
                let before = (world.active, world.links.map(\.isDown))
                world.transport.offline = offline
                world.transport.setUp(up)
                world.clock.advance(60)
                _ = await world.failover.recheck(world.id)
                if offline {
                    if world.active != before.0 || world.links.map(\.isDown) != before.1 { return "being offline changed the links" }
                } else {
                    if world.links.map(\.isDown) != hosts.map({ !up.contains($0) }) { return "the marks are wrong for \(up)" }
                    if let first = hosts.first(where: up.contains), world.active != first { return "on \(world.active ?? "none") with \(up) up" }
                    if up.isEmpty, world.active != before.0 { return "moved although nothing answers" }
                }
            }
            return nil
        }
    }
}

@Suite("Properties: the player", .serialized)
@MainActor
struct PlayerPropertyTests {
    enum Command: Sendable { case play(Int), stop, sleepAndWake, wait, fail, networkDrop }

    /// Commands can arrive while the last one is still closing a stream. The last one wins, no
    /// matter how they overlap, and streams never overlap on one connection.
    @Test func theLastCommandWins() async throws {
        try await forAll(120, { $0.list(1...8) { random -> Command in
            switch random.int(0...9) {
            case 0...3: .play(random.int(1...4))
            case 4...6: .stop
            case 7: .fail
            default: .wait
            }
        } }) { commands in
            let world = PlaybackWorld()
            let controller = world.makeController()
            var wanted: Int?, stops: [Task<Void, Never>] = []
            for command in commands {
                switch command {
                case .play(let id): controller.play(TestItems.live("ch\(id)", sources: [TestItems.source(TestItems.a, id)])); wanted = id
                // As the app does when the player closes: without waiting.
                case .stop: stops.append(Task { await controller.stop() }); wanted = nil; await Task.yield()
                case .fail: world.engine(.mpv)?.emitFailure(EngineFailure(.network))
                default: await world.run(seconds: 0.25)
                }
            }
            for stop in stops { await stop.value }
            await world.run(seconds: 20)
            defer { withExtendedLifetime(world) {} }
            let open = world.counter.current, inUse = await world.connections.totalInUse, peak = world.counter.peak
            let item = controller.item?.id, phase = controller.phase
            await controller.stop()
            if peak > 1 { return "\(peak) streams were open at once" }
            if let wanted { return item == "ch\(wanted)" && phase == .playing && open == 1 && inUse == 1 ? nil : "should play ch\(wanted); item \(item ?? "none"), \(phase), \(open) open, \(inUse) in use" }
            return item == nil && phase == .idle && open == 0 && inUse == 0 ? nil : "should be stopped; item \(item ?? "none"), \(phase), \(open) open, \(inUse) in use"
        }
    }

    /// Engines may report the same trouble more than once. What's left over from one try mustn't
    /// count against the next.
    @Test func troubleReportedTwiceCostsOneTry() async throws {
        await forAll(40, { ($0.int(1...5), $0.int(1...6)) }) { reports, seconds in
            let world = PlaybackWorld()
            let controller = world.makeController()
            controller.play(TestItems.live())
            await world.run(seconds: Double(seconds))
            for _ in 0..<reports { world.engine(.mpv)?.emitFailure(EngineFailure(.network)) }
            await world.run(seconds: 20)
            let loads = world.engine(.mpv)?.loads.count ?? 0, phase = controller.phase
            await controller.stop()
            return loads == 2 && phase == .playing ? nil : "opened \(loads) times, now \(phase)"
        }
    }

    /// A film that drops, or the Mac sleeping halfway, goes on from where it was.
    @Test func aFilmGoesOnWhereItWas() async throws {
        await forAll(40, { (start: $0.pick([nil, 600.0]), seek: $0.pick([nil, 2_400.0]), trouble: $0.int(0...2)) }) { start, seek, trouble in
            let world = PlaybackWorld()
            let controller = world.makeController()
            var film = TestItems.movie()
            film.startPosition = start
            controller.play(film)
            await world.run(seconds: 5)
            guard let engine = world.engine(.mpv) else { return "didn't start" }
            if let seek { controller.seek(to: seek) }
            await world.run(seconds: 5)
            let reached = controller.metrics?.position ?? 0
            switch trouble {
            case 0: engine.emitFailure(EngineFailure(.network))
            case 1: engine.flowing = false
            default: world.system.send(.willSleep); await world.run(seconds: 2); world.system.send(.didWake)
            }
            await world.run(seconds: 20)
            let loads = engine.loads
            await controller.stop()
            guard loads.count == 2 else { return "opened \(loads.count) times" }
            let again = loads[1].startPosition ?? 0
            return loads[0].startPosition == start && abs(again - reached) <= 3 ? nil : "was at \(reached) s, went on from \(again) s"
        }
    }

    /// "Too many connections" (multiview, zapping): whatever the players do, no provider's limit is
    /// passed, and nothing is left open at the end.
    @Test func connectionsStayWithinLimitsForEveryPlayer() async throws {
        try await forAll(6, { $0.int(1...1_000_000) }) { seed in
            let world = PlaybackWorld()
            await world.connections.setLimit(2, for: TestItems.a)
            let players = [world.makeController(.main), world.makeController(.preview), world.makeController(.tile(1))]
            var random = SeededGenerator(seed: UInt64(seed)), problem: String?, stops: [Task<Void, Never>] = []
            for _ in 0..<60 {
                let player = random.pick(players), id = random.int(1...5)
                switch random.int(0...6) {
                case 0...2: player.play(TestItems.live("ch\(id)", sources: [TestItems.source(TestItems.a, id), TestItems.source(TestItems.b, id, priority: 1)]), debounce: random.chance(40))
                case 3: stops.append(Task { await player.stop() })
                case 4: world.engine(.mpv, for: player.purpose)?.emitFailure(EngineFailure(.network))
                case 5: world.system.send(.willSleep); world.system.send(.didWake)
                default: world.system.send(.network(available: false)); await world.run(seconds: 0.5); world.system.send(.network(available: true))
                }
                await world.run(seconds: Double(random.int(0...6)) / 2)
                let usage = await world.connections.snapshot()
                if (usage[TestItems.a]?.inUse ?? 0) > 2 || (usage[TestItems.b]?.inUse ?? 0) > 1 { problem = "over the limit" }
            }
            for stop in stops { await stop.value }
            for player in players { await player.stop() }
            await world.settle()
            let inUse = await world.connections.totalInUse
            if world.counter.peak > 3 { return "\(world.counter.peak) streams open with 3 connections" }
            return problem ?? (inUse == 0 && world.counter.current == 0 ? nil : "\(inUse) connections and \(world.counter.current) streams left open")
        }
    }
}
