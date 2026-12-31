import Foundation
import GRDB

/// A programme found by search, with a channel that shows it.
public struct ProgrammeHit: Hashable, Sendable, Identifiable {
    public var id: Int64 { programme.id ?? 0 }
    public var programme: Programme
    public var channel: ChannelListItem?
}

public struct SearchResults: Sendable {
    public var channels: [ChannelListItem] = []
    public var programmes: [ProgrammeHit] = []
    public var movies: [VODItem] = []
    public var series: [VODItem] = []

    public var isEmpty: Bool { channels.isEmpty && programmes.isEmpty && movies.isEmpty && series.isEmpty }
    public var count: Int { channels.count + programmes.count + movies.count + series.count }

    public init() {}

    /// Splits the results by provider, in `providerOrder` (priority order); providers not listed
    /// come last. A channel carried by several providers goes under its preferred source; a
    /// programme under its channel's provider (or the guide's, when it has no channel).
    public func grouped(by providerOrder: [ProviderID]) -> [(provider: ProviderID, results: SearchResults)] {
        var groups: [ProviderID: SearchResults] = [:]
        for channel in channels { groups[channel.providerID, default: SearchResults()].channels.append(channel) }
        for hit in programmes { groups[hit.channel?.providerID ?? hit.programme.providerID, default: SearchResults()].programmes.append(hit) }
        for movie in movies { groups[movie.providerID, default: SearchResults()].movies.append(movie) }
        for show in series { groups[show.providerID, default: SearchResults()].series.append(show) }
        let rank = Dictionary(providerOrder.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        return groups
            .sorted { (rank[$0.key] ?? .max, $0.key.rawValue) < (rank[$1.key] ?? .max, $1.key.rawValue) }
            .map { (provider: $0.key, results: $0.value) }
    }
}

/// Global search over channels, guide programmes, movies and series using the FTS5 indexes.
/// Matches word prefixes ("sky spo" finds "Sky Sports"), ignoring case and accents.
public struct SearchRepository: Sendable {
    private let database: AppDatabase
    private let live: LiveCatalog
    private let vod: VODCatalog

    public init(database: AppDatabase) {
        self.database = database
        live = LiveCatalog(database: database)
        vod = VODCatalog(database: database)
    }

    public func search(_ text: String, limit: Int = 40, now: Date = Date()) async throws -> SearchResults {
        guard let pattern = FTS5Pattern(matchingAllPrefixesIn: text) else { return SearchResults() }
        // Side by side: each has its own index to go through.
        async let channels = channelHits(text, pattern: pattern, limit: limit)
        async let programmes = programmeHits(pattern, limit: limit, now: now)
        async let movies = vodHits(.movie, pattern: pattern, limit: limit)
        async let series = vodHits(.series, pattern: pattern, limit: limit)
        var results = SearchResults()
        results.channels = try await channels
        results.programmes = try await programmes
        results.movies = try await movies
        results.series = try await series
        return results
    }

    /// Channels by their provider's name or the user's own.
    private func channelHits(_ text: String, pattern: FTS5Pattern, limit: Int) async throws -> [ChannelListItem] {
        let channelIDs = try await database.reader.read { db -> [String] in
            let logicalID = "JOIN logicalChannelMember m ON m.providerID = c.providerID AND m.streamID = c.streamID"
            let found = try String.fetchAll(db, sql: """
                SELECT m.logicalChannelID FROM channel c
                JOIN channelFTS ON channelFTS.rowid = c.rowid
                JOIN provider p ON p.id = c.providerID AND p.isEnabled
                \(logicalID)
                WHERE channelFTS MATCH ? AND NOT \(RegionPrefix.channelHiddenSQL("c"))
                ORDER BY bm25(channelFTS), p.priority
                LIMIT ?
                """, arguments: [pattern, limit * 3])
            let escaped = text.trimmingCharacters(in: .whitespaces)
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "%", with: "\\%")
                .replacingOccurrences(of: "_", with: "\\_")
            let renamed = try String.fetchAll(db, sql: """
                SELECT m.logicalChannelID FROM channelOverride c \(logicalID) WHERE c.customName LIKE ? ESCAPE '\\' LIMIT ?
                """, arguments: ["%\(escaped)%", limit])
            return (renamed + found).uniqued()
        }
        let channels = try await live.items(logicalIDs: channelIDs)
        return Array(channelIDs.lazy.compactMap { channels[$0] }.filter { !$0.isHidden }.prefix(limit))
    }

