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
}
