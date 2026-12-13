import Foundation
import Testing
@testable import IPTVCore

@Suite("What a refresh changed")
struct RefreshSummaryTests {
    private func report(_ change: (inout SyncReport) -> Void) -> SyncReport {
        var report = SyncReport(providerID: ProviderID("a"))
        change(&report)
        return report
    }

    @Test func listsWhatChanged() {
        let first = report { $0.live = ReplaceStats(inserted: 1, updated: 9, renamed: 8); $0.movies = ReplaceStats(inserted: 2) }
        let second = report { $0.live = ReplaceStats(updated: 4, deleted: 3, renamed: 4) }
        #expect(RefreshSummary([first, second]) == RefreshSummary(
            text: "12 channel names changed, 1 channel added, 3 channels removed, 2 movies added", failed: false))
    }

    @Test func saysSoWhenNothingChanged() {
        let same = report { $0.live = ReplaceStats(unchanged: 50); $0.movies = ReplaceStats(unchanged: 5) }
        #expect(RefreshSummary([same]) == RefreshSummary(text: "Channels were already up to date", failed: false))
    }

    @Test func aMissingGuideIsNotAFailure() {
        let noGuide = report { $0.live = ReplaceStats(unchanged: 5); $0.partErrors = [.guide: "not found"] }
        #expect(!RefreshSummary([noGuide]).failed)
        let noMovies = report { $0.live = ReplaceStats(unchanged: 5); $0.partErrors = [.movies: "timed out"] }
        #expect(RefreshSummary([noMovies]) == RefreshSummary(
            text: "Channels were already up to date, not everything loaded", failed: true))
        let refused = report { $0.error = "refused" }
        #expect(RefreshSummary([refused]) == RefreshSummary(text: "Nothing was updated", failed: true))
    }
}
