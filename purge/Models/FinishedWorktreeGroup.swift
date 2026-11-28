import Foundation

/// How Dev Tools shows the finished worktree rows (#483): one card that opens
/// in place, with a checkbox for the card and one for each worktree. Display
/// only: every worktree stays its own Dev Tools row, picked and cleaned like
/// any other, so nothing here reaches a deletion gate.
struct FinishedWorktreeGroup: Equatable {
    struct Member: Equatable {
        /// The Dev Tools row's id.
        let id: String
        let bytes: Int64
        let isSelected: Bool
    }

    /// What a click ticks and clears, by row id.
    struct Change: Equatable {
        var select: [String] = []
        var deselect: [String] = []
    }

    /// In the list's order.
    let members: [Member]

    /// Nil when there is nothing to show.
    init?(members: [Member]) {
        guard !members.isEmpty else { return nil }
        self.members = members
    }

    var bytes: Int64 { members.reduce(0) { $0 + $1.bytes } }

    var state: SelectAllTriState {
        let selected = members.count(where: \.isSelected)
        if selected == 0 { return .none }
        return selected == members.count ? .all : .mixed
    }

    /// The card's checkbox: ticks every worktree, or clears them all once all
    /// are ticked.
    func toggled() -> Change {
        if members.allSatisfy(\.isSelected) {
            return Change(deselect: members.map(\.id))
        }
        return Change(select: members.filter { !$0.isSelected }.map(\.id))
    }
}