    /// Programmes on now or later, soonest first.
    private func programmeHits(_ pattern: FTS5Pattern, limit: Int, now: Date) async throws -> [ProgrammeHit] {
        let programmes = try await database.reader.read { db in
            try Programme.fetchAll(db, sql: """
                SELECT programme.* FROM programme
                JOIN programmeFTS ON programmeFTS.rowid = programme.id
                JOIN provider p ON p.id = programme.providerID AND p.isEnabled
                WHERE programmeFTS MATCH ? AND programme.stop > ?
                ORDER BY programme.start
                LIMIT ?
                """, arguments: [pattern, now.timeIntervalSince1970, limit * 3])
        }
        let (channelForEPG, hidden) = try await channels(forEPG: programmes.map(\.epgID).uniqued())
        var hits: [ProgrammeHit] = []
        var seenProgrammes = Set<String>()
        for programme in programmes {
            // The same airing often appears in several providers' guides.
            guard seenProgrammes.insert("\(programme.epgID)|\(programme.start.timeIntervalSince1970)").inserted else { continue }
            // Skip programmes whose channels are all in hidden regions.
            if hidden.contains(programme.epgID) { continue }
            hits.append(ProgrammeHit(programme: programme, channel: channelForEPG[programme.epgID]))
            if hits.count >= limit { break }
        }
        return hits
    }

    /// The best visible channel for each guide ID, and the IDs that have channels but none to show
    /// (they're in hidden regions).
    private func channels(forEPG ids: [String]) async throws -> (channels: [String: ChannelListItem], hidden: Set<String>) {
        guard !ids.isEmpty else { return ([:], []) }
        let (best, known) = try await database.reader.read { db -> ([String: String], Set<String>) in
            let marks = databaseQuestionMarks(count: ids.count)
            let rows = try Row.fetchAll(db, sql: """
                SELECT c.epgChannelID, m.logicalChannelID
                FROM channel c JOIN provider p ON p.id = c.providerID AND p.isEnabled
                LEFT JOIN logicalChannelMember m ON m.providerID = c.providerID AND m.streamID = c.streamID
                WHERE c.epgChannelID IN (\(marks)) AND NOT \(RegionPrefix.channelHiddenSQL("c"))
                ORDER BY p.priority, c.rowid
                """, arguments: StatementArguments(ids))
            let best = Dictionary(rows.map { ($0[0] as String, $0[1] as String?) }, uniquingKeysWith: { first, _ in first }).compactMapValues { $0 }
            let known = try String.fetchSet(db, sql: "SELECT DISTINCT epgChannelID FROM channel WHERE epgChannelID IN (\(marks))",
                                            arguments: StatementArguments(ids))
            return (best, known)
        }
        let items = try await live.items(logicalIDs: Array(Set(best.values)))
        let found = best.compactMapValues { items[$0] }
        return (found, known.subtracting(found.keys))
    }

    private func vodHits(_ kind: VODItem.Kind, pattern: FTS5Pattern, limit: Int) async throws -> [VODItem] {
        let table = kind == .movie ? "movie" : "series"
        let idColumn = kind == .movie ? "streamID" : "seriesID"
        let keys = try await database.reader.read { db -> [(ProviderID, Int)] in
            try Row.fetchAll(db, sql: """
                SELECT m.providerID, m.\(idColumn) AS itemID FROM \(table) m
                JOIN \(table)FTS ON \(table)FTS.rowid = m.rowid
                JOIN provider p ON p.id = m.providerID AND p.isEnabled
                WHERE \(table)FTS MATCH ? ORDER BY bm25(\(table)FTS) LIMIT ?
                """, arguments: [pattern, limit]).map { (ProviderID($0["providerID"] as String), $0["itemID"] as Int) }
        }
        // Fetch only the matches, then restore search ranking.
        let found = try await vod.items(kind, keys: keys)
        let byKey = Dictionary(found.map { ("\($0.providerID.rawValue)|\($0.itemID)", $0) }, uniquingKeysWith: { a, _ in a })
        return keys.compactMap { byKey["\($0.0.rawValue)|\($0.1)"] }
    }
}
