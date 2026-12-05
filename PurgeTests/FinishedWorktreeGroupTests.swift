import Testing
@testable import Purge

@Suite("The finished worktrees card's checkbox")
struct FinishedWorktreeGroupTests {
    private func member(_ id: String, _ selected: Bool) -> FinishedWorktreeGroup.Member {
        .init(id: id, bytes: 10, isSelected: selected)
    }

    @Test func emptyMakesNoCard() {
        #expect(FinishedWorktreeGroup(members: []) == nil)
    }

    @Test func ticksTheRestThenClearsAll() throws {
        let mixed = try #require(FinishedWorktreeGroup(members: [member("a", true), member("b", false)]))
        #expect(mixed.state == .mixed)
        #expect(mixed.toggled() == .init(select: ["b"]))
        #expect(mixed.bytes == 20)

        let all = try #require(FinishedWorktreeGroup(members: [member("a", true), member("b", true)]))
        #expect(all.state == .all)
        #expect(all.toggled() == .init(deselect: ["a", "b"]))

        let none = try #require(FinishedWorktreeGroup(members: [member("a", false)]))
        #expect(none.state == .none)
        #expect(none.toggled() == .init(select: ["a"]))
    }

    /// #530: each pull request state's checkbox ticks or clears only its own.
    @Test func eachStateTicksAndClearsOnlyItsOwn() throws {
        let group = try #require(FinishedWorktreeGroup(members: [
            .init(id: "m1", bytes: 1, isSelected: false, state: .merged),
            .init(id: "m2", bytes: 1, isSelected: true, state: .merged),
            .init(id: "c1", bytes: 1, isSelected: true, state: .closed),
            .init(id: "o1", bytes: 1, isSelected: false, state: .open),
        ]))
        #expect(group.presentStates == [.merged, .closed, .open])
        #expect(group.count(of: .merged) == 2)
        #expect(group.count(of: .noPullRequest) == 0)
        #expect(group.bytes(of: .merged) == 2)
        #expect(group.bytes(of: .noPullRequest) == 0)
        #expect(group.selectionState(of: .merged) == .mixed)
        #expect(group.toggled(.merged) == .init(select: ["m1"]))
        #expect(group.selectionState(of: .closed) == .all)
        #expect(group.toggled(.closed) == .init(deselect: ["c1"]))
        #expect(group.toggled(.open) == .init(select: ["o1"]))
        #expect(group.toggled(.noPullRequest) == .init())
    }

    /// #534: the card shows with only kept worktrees, and offered ones win.
    @Test func keptOnlyCardShowsWhenNothingIsOffered() {
        #expect(GitWorktreeCard.choose(liveCount: 0, savedCount: 0, keptCount: 0) == nil)
        #expect(GitWorktreeCard.choose(liveCount: 0, savedCount: 0, keptCount: 3) == .keptOnly)
        #expect(GitWorktreeCard.choose(liveCount: 0, savedCount: 2, keptCount: 3) == .saved)
        #expect(GitWorktreeCard.choose(liveCount: 1, savedCount: 2, keptCount: 3) == .live)
        #expect(GitWorktreeCard.choose(liveCount: 1, savedCount: 0, keptCount: 0) == .live)
    }
}
