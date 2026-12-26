import Combine
import Foundation
import Testing
@testable import Purge

/// #530 with a slow network: the Dev Tools scan sends the git worktree rows
/// and ends without GitHub, and the answers land on the rows afterwards.
@Suite("Pull requests land on the git worktree rows after the scan")
@MainActor
struct PullRequestFillInTests {
    private typealias Policy = FinishedWorktreeScanPolicy

    /// A question to GitHub that stays open until the test answers it.
    private final class HeldQuestion {
        private(set) var isAsked = false
        private var waiter: CheckedContinuation<[String: Policy.Facts], Never>?

        var event: DeveloperScanEvent {
            .pullRequestsAwaited { await self.ask() }
        }

        private func ask() async -> [String: Policy.Facts] {
            await withCheckedContinuation {
                waiter = $0
                isAsked = true
            }
        }

        func answer(_ facts: [String: Policy.Facts]) {
            waiter?.resume(returning: facts)
            waiter = nil
        }
    }

    /// A worktree row in a folder name of its own that the allowlist takes by
    /// its text. Nothing is there, and nothing here reads it.
    private struct Row {
        let path = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
            + "/Library/Caches/purge-tests-worktree-\(UUID().uuidString)"

        func facts(_ pullRequest: GitHubPullRequests.PullRequest? = nil, known: Bool = false) -> Policy.Facts {
            .init(name: "wt", branch: "feature", defaultBranch: "main", work: .notMerged, pullRequest: pullRequest, pullRequestsKnown: known)
        }

        var tool: DevTool {
            Policy.record(facts(), ofWorktree: path)
            return DevTool(
                definitionKey: Policy.labelPrefix + path,
                toolName: Policy.labelPrefix + path,
                paths: [URL(fileURLWithPath: path)],
                sizeBytes: 0,
                isDetected: true,
                safetyInfo: Policy.safetyInfo(forWorktree: path)
            )
        }

        var state: Policy.PullRequestState? { Policy.facts(ofWorktree: path).map(Policy.state(of:)) }

        static func sized(_ tool: DevTool, _ bytes: Int64 = 1_000) -> DeveloperScanEvent {
            .devToolSizeResolved(
                id: tool.id, pathSizeBytesByPath: [tool.standardizedPaths[0]: bytes], sizeBytes: bytes, lastModified: .distantPast
            )
        }
    }

    private func makeStore(_ fake: FakeScans) -> PurgeStore {
        fake.hasAccess = true
        fake.defaults.set(true, forKey: GitHubPullRequests.userDefaultsKey)
        return fake.makeStore()
    }

    @Test func theScanEndsFirstAndTheCardMovesOnce() async throws {
        let fake = FakeScans()
        defer { fake.cleanUp() }
        let store = makeStore(fake)
        let rows = (0..<30).map { _ in Row() }
        let tools = rows.map(\.tool)
        let question = HeldQuestion()
        try #require(DeletionSafetyPolicy.isOfferedForCleanup(tools[0].paths[0]))
        fake.developerEvents = tools.map(DeveloperScanEvent.devToolFound) + [question.event] + tools.map { Row.sized($0) }

        // Not awaited, so a scan that waits for GitHub fails here rather than
        // hanging the run.
        let scan = Task { await store.scanDeveloper() }
        #expect(await eventually { store.scanPhase == .completed && question.isAsked })
        #expect(store.devTools.count == 30)
        #expect(rows.allSatisfy { $0.state == .notMerged })
        // The fourth's pull request turns out closed.
        let ticked = tools[3].id
        store.setDevToolSelected(id: ticked, isSelected: true, byHand: true)

        var publishes = 0
        let watch = store.$devTools.dropFirst().sink { _ in publishes += 1 }
        defer { watch.cancel() }
        question.answer(Dictionary(uniqueKeysWithValues: rows.enumerated().map { index, row in
            (row.path, row.facts(.init(number: index + 1, state: index.isMultiple(of: 2) ? .open : .closed), known: true))
        }))
        await store.pullRequestTask?.value
        await scan.value

        // One publish for all thirty answers, whatever order they came in.
        #expect(publishes == 1)
        #expect(DevToolsView.groupedByState(store.devTools).map(\.state) == [.closed, .open])
        #expect(store.devTools.map(\.id).sorted() == tools.map(\.id).sorted())
        #expect(store.scanSelection.devToolIDs == [ticked])
        let fourth = try #require(store.devTools.first { $0.id == ticked })
        #expect(fourth.safetyInfo.explanation.contains("pull request #4 closed"))
        #expect(fourth.safetyInfo.level == .medium)
        #expect(fourth.sizeBytes == 1_000)
    }

