import Foundation
import GRDB
import Testing
@testable import IPTVCore

/// Big channel lists: the filter above the list, and what makes the lists reload.
@Suite("Big channel lists")
struct ChannelListSpeedTests {
    static func item(_ name: String, number: Int? = nil) -> ChannelListItem {
        ChannelListItem(id: name, name: name, number: number, providerID: ProviderID("p"), streamID: 1, sourceProviders: [],
                        isFavorite: false, isHidden: false, hasCatchup: false)
    }

    /// The names the filter must treat as Foundation's `localizedCaseInsensitiveContains` did.
    @Test func theFilterFindsWhatTheOldOneDid() {
        let names = ["ESPN HD", "ESPN 2", "espn news", "Télé Monté Carlo", "TE\u{301}LE\u{301} 2", "ÇA VA", "Österreich 1", "РОССИЯ 1",
                     "قناة الجزيرة", "BEIN SPORTS ᵁᴴᴰ", "日本テレビ", "UK | Sky", "A", "", "aab", "aaab", "+1 ITV", "CNN\u{1F1FA}\u{1F1F8}"]
        let channels = names.enumerated().map { Self.item($1, number: $0) }
        let filter = ChannelNameFilter(channels)
        for query in ["espn", "ESPN", "sPn 2", "télé", "TE\u{301}LE\u{301}", "tele", "ça", "öster", "россия", "الجزيرة", "ᵁᴴᴰ", "日本", "| s", "a", "aab",
                      "+1", "zzz", "3", "03", "17", " hd ", "e", "espn hd and more"] {
            let wanted = query.trimmingCharacters(in: .whitespaces)
            let old = channels.filter { $0.name.localizedCaseInsensitiveContains(wanted) || $0.number.map(String.init) == wanted }
            #expect(filter.matching(query).map(\.name) == old.map(\.name), "\(query)")
        }
        #expect(filter.matching("  ") == channels)
    }

    @Test func normalisedGuideIDsAreTheSameEitherWay() {
        for (id, wanted) in [("espn.us", "espn.us"), ("ESPN.us", "espn.us"), (" espn.us\n", "espn.us"), ("a b", "a b"), ("ÉTÉ.fr", "été.fr"), ("", "")] {
            #expect(EPGKey.normalize(id) == wanted)
        }
    }

    final class Count: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func add() { lock.withLock { value += 1 } }
        var now: Int { lock.withLock { value } }
    }

    /// Watching a channel changes Recently Watched and nothing else.
    @Test func watchingAChannelDoesntReloadTheChannelLists() async throws {
        let database = try AppDatabase.inMemory()
        let provider = try ProviderRepository(database: database).insert(TestData.provider("A"))
        try CatalogRepository(database: database).replaceChannels([Channel(providerID: provider.id, streamID: 1, name: "ESPN")], providerID: provider.id)
        try LogicalChannelStore(database: database).rebuild()
        let catalog = LiveCatalog(database: database), library = LibraryRepository(database: database)
        let lists = Count(), recents = Count()
        let observations = [catalog.observeListChanges { lists.add() }, catalog.observeRecentChanges { recents.add() }]
        defer { observations.forEach { $0.cancel() } }

        try await library.recordPlayed(providerID: provider.id, kind: .channel, itemID: "1")
        #expect(recents.now == 1)
        #expect(lists.now == 0)
        try await library.toggleFavorite(try #require(try await catalog.allChannels().first))
        #expect(lists.now == 1)
        #expect(recents.now == 1)
    }
}
