import Foundation

/// How Dev Tools shows the git worktree rows (#483, #530): one card that opens
/// in place, with a checkbox for the card, one for each pull request state's
/// group, and one for each worktree. Display only: every worktree stays its
/// own Dev Tools row, picked and cleaned like any other, so nothing here
/// reaches a deletion gate.
struct FinishedWorktreeGroup: Equatable {
    struct Member: Equatable {
        /// The Dev Tools row's id.
        let id: String
        let bytes: Int64
        let isSelected: Bool
        var state: FinishedWorktreeScanPolicy.PullRequestState = .merged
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

    var state: SelectAllTriState { Self.state(of: members) }

    /// The card's checkbox: ticks every worktree, or clears them all once all
    /// are ticked.
    func toggled() -> Change { Self.toggled(members) }

    /// How many worktrees are in `state`.
    func count(of state: FinishedWorktreeScanPolicy.PullRequestState) -> Int {
        members.count(where: { $0.state == state })
    }

    /// The size of the worktrees in `state`.
    func bytes(of state: FinishedWorktreeScanPolicy.PullRequestState) -> Int64 {
        members.filter { $0.state == state }.reduce(0) { $0 + $1.bytes }
    }

    /// The states that have a worktree, in the order the card shows them.
    var presentStates: [FinishedWorktreeScanPolicy.PullRequestState] {
        FinishedWorktreeScanPolicy.PullRequestState.allCases.filter { count(of: $0) > 0 }
    }

    func selectionState(of state: FinishedWorktreeScanPolicy.PullRequestState) -> SelectAllTriState {
        Self.state(of: members.filter { $0.state == state })
    }

    /// A state's select control: ticks every worktree in it, or clears them
    /// all once all are ticked. Others are left as they are.
    func toggled(_ state: FinishedWorktreeScanPolicy.PullRequestState) -> Change {
        Self.toggled(members.filter { $0.state == state })
    }

    private static func state(of members: [Member]) -> SelectAllTriState {
        let selected = members.count(where: \.isSelected)
        if selected == 0 { return .none }
        return selected == members.count ? .all : .mixed
    }

    private static func toggled(_ members: [Member]) -> Change {
        guard !members.isEmpty else { return Change() }
        if members.allSatisfy(\.isSelected) {
            return Change(deselect: members.map(\.id))
        }
        return Change(select: members.filter { !$0.isSelected }.map(\.id))
    }
}

/// Which Git Worktrees card Dev Tools draws (#534). The live card once the
/// scan has offered a worktree, the last scan's until then, and the kept-only
/// card when nothing is offered but some worktrees stay. That one has a lock
/// for its checkbox and no size, and always sorts last. Its rows are display
/// only: none is a scan row, so nothing in it reaches a deletion gate.
enum GitWorktreeCard: Equatable {
    case live
    case saved
    case keptOnly

    /// Nil when there is nothing to show.
    static func choose(liveCount: Int, savedCount: Int, keptCount: Int) -> GitWorktreeCard? {
        if liveCount > 0 { return .live }
        if savedCount > 0 { return .saved }
        if keptCount > 0 { return .keptOnly }
        return nil
    }
}