    /// Git alone says what a worktree holds and whether it may go. An answer
    /// that disagrees about that changes the pull request and nothing else.
    @Test func anAnswerChangesOnlyThePullRequest() async throws {
        let fake = FakeScans()
        defer { fake.cleanUp() }
        let store = makeStore(fake)
        let row = Row()
        let tool = row.tool
        let question = HeldQuestion()
        fake.developerEvents = [.devToolFound(tool), question.event, Row.sized(tool)]
        await store.scanDeveloper()
        #expect(await eventually { question.isAsked && store.devTools.count == 1 })
        let before = try #require(store.devTools.first)

        question.answer([
            row.path: .init(
                name: "other", branch: "other", defaultBranch: "other", work: .merged(.contained),
                pullRequest: .init(number: 4, state: .merged), pullRequestsKnown: true
            ),
            // One the scan never offered gets no row.
            row.path + "-never-offered": row.facts(.init(number: 5, state: .merged), known: true),
        ])
        await store.pullRequestTask?.value

        #expect(Policy.facts(ofWorktree: row.path) == row.facts(.init(number: 4, state: .merged), known: true))
        #expect(Policy.facts(ofWorktree: row.path + "-never-offered") == nil)
        #expect(store.devTools.count == 1)
        var expected = before
        expected.safetyInfo = Policy.safetyInfo(forWorktree: row.path)
        #expect(store.devTools.first == expected)
        #expect(expected.safetyInfo.level == before.safetyInfo.level)
        #expect(store.scanSelection.devToolIDs.isEmpty)
    }

    /// `gh` can answer before the rows are sized, while they aren't on the
    /// list yet.
    @Test func anAnswerBackBeforeTheRowsShowLandsOnThem() async throws {
        let fake = FakeScans()
        defer { fake.cleanUp() }
        let store = makeStore(fake)
        let row = Row()
        let tool = row.tool
        let answer = [row.path: row.facts(.init(number: 3, state: .open), known: true)]
        fake.holdsDeveloper = true
        let scan = Task { await store.scanDeveloper() }
        #expect(await eventually { fake.developerAccesses.count == 1 })
        fake.yieldDeveloper([.devToolFound(tool), .pullRequestsAwaited { answer }])
        #expect(await eventually { row.state == .open })
        #expect(store.devTools.isEmpty)

        fake.yieldDeveloper([Row.sized(tool)])
        #expect(await eventually { store.devTools.count == 1 })
        #expect(store.devTools.first?.safetyInfo.explanation.contains("pull request #3 open") == true)
        fake.cleanUp()
        await scan.value
    }

    @Test func aLateAnswerNeverTouchesANewerScansRows() async throws {
        let fake = FakeScans()
        defer { fake.cleanUp() }
        let store = makeStore(fake)
        let row = Row()
        let tool = row.tool
        let first = HeldQuestion(), second = HeldQuestion()
        fake.developerEvents = [.devToolFound(tool), first.event, Row.sized(tool)]
        await store.scanDeveloper()
        #expect(await eventually { first.isAsked })
        let firstTask = store.pullRequestTask

        fake.developerEvents = [.devToolFound(tool), second.event, Row.sized(tool)]
        await store.scanDeveloper()
        #expect(await eventually { second.isAsked })

        first.answer([row.path: row.facts(.init(number: 1, state: .closed), known: true)])
        await firstTask?.value
        #expect(row.state == .notMerged)
        #expect(store.devTools.count == 1)
        #expect(store.devTools.first?.safetyInfo.explanation.contains("#1") == false)

        second.answer([row.path: row.facts(.init(number: 2, state: .open), known: true)])
        await store.pullRequestTask?.value
        #expect(row.state == .open)
        #expect(store.devTools.first?.safetyInfo.explanation.contains("pull request #2 open") == true)
    }

