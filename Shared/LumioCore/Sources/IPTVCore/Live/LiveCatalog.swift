import Foundation
import GRDB

/// Which providers a view shows: all of them merged (default) or just one.
public enum ProviderFilter: Hashable, Sendable {
    case all
    case only(ProviderID)
}

/// Where to find guide data for a channel: an EPG id, and the providers whose guides to try, in order.
public struct EPGRef: Hashable, Sendable {
    public var epgID: String
    public var providers: [ProviderID]

    public init(epgID: String, providers: [ProviderID]) {
        self.epgID = EPGKey.normalize(epgID)
        self.providers = providers
    }
}

/// A group in the channel browser.
public struct ChannelGroup: Hashable, Sendable, Identifiable {
    public enum Kind: String, Sendable { case favorites, recents, all, custom, category }

    public var id: String
    public var name: String
    public var kind: Kind
    public var isHidden: Bool
    /// Underlying provider categories (empty for synthetic groups).
    public var categories: [CategoryKey]

    public struct CategoryKey: Hashable, Sendable {
        public var providerID: ProviderID
        public var categoryID: String

        public init(providerID: ProviderID, categoryID: String) {
            self.providerID = providerID
            self.categoryID = categoryID
        }
    }

    public init(id: String, name: String, kind: Kind, isHidden: Bool = false, categories: [CategoryKey] = []) {
        self.id = id
        self.name = name
        self.kind = kind
        self.isHidden = isHidden
        self.categories = categories
    }
}

/// One row in a channel list: a logical channel, shown via its preferred source.
public struct ChannelListItem: Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var logoURL: URL?
    public var number: Int?
    public var providerID: ProviderID
    public var streamID: Int
    /// Providers that carry this channel, in priority order.
    public var sourceProviders: [ProviderID]
    public var epg: EPGRef?
    public var isFavorite: Bool
    public var isHidden: Bool
    public var hasCatchup: Bool
}

/// Read model for the Live TV browser and the guide: merged groups and channels across providers,
/// with the user's hidden / renamed / reordered customisations applied.
public struct LiveCatalog: Sendable {
    private let database: AppDatabase

    public init(database: AppDatabase) {
        self.database = database
    }

    // MARK: Changes

    /// Tables whose changes can change the Live TV lists: sync, edits, matching, favorites, custom
    /// groups and hidden regions (a setting). Not `recentItem`: every channel watched writes there,
    /// and reloading a big provider's whole list for that is wasted work (see `observeRecentChanges`).
    static let listTables = [
        "channel", "category", "channelOverride", "categoryOverride", "favorite",
        "customGroup", "customGroupMember", "logicalChannelMember", "provider", "logicalEPGOverride",
        "epgMappingOverride", "setting",
    ]

    /// Calls `onChange` (on a database thread) after every change that can change the Live TV lists,
    /// other than Recently Watched. Keep the returned value for as long as the calls are wanted.
    public func observeListChanges(_ onChange: @escaping @Sendable () -> Void) -> AnyDatabaseCancellable {
        observe(Self.listTables, onChange)
    }

    /// Calls `onChange` (on a database thread) when Recently Watched changes: something was watched
    /// or removed. Only that list needs reloading.
    public func observeRecentChanges(_ onChange: @escaping @Sendable () -> Void) -> AnyDatabaseCancellable {
        observe(["recentItem"], onChange)
    }

    private func observe(_ tables: [String], _ onChange: @escaping @Sendable () -> Void) -> AnyDatabaseCancellable {
        DatabaseRegionObservation(tracking: tables.map { Table($0) })
            .start(in: database.writer, onError: { error in
                Log.app.error("Live TV observation failed: \(String(describing: error), privacy: .public)")
            }, onChange: { _ in onChange() })
    }

    /// Calls `onChange` after every guide import (now/next may have changed).
    public func observeGuideChanges(_ onChange: @escaping @Sendable () -> Void) -> AnyDatabaseCancellable {
        DatabaseRegionObservation(tracking: Table("programme"))
            .start(in: database.writer, onError: { _ in }, onChange: { _ in onChange() })
    }

