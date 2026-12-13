import Foundation

/// What one or more refreshes changed, in a few words: "12 channel names changed, 3 channels added,
/// guide updated".
public struct RefreshSummary: Equatable, Sendable {
    public var text: String
    /// Something that matters didn't load (a missing guide alone doesn't count).
    public var failed: Bool

    init(text: String, failed: Bool) {
        self.text = text
        self.failed = failed
    }

    public init(_ reports: [SyncReport]) {
        let live = reports.compactMap(\.live), movies = reports.compactMap(\.movies), series = reports.compactMap(\.series)
        func total(_ stats: [ReplaceStats], _ count: KeyPath<ReplaceStats, Int>) -> Int {
            stats.reduce(0) { $0 + $1[keyPath: count] }
        }
        var changes: [String] = []
        func add(_ count: Int, _ one: String, _ many: String) {
            if count > 0 { changes.append("\(count.formatted(.number)) \(count == 1 ? one : many)") }
        }
        add(total(live, \.renamed), "channel name changed", "channel names changed")
        add(total(live, \.inserted), "channel added", "channels added")
        add(total(live, \.deleted), "channel removed", "channels removed")
        add(total(movies, \.inserted), "movie added", "movies added")
        add(total(series, \.inserted), "series added", "series added")
        // Said outright, or a refresh that found nothing new looks like one that did nothing.
        if changes.isEmpty, !live.isEmpty { changes.append("channels were already up to date") }
        if reports.contains(where: { $0.guide != nil }) { changes.append("guide updated") }

        let notes: Set<SyncStep> = [.guide, .guideLinks]
        failed = reports.contains { $0.error != nil || !Set($0.partErrors.keys).isSubset(of: notes) }
        if failed {
            let nothing = reports.allSatisfy { $0.error != nil }
            changes.append(nothing ? "nothing was updated" : "not everything loaded")
        }
        let joined = changes.isEmpty ? "nothing to update" : changes.joined(separator: ", ")
        text = joined.prefix(1).uppercased() + joined.dropFirst()
    }
}