    /// An App Caches scan leaves the Dev Tools rows on the list, so their
    /// answers still belong on them.
    @Test func anAppCachesScanMeanwhileLosesNoAnswer() async {
        let fake = FakeScans()
        defer { fake.cleanUp() }
        let store = makeStore(fake)
        let row = Row()
        let tool = row.tool
        let question = HeldQuestion()
        fake.developerEvents = [.devToolFound(tool), question.event, Row.sized(tool)]
        await store.scanDeveloper()
        #expect(await eventually { question.isAsked })
        await store.scanGeneral()

        question.answer([row.path: row.facts(.init(number: 2, state: .open), known: true)])
        await store.pullRequestTask?.value
        #expect(row.state == .open)
    }

    @Test func turningTheSwitchOffMeanwhileDropsTheAnswers() async {
        let fake = FakeScans()
        defer { fake.cleanUp() }
        let store = makeStore(fake)
        let row = Row()
        let tool = row.tool
        let question = HeldQuestion()
        fake.developerEvents = [.devToolFound(tool), question.event, Row.sized(tool)]
        await store.scanDeveloper()
        #expect(await eventually { question.isAsked })
        let before = store.devTools

        fake.defaults.set(false, forKey: GitHubPullRequests.userDefaultsKey)
        question.answer([row.path: row.facts(.init(number: 2, state: .open), known: true)])
        await store.pullRequestTask?.value
        #expect(row.state == .notMerged)
        #expect(store.devTools == before)
    }

    /// A worktree cleaned while GitHub is asked leaves its row, or leaves a
    /// build folder behind on it. The answer brings nothing back.
    @Test func anAnswerNeverBringsBackACleanedWorktree() async throws {
        let fake = FakeScans()
        defer { fake.cleanUp() }
        let store = makeStore(fake)
        let gone = Row(), folderLeft = Row(), stays = Row()
        let tools = [gone, folderLeft, stays].map(\.tool)
        let question = HeldQuestion()
        fake.developerEvents = tools.map(DeveloperScanEvent.devToolFound) + [question.event] + tools.map { Row.sized($0) }
        await store.scanDeveloper()
        #expect(await eventually { question.isAsked && store.devTools.count == 3 })

        let buildFolder = URL(fileURLWithPath: folderLeft.path + "-build")
        store.devTools = store.devTools.compactMap { tool in
            guard tool.id != tools[0].id else { return nil }
            guard tool.id == tools[1].id else { return tool }
            return DevTool(
                definitionKey: tool.definitionKey, toolName: tool.toolName, paths: [buildFolder],
                sizeBytes: 10, isDetected: true, safetyInfo: tool.safetyInfo
            )
        }
        question.answer(Dictionary(uniqueKeysWithValues: [gone, folderLeft, stays].map {
            ($0.path, $0.facts(.init(number: 9, state: .open), known: true))
        }))
        await store.pullRequestTask?.value

        #expect(store.devTools.count == 2)
        #expect(store.devTools.first { $0.paths == [buildFolder] }?.safetyInfo.explanation.contains("#9") == false)
        #expect(gone.state == .notMerged)
        #expect(folderLeft.state == .notMerged)
        #expect(stays.state == .open)
    }

    // MARK: - Ticks while GitHub is asked

    /// A Dev Tools row that is no worktree. Nothing is at its path.
    private func plainTool(_ level: SafetyLevel) -> DevTool {
        let path = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Caches/com.purge.test.tool-\(UUID().uuidString).ShipIt", isDirectory: true)
        return DevTool(
            definitionKey: path.lastPathComponent, toolName: path.lastPathComponent, paths: [path], sizeBytes: 0, isDetected: true,
            safetyInfo: SafetyInfo(level: level, headline: "Tool", explanation: "", recoverySteps: "", reinstallCommand: nil)
        )
    }

    /// A finished scan of `tools` whose question to GitHub is still open.
    private func waitingStore(_ fake: FakeScans, _ tools: [DevTool], _ question: HeldQuestion, trash: FakeTrash? = nil) async -> PurgeStore {
        fake.hasAccess = true
        fake.defaults.set(true, forKey: GitHubPullRequests.userDefaultsKey)
        let store = trash.map { fake.makeStore(fileDeleter: FileDeleter(trash: $0.trash)) } ?? fake.makeStore()
        fake.developerEvents = tools.map(DeveloperScanEvent.devToolFound) + [question.event] + tools.map { Row.sized($0) }
        await store.scanDeveloper()
        #expect(await eventually { question.isAsked && store.devTools.count == tools.count })
        return store
    }