    // MARK: Groups

    public func groups(filter: ProviderFilter = .all, includeHidden: Bool = false) async throws -> [ChannelGroup] {
        try await database.reader.read { db in try Self.groups(db, filter: filter, includeHidden: includeHidden) }
    }

    static func groups(_ db: Database, filter: ProviderFilter, includeHidden: Bool) throws -> [ChannelGroup] {
        var result: [ChannelGroup] = [
            ChannelGroup(id: "favorites", name: "Favorites", kind: .favorites, isHidden: false, categories: []),
            ChannelGroup(id: "recents", name: "Recently Watched", kind: .recents, isHidden: false, categories: []),
            ChannelGroup(id: "all", name: "All Channels", kind: .all, isHidden: false, categories: []),
        ]
        for group in try CustomGroup.order(Column("sortIndex"), Column("name")).fetchAll(db) {
            result.append(ChannelGroup(id: "custom:\(group.id)", name: group.name, kind: .custom, isHidden: false, categories: []))
        }

        let rows = try Row.fetchAll(db, sql: """
            SELECT c.providerID, c.categoryID, c.name, c.sortIndex, p.priority,
                   o.isHidden AS hidden, o.customName AS customName, o.sortIndex AS userSort
            FROM category c
            JOIN provider p ON p.id = c.providerID AND p.isEnabled
            LEFT JOIN categoryOverride o ON o.providerID = c.providerID AND o.kind = c.kind AND o.categoryID = c.categoryID
            WHERE c.kind = 'live' AND NOT \(RegionPrefix.hiddenSQL("c")) \(filter.sqlCondition(column: "c.providerID"))
            ORDER BY COALESCE(o.sortIndex, 1000000), p.priority, c.sortIndex
            """, arguments: filter.sqlArguments)

        // In the merged view, categories with the same (display) name from different providers are one group.
        var order: [String] = []
        var merged: [String: ChannelGroup] = [:]
        for row in rows {
            let providerID = ProviderID(row["providerID"])
            let categoryID: String = row["categoryID"]
            let name: String = row["customName"] ?? row["name"]
            let hidden = (row["hidden"] as Bool?) ?? false
            let key: String
            switch filter {
            case .all: key = "cat:" + name.lowercased().trimmingCharacters(in: .whitespaces)
            case .only: key = "cat:\(providerID.rawValue):\(categoryID)"
            }
            let category = ChannelGroup.CategoryKey(providerID: providerID, categoryID: categoryID)
            if var existing = merged[key] {
                existing.categories.append(category)
                existing.isHidden = existing.isHidden && hidden
                merged[key] = existing
            } else {
                merged[key] = ChannelGroup(id: key, name: name, kind: .category, isHidden: hidden, categories: [category])
                order.append(key)
            }
        }
        for key in order {
            guard let group = merged[key], includeHidden || !group.isHidden else { continue }
            result.append(group)
        }
        return result
    }

    // MARK: Channels

    public func channels(in group: ChannelGroup, filter: ProviderFilter = .all,
                         includeHidden: Bool = false) async throws -> [ChannelListItem] {
        try await database.reader.read { db in
            try Self.channels(db, group: group, filter: filter, includeHidden: includeHidden)
        }
    }

    /// Every visible channel (for the guide's "All channels" and global zapping).
    public func allChannels(filter: ProviderFilter = .all) async throws -> [ChannelListItem] {
        let all = ChannelGroup(id: "all", name: "All", kind: .all, isHidden: false, categories: [])
        return try await channels(in: all, filter: filter)
    }

    public func item(logicalID: String) async throws -> ChannelListItem? {
        try await items(logicalIDs: [logicalID])[logicalID]
    }

    /// Those merged channels, by ID, hidden ones included.
    func items(logicalIDs: [String]) async throws -> [String: ChannelListItem] {
        guard !logicalIDs.isEmpty else { return [:] }
        return try await database.reader.read { db in
            let rows = try Self.channelRows(db, where: "m.logicalChannelID IN (\(databaseQuestionMarks(count: logicalIDs.count)))",
                                            arguments: StatementArguments(logicalIDs), filter: .all)
            let items = Self.collapse(rows, context: try Context(db, filter: .all), includeHidden: true)
            return Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        }
    }

