import Foundation
import Testing
@testable import Purge

/// Rows in Cleaning history give one short count under the size (#506). An
/// Apple Intelligence removal's detail used to read "5 model sets released,
/// Apple counted 18.73 GB", which wrapped beside the title and sat out of line
/// with the size above it. The measured figures moved to the detail sheet.
@MainActor
@Suite("Cleaning history summary row")
struct CleanupHistorySummaryRowTests {
    private func removal(sets: [Int64], reclaimed: Int64?) -> CleanupHistoryEntry {
        CleanupHistoryEntry(
            trigger: .manual,
            bytesMovedToTrash: 0,
            bytesReclaimedOnVolume: reclaimed,
            deletedItems: sets.enumerated().map { index, size in
                CleanupHistoryDeletedItemDTO(path: "Model set \(index)", sizeBytes: size)
            },
            kind: .appleIntelligenceModels
        )
    }

    private func clean(reclaimed: Int64?) -> CleanupHistoryEntry {
        CleanupHistoryEntry(
            trigger: .manual,
            bytesMovedToTrash: 30,
            bytesReclaimedOnVolume: reclaimed,
            deletedItems: (0..<3).map {
                CleanupHistoryDeletedItemDTO(path: "/Users/me/Library/Caches/\($0)", sizeBytes: 10, movedToTrash: true)
            }
        )
    }

    @Test func appleIntelligenceRowCountsTheSets() {
        let row = CleanupHistorySummaryRow(entry: removal(sets: [1, 2, 3, 4, 5], reclaimed: 18_810_000_000))

        #expect(row.primaryFigure == formatBytes(18_810_000_000))
        #expect(row.detailText == String(localized: "\(5) model sets"))
    }

    @Test func oneModelSetIsSingular() {
        let row = CleanupHistorySummaryRow(entry: removal(sets: [7], reclaimed: nil))

        #expect(row.primaryFigure == String(localized: "Not measured"))
        #expect(row.detailText == String(localized: "1 model set"))
    }

    @Test func aCleanRowCountsItemsAndLeavesReclaimedOut() {
        let row = CleanupHistorySummaryRow(entry: clean(reclaimed: 1_190_000_000))

        #expect(row.detailText == String(localized: "\(3) items"))
        #expect(!row.detailText.contains(formatBytes(1_190_000_000)))
    }

    @Test func detailSheetShowsWhatAppleCounted() {
        let view = CleanupHistoryDetailView(entry: removal(sets: [5, 10], reclaimed: 18_810_000_000))

        #expect(view.summaryFacts == [.init(label: String(localized: "Apple counted"), value: formatBytes(15))])
    }

    @Test func detailSheetShowsReclaimedOnlyWhenMeasured() {
        let measured = CleanupHistoryDetailView(entry: clean(reclaimed: 1_190_000_000))
        let unmeasured = CleanupHistoryDetailView(entry: clean(reclaimed: nil))

        #expect(measured.summaryFacts == [.init(label: String(localized: "Reclaimed on disk"), value: formatBytes(1_190_000_000))])
        #expect(unmeasured.summaryFacts.isEmpty)
    }
}