    /// What the card's header, a group's checkbox and name, Select All and
    /// its link, and Return or X on the card do: tick each row they cover.
    private func tickTogether(_ store: PurgeStore, _ ids: [String]) {
        for id in ids { store.setDevToolSelected(id: id, isSelected: true) }
    }

    /// Before the rows showed ahead of GitHub's answer, a tick on Merged could
    /// not take a worktree whose pull request is open. It still can't, and
    /// neither can a clean started from such a tick.
    @Test func aCleanFromAGroupTickTakesNoWaitingWorktree() async throws {
        let fake = FakeScans()
        defer { fake.cleanUp() }
        let trash = FakeTrash()
        let rows = [Row(), Row()], question = HeldQuestion()
        let tools = rows.map(\.tool), other = plainTool(.medium)
        let store = await waitingStore(fake, tools + [other], question, trash: trash)
        #expect(store.awaitsPullRequests)
        #expect(tools.allSatisfy(store.awaitsPullRequest))
        #expect(!store.awaitsPullRequest(other))

        tickTogether(store, store.devTools.map(\.id))
        #expect(store.scanSelection.devToolIDs == [other.id])
        store.presentSelectedDeletionSheet()
        #expect(store.deletionCandidatesForSheet.map(\.path) == other.paths)
        store.userConfirmedDeletionFromPrimarySheet()
        #expect(await eventually { store.lastDeletionReport != nil && !store.isDeleting })
        #expect(trash.trashedPaths == other.standardizedPaths)

        // One row picked by hand is still the user's to clean.
        store.setDevToolSelected(id: tools[0].id, isSelected: true, byHand: true)
        #expect(store.scanSelection.devToolIDs == [tools[0].id])
        question.answer([:])
        await store.pullRequestTask?.value
    }