    static func channels(_ db: Database, group: ChannelGroup, filter: ProviderFilter,
                         includeHidden: Bool) throws -> [ChannelListItem] {
        let context = try Context(db, filter: filter)
        var rows: [ChannelRow]
        switch group.kind {
        case .all:
            rows = try channelRows(db, where: "1", arguments: [], filter: filter)
            // Hidden categories hide their channels from "All" too; hidden regions always do.
            let regionHidden = try regionHiddenCategoryKeys(db)
            let hiddenCategories = includeHidden ? regionHidden : try hiddenCategoryKeys(db).union(regionHidden)
            if !hiddenCategories.isEmpty {
                rows.removeAll { hiddenCategories.contains("\($0.providerID.rawValue)|\($0.categoryID ?? "")") }
            }
        case .category:
            guard !group.categories.isEmpty else { return [] }
            let clauses = group.categories.map { _ in "(c.providerID = ? AND c.categoryID = ?)" }.joined(separator: " OR ")
            let args = group.categories.flatMap { [$0.providerID.rawValue, $0.categoryID] as [DatabaseValueConvertible] }
            rows = try channelRows(db, where: "(\(clauses))", arguments: StatementArguments(args), filter: filter)
        case .favorites:
            rows = try channelRows(db, where: """
                EXISTS (SELECT 1 FROM favorite f WHERE f.itemKind = 'channel' AND f.providerID = c.providerID
                        AND f.itemID = CAST(c.streamID AS TEXT))
                """, arguments: [], filter: filter)
            let favoriteOrder = try favoriteOrder(db)
            rows.sort { (favoriteOrder[$0.logicalID] ?? .max) < (favoriteOrder[$1.logicalID] ?? .max) }
            return collapse(rows, context: context, includeHidden: true, keepOrder: true)
        case .recents:
            rows = try channelRows(db, where: """
                EXISTS (SELECT 1 FROM recentItem r WHERE r.itemKind = 'channel' AND r.providerID = c.providerID
                        AND r.itemID = CAST(c.streamID AS TEXT))
                """, arguments: [], filter: filter)
            let recent = try recentOrder(db)
            rows.sort { (recent[$0.logicalID] ?? .max) < (recent[$1.logicalID] ?? .max) }
            return Array(collapse(rows, context: context, includeHidden: true, keepOrder: true).prefix(50))
        case .custom:
            let groupID = String(group.id.dropFirst("custom:".count))
            rows = try channelRows(db, where: """
                EXISTS (SELECT 1 FROM customGroupMember g WHERE g.groupID = ? AND g.providerID = c.providerID
                        AND g.streamID = c.streamID)
                """, arguments: [groupID], filter: filter)
            let memberOrder = try customOrder(db, groupID: groupID)
            rows.sort { (memberOrder[$0.logicalID] ?? .max) < (memberOrder[$1.logicalID] ?? .max) }
            return collapse(rows, context: context, includeHidden: true, keepOrder: true)
        }
        return collapse(rows, context: context, includeHidden: includeHidden)
    }

    // MARK: Building rows

    /// What a list needs of one provider's channel. "All Channels" reads one for every channel, so
    /// it holds only that, and is filled from the columns directly: decoding a whole `Channel` record
    /// for each took most of the time with 55,000 channels.
    struct ChannelRow {
        var providerID: ProviderID
        var streamID: Int
        var number: Int?
        var name: String
        var logoURL: URL?
        var epgChannelID: String?
        var categoryID: String?
        var hasCatchup: Bool
        var logicalID: String
        var priority: Int
        var isHidden: Bool
        var customName: String?
        /// The merged channel's name and logo (the logo only when this channel has none).
        var logicalName: String?
        var logicalLogo: URL?

        /// In the order of `channelRows`' SELECT.
        init(_ row: Row) {
            providerID = ProviderID(row[0] as String)
            streamID = row[1]
            number = row[2]
            name = row[3]
            logoURL = (row[4] as String?).flatMap(URL.init(string:))
            epgChannelID = row[5]
            categoryID = row[6]
            hasCatchup = row[7]
            logicalID = row[8]
            priority = row[9]
            isHidden = row[10] ?? false
            customName = row[11]
            logicalName = row[12]
            logicalLogo = logoURL == nil ? (row[13] as String?).flatMap(URL.init(string:)) : nil
        }
    }

    /// Per-query lookups shared by all rows.
    struct Context {
        var favorites: Set<String>
        var mappings: [String: EPGMappingOverride]
        var logicalEPG: [String: LogicalEPGOverride]

        init(_ db: Database, filter: ProviderFilter) throws {
            favorites = Set(try Row.fetchAll(db, sql: "SELECT providerID, itemID FROM favorite WHERE itemKind = 'channel'")
                .map { "\($0["providerID"] as String)|\($0["itemID"] as String)" })
            mappings = Dictionary(try EPGMappingOverride.fetchAll(db).map { ("\($0.providerID.rawValue)|\($0.streamID)", $0) },
                                  uniquingKeysWith: { a, _ in a })
            logicalEPG = Dictionary(try LogicalEPGOverride.fetchAll(db).map { ($0.logicalChannelID, $0) }, uniquingKeysWith: { a, _ in a })
        }
    }

    static func channelRows(_ db: Database, where condition: String, arguments: StatementArguments,
                            filter: ProviderFilter) throws -> [ChannelRow] {
        let sql = """
            SELECT c.providerID, c.streamID, c.number, c.name, c.logoURL, c.epgChannelID, c.categoryID, c.tvArchive,
                   COALESCE(m.logicalChannelID, 'solo:' || c.providerID || ':' || c.streamID), p.priority,
                   o.isHidden, o.customName, lc.name, lc.logoURL
            FROM channel c
            JOIN provider p ON p.id = c.providerID AND p.isEnabled
            LEFT JOIN logicalChannelMember m ON m.providerID = c.providerID AND m.streamID = c.streamID
            LEFT JOIN logicalChannel lc ON lc.id = m.logicalChannelID
            LEFT JOIN channelOverride o ON o.providerID = c.providerID AND o.streamID = c.streamID
            WHERE \(condition) \(filter.sqlCondition(column: "c.providerID"))
            ORDER BY COALESCE(o.sortIndex, 1000000000), p.priority, c.sortIndex
            """
        var allArguments = arguments
        allArguments += filter.sqlArguments
        var rows: [ChannelRow] = []
        let cursor = try Row.fetchCursor(db, sql: sql, arguments: allArguments)
        while let row = try cursor.next() { rows.append(ChannelRow(row)) }
        return rows
    }

    /// One row per logical channel, keeping the first (best-ordered) source as the primary.
    static func collapse(_ rows: [ChannelRow], context: Context, includeHidden: Bool, keepOrder: Bool = true) -> [ChannelListItem] {
        var grouped: [[ChannelRow]] = []
        var position: [String: Int] = [:]
        grouped.reserveCapacity(rows.count)
        position.reserveCapacity(rows.count)
        for row in rows {
            if let index = position[row.logicalID] {
                grouped[index].append(row)
            } else {
                position[row.logicalID] = grouped.count
                grouped.append([row])
            }
        }
        func key(_ row: ChannelRow) -> String { "\(row.providerID.rawValue)|\(row.streamID)" }

        var items: [ChannelListItem] = []
        items.reserveCapacity(grouped.count)
        for members in grouped {
            let primary = members[0]
            if primary.isHidden && !includeHidden { continue }
            let id = primary.logicalID
            let byPriority = members.count == 1 ? members : members.sorted { $0.priority < $1.priority }
            let providers = byPriority.map(\.providerID)
            let name = primary.customName ?? members.lazy.compactMap(\.logicalName).first ?? ChannelMatcher.displayName(primary.name)

            var epg: EPGRef?
            if let override = context.logicalEPG[id] {
                epg = EPGRef(epgID: override.epgID, providers: [override.epgProviderID])
            } else if !context.mappings.isEmpty, let mapping = members.lazy.compactMap({ context.mappings[key($0)] }).first {
                epg = EPGRef(epgID: mapping.epgID, providers: [mapping.epgProviderID])
            } else if let epgID = byPriority.lazy.compactMap(\.epgChannelID).first {
                epg = EPGRef(epgID: epgID, providers: providers)
            }

            items.append(ChannelListItem(
                id: id, name: name,
                logoURL: primary.logoURL ?? primary.logicalLogo ?? members.lazy.compactMap(\.logoURL).first,
                number: primary.number, providerID: primary.providerID, streamID: primary.streamID,
                sourceProviders: providers.count == 1 ? providers : providers.uniqued(),
                epg: epg,
                isFavorite: !context.favorites.isEmpty && members.contains { context.favorites.contains(key($0)) },
                isHidden: primary.isHidden,
                hasCatchup: members.contains(where: \.hasCatchup)))
        }
        return items
    }