    /// Unticked in the same step that moves it, so no moment shows it under
    /// Still open with its tick, or lets a clean take it.
    @Test func anOpenPullRequestUnticksItsRowAsItMoves() async throws {
        let fake = FakeScans()
        defer { fake.cleanUp() }
        let open = Row(), closed = Row(), stays = Row(), question = HeldQuestion()
        let tools = [open, closed, stays].map(\.tool)
        let store = await waitingStore(fake, tools, question)
        for tool in tools { store.setDevToolSelected(id: tool.id, isSelected: true, byHand: true) }
        store.presentSelectedDeletionSheet()
        #expect(store.deletionCandidatesForSheet.count == 3)

        var tickedAtTheMove: [Bool] = []
        let watch = store.$devTools.dropFirst().sink { _ in tickedAtTheMove.append(store.scanSelection.devToolIDs.contains(tools[0].id)) }
        defer { watch.cancel() }
        question.answer([
            open.path: open.facts(.init(number: 1, state: .open), known: true),
            closed.path: closed.facts(.init(number: 2, state: .closed), known: true),
            // Merged on GitHub, not found by git here: it stays under Not merged.
            stays.path: stays.facts(.init(number: 3, state: .merged), known: true),
        ])
        await store.pullRequestTask?.value

        #expect(tickedAtTheMove == [false])
        #expect(open.state == .open)
        #expect(stays.state == .notMerged)
        #expect(store.scanSelection.devToolIDs == [tools[1].id, tools[2].id])
        #expect(store.showDeletionSheet)
        #expect(Set(store.deletionCandidatesForSheet.map(\.path)) == Set((tools[1].paths + tools[2].paths)))

        // A group's tick now takes what the group shows, as before.
        store.scanSelection.removeAll()
        let group = try #require(FinishedWorktreeGroup(members: store.devTools.map {
            .init(id: $0.id, bytes: 1, isSelected: false, state: Policy.state(of: Policy.facts(ofWorktree: $0.standardizedPaths[0])!))
        }))
        tickTogether(store, group.toggled(.notMerged).select)
        #expect(store.scanSelection.devToolIDs == [tools[2].id])
    }

    @Test func aSheetLeftWithNothingCloses() async {
        let fake = FakeScans()
        defer { fake.cleanUp() }
        let row = Row(), question = HeldQuestion()
        let tool = row.tool
        let store = await waitingStore(fake, [tool], question)
        store.setDevToolSelected(id: tool.id, isSelected: true, byHand: true)
        store.presentSelectedDeletionSheet()
        question.answer([row.path: row.facts(.init(number: 1, state: .open), known: true)])
        await store.pullRequestTask?.value
        #expect(!store.showDeletionSheet)
        #expect(store.scanSelection.devToolIDs.isEmpty)
    }

    /// Offline, signed out, hanging or out of time all end with no answers, and
    /// a switch turned off drops them. Git's answer is then all there is, as it
    /// always was, and the groups can be ticked by it.
    @Test(arguments: [false, true])
    func groupTicksWorkAgainOnceTheLookupsEndWithoutAnswers(switchedOff: Bool) async {
        let fake = FakeScans()
        defer { fake.cleanUp() }
        let rows = [Row(), Row()], question = HeldQuestion()
        let tools = rows.map(\.tool)
        let store = await waitingStore(fake, tools, question)
        store.setDevToolSelected(id: tools[0].id, isSelected: true, byHand: true)
        if switchedOff { fake.defaults.set(false, forKey: GitHubPullRequests.userDefaultsKey) }
        question.answer(switchedOff ? [rows[0].path: rows[0].facts(.init(number: 1, state: .open), known: true)] : [:])
        await store.pullRequestTask?.value

        #expect(!store.awaitsPullRequests)
        #expect(store.scanSelection.devToolIDs == [tools[0].id])
        tickTogether(store, tools.map(\.id))
        #expect(store.scanSelection.devToolIDs == Set(tools.map(\.id)))
    }

    /// The scan after it waits for its own answers and nobody else's, and
    /// one that asks nothing never waits.
    @Test func aNewScanStartsWithNoTicksAndItsOwnWait() async {
        let fake = FakeScans()
        defer { fake.cleanUp() }
        let row = Row(), first = HeldQuestion(), second = HeldQuestion()
        let tool = row.tool
        let store = await waitingStore(fake, [tool], first)
        store.setDevToolSelected(id: tool.id, isSelected: true, byHand: true)
        fake.developerEvents = [.devToolFound(tool), second.event, Row.sized(tool)]
        let firstTask = store.pullRequestTask
        await store.scanDeveloper()
        #expect(await eventually { second.isAsked })
        #expect(store.scanSelection.devToolIDs.isEmpty)

        // The replaced question ending doesn't end the new one's wait.
        first.answer([:])
        await firstTask?.value
        #expect(store.awaitsPullRequests)
        tickTogether(store, [tool.id])
        #expect(store.scanSelection.devToolIDs.isEmpty)

        fake.developerEvents = [.devToolFound(tool), Row.sized(tool)]
        await store.scanDeveloper()
        #expect(!store.awaitsPullRequests)
        tickTogether(store, [tool.id])
        #expect(store.scanSelection.devToolIDs == [tool.id])
        second.answer([:])
    }

    /// Clean Safe Items, the menu bar's Clean, the shortcut and scheduled
    /// cleans all take `manualSafeCleanupCandidates`, and opening Dev Tools from
    /// Overview ticks what that counts. A worktree is Check First, waiting or not.
    @Test func safeCleansAndOverviewNeverTakeAWorktree() async {
        let fake = FakeScans()
        defer { fake.cleanUp() }
        let row = Row(), question = HeldQuestion()
        let worktree = row.tool, safe = plainTool(.safe)
        let store = await waitingStore(fake, [worktree, safe], question)
        #expect(await eventually { store.isSettled(.devTools) && !store.manualSafeCleanupCandidates().isEmpty })
        for answered in [false, true] {
            if answered {
                question.answer([row.path: row.facts(known: true)])
                await store.pullRequestTask?.value
            }
            #expect(store.manualSafeCleanupCandidates().map(\.path) == safe.paths)
            store.openFromOverview(.devTools)
            #expect(store.scanSelection.devToolIDs == [safe.id])
        }
    }

    /// Ticks are never saved, and a saved row can't be ticked until the scan
    /// finds it again, by hand or with others.
    @Test func aRowFromTheLastScanCannotBeTicked() {
        let fake = FakeScans()
        defer { fake.cleanUp() }
        let store = makeStore(fake)
        let tool = Row().tool
        store.lastScanRows.devTools = [tool]
        store.setDevToolSelected(id: tool.id, isSelected: true, byHand: true)
        tickTogether(store, [tool.id])
        #expect(store.scanSelection.devToolIDs.isEmpty)
    }
}