    private static func hiddenCategoryKeys(_ db: Database) throws -> Set<String> {
        Set(try Row.fetchAll(db, sql: "SELECT providerID, categoryID FROM categoryOverride WHERE kind = 'live' AND isHidden")
            .map { "\($0["providerID"] as String)|\($0["categoryID"] as String)" })
    }

    private static func regionHiddenCategoryKeys(_ db: Database) throws -> Set<String> {
        Set(try Row.fetchAll(db, sql: "SELECT providerID, categoryID FROM category c WHERE kind = 'live' AND \(RegionPrefix.hiddenSQL("c"))")
            .map { "\($0["providerID"] as String)|\($0["categoryID"] as String)" })
    }

    private static func favoriteOrder(_ db: Database) throws -> [String: Int] {
        try logicalOrder(db, sql: """
            SELECT COALESCE(m.logicalChannelID, 'solo:' || f.providerID || ':' || f.itemID) AS lid
            FROM favorite f LEFT JOIN logicalChannelMember m ON m.providerID = f.providerID AND CAST(m.streamID AS TEXT) = f.itemID
            WHERE f.itemKind = 'channel' ORDER BY f.sortIndex, f.addedAt
            """, arguments: [])
    }

    private static func recentOrder(_ db: Database) throws -> [String: Int] {
        try logicalOrder(db, sql: """
            SELECT COALESCE(m.logicalChannelID, 'solo:' || r.providerID || ':' || r.itemID) AS lid
            FROM recentItem r LEFT JOIN logicalChannelMember m ON m.providerID = r.providerID AND CAST(m.streamID AS TEXT) = r.itemID
            WHERE r.itemKind = 'channel' ORDER BY r.lastPlayedAt DESC
            """, arguments: [])
    }

    private static func customOrder(_ db: Database, groupID: String) throws -> [String: Int] {
        try logicalOrder(db, sql: """
            SELECT COALESCE(m.logicalChannelID, 'solo:' || g.providerID || ':' || g.streamID) AS lid
            FROM customGroupMember g LEFT JOIN logicalChannelMember m ON m.providerID = g.providerID AND m.streamID = g.streamID
            WHERE g.groupID = ? ORDER BY g.sortIndex
            """, arguments: [groupID])
    }

    private static func logicalOrder(_ db: Database, sql: String, arguments: StatementArguments) throws -> [String: Int] {
        var order: [String: Int] = [:]
        for (index, id) in try String.fetchAll(db, sql: sql, arguments: arguments).enumerated() where order[id] == nil {
            order[id] = index
        }
        return order
    }
}

extension ProviderFilter {
    func sqlCondition(column: String) -> String {
        switch self {
        case .all: ""
        case .only: "AND \(column) = ?"
        }
    }

    var sqlArguments: StatementArguments {
        switch self {
        case .all: []
        case .only(let id): [id.rawValue]
        }
    }
}

extension Array where Element: Hashable {
    func uniqued() -> [Element] {
        var seen = Set<Element>()
        return filter { seen.insert($0).inserted }
    }
}
