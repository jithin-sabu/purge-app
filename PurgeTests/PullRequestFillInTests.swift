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
    @MainActor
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
            + "/Library/Caches/com.purge.test.worktree-\(UUID().uuidString).ShipIt"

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
        let fourth = try #require(store.devTools.first { $0.id == tools[3].id })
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

    /// Settings calls `stopAwaitingPullRequests` as its switch goes off. The
    /// answer that was on its way stays dropped when the switch is back on.
    @Test(arguments: [false, true])
    func turningTheSwitchOffMeanwhileDropsTheAnswers(andOnAgain: Bool) async {
        let fake = FakeScans()
        defer { fake.cleanUp() }
        let store = makeStore(fake)
        let row = Row()
        let tool = row.tool
        let question = HeldQuestion()
        fake.developerEvents = [.devToolFound(tool), question.event, Row.sized(tool)]
        await store.scanDeveloper()
        #expect(await eventually { question.isAsked })
        let before = store.devTools, task = store.pullRequestTask

        fake.defaults.set(false, forKey: GitHubPullRequests.userDefaultsKey)
        store.stopAwaitingPullRequests()
        #expect(!store.awaitsPullRequests)
        if andOnAgain { fake.defaults.set(true, forKey: GitHubPullRequests.userDefaultsKey) }
        question.answer([row.path: row.facts(.init(number: 2, state: .open), known: true)])
        await task?.value
        #expect(row.state == .notMerged)
        #expect(store.devTools == before)
        #expect(!store.awaitsPullRequests)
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

    // MARK: - Seen but not used while GitHub is asked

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
    private func waitingStore(_ fake: FakeScans, _ tools: [DevTool], _ question: HeldQuestion, trash: FakeTrash) async -> PurgeStore {
        fake.hasAccess = true
        fake.defaults.set(true, forKey: GitHubPullRequests.userDefaultsKey)
        let store = fake.makeStore(fileDeleter: FileDeleter(trash: trash.trash))
        fake.developerEvents = tools.map(DeveloperScanEvent.devToolFound) + [question.event] + tools.map { Row.sized($0) }
        await store.scanDeveloper()
        #expect(await eventually { question.isAsked && store.devTools.count == tools.count && store.isSettled(.devTools) })
        return store
    }

    /// Every way to act on a Dev Tools row, by the store call behind it. The two
    /// that take the row off the list come last.
    enum Action: CaseIterable {
        /// A click on the row, Return or X, its group's and the card's checkbox,
        /// Select All and its link: each ticks through `setDevToolSelected`.
        case tick
        /// ⌘⌫ on the row.
        case commandDelete
        /// Any other sheet that lists the worktree, or a build folder on its row.
        case sheet, sheetWithBuildFolder
        /// Clean Safe Items, the menu bar's Clean, the Clean Safe Junk shortcut,
        /// scheduled cleans and their first list: all `manualSafeCleanupCandidates`.
        case safeClean
        /// Opening Dev Tools from its Overview row, which ticks what is Safe.
        case overview
        /// Retry on the finished screen of an earlier clean.
        case retry
        /// Clean Selected, with the tick put there behind the store's back.
        case clean
    }

    /// Does `action` to the row as the app would, and says whether it took it.
    /// The row is rated Safe here, which no scan does, so that the paths that
    /// take only Safe rows are held to the same rule.
    private func takes(_ action: Action, _ tool: DevTool, in store: PurgeStore, _ trash: FakeTrash) async -> Bool {
        defer {
            store.dismissDeletionSheet()
            store.dismissManualDeletionSession()
            store.scanSelection.removeAll()
        }
        switch action {
        case .tick:
            store.setDevToolSelected(id: tool.id, isSelected: true)
            return store.scanSelection.devToolIDs == [tool.id]
        case .commandDelete:
            let opened = store.presentKeyboardDeletionSheet(.devTool(id: tool.id))
            #expect(opened == store.showDeletionSheet)
            return opened
        case .sheet, .sheetWithBuildFolder:
            store.presentDeletionSheet(candidates: [candidate(tool, tool.paths[action == .sheet ? 0 : 1])])
            return store.showDeletionSheet
        case .clean:
            store.lastDeletionReport = nil
            // Another row beside it, so there is a clean to wait for either way.
            let other = plainTool(.medium)
            store.devTools.append(other)
            store.scanSelection.devToolIDs = [tool.id, other.id]
            store.presentSelectedDeletionSheet()
            store.userConfirmedDeletionFromPrimarySheet()
            #expect(await eventually { store.lastDeletionReport != nil && !store.isDeleting })
            #expect(trash.trashedPaths.contains(other.standardizedPaths[0]))
            return tool.standardizedPaths.contains(where: trash.trashedPaths.contains)
        case .retry:
            // Nothing is on disk there, so a retry that runs clears its line.
            let failure = CleanFailureItem(
                path: tool.standardizedPaths[0], displayName: "wt", reason: .unknown, sizeBytes: 1, route: .cache
            )
            let session = DeletionSession.completed(
                bytesMovedToTrash: 0, elapsedSeconds: 1, movedToTrashCount: 0, failedItems: [failure]
            )
            let listed = store.devTools
            _ = await store.retryCleanFailure(failure, session: session)
            store.devTools = listed
            return session.failedItems.isEmpty
        case .safeClean:
            return !store.manualSafeCleanupCandidates().isEmpty
        case .overview:
            store.openFromOverview(.devTools)
            return !store.scanSelection.devToolIDs.isEmpty
        }
    }

    private func candidate(_ tool: DevTool, _ url: URL) -> PurgeStore.DeletionCandidate {
        .init(
            title: "wt", path: url, sizeBytes: 1, safetyInfo: tool.safetyInfo, reinstallCommand: nil,
            subtitle: nil, reinstallSafety: .notApplicable, gitStatus: .clean
        )
    }

    enum Ending: CaseIterable {
        /// GitHub answered for the row, or for none: offline, signed out, out of time.
        case answers, noAnswers
        case switchedOff, switchedOffAndOn
        /// The next scan asks nothing, so its rows never wait.
        case newScan
    }

    /// On main the row wasn't there yet while GitHub was asked. Now it can be
    /// seen, and nothing takes it until the wait ends, whichever way it does.
    @Test(arguments: Ending.allCases)
    func nothingTakesAWaitingWorktreeAndEverythingDoesAfter(_ ending: Ending) async throws {
        let fake = FakeScans()
        defer { fake.cleanUp() }
        let trash = FakeTrash(), question = HeldQuestion(), row = Row()
        let base = row.tool
        let tool = DevTool(
            definitionKey: base.definitionKey, toolName: base.toolName,
            paths: base.paths + [URL(fileURLWithPath: row.path.replacingOccurrences(of: "worktree", with: "build"))],
            sizeBytes: 0, isDetected: true,
            safetyInfo: SafetyInfo(level: .safe, headline: "wt", explanation: "", recoverySteps: "", reinstallCommand: nil)
        )
        let store = await waitingStore(fake, [tool], question, trash: trash)
        #expect(store.awaitsPullRequest(tool))
        let paths = Set(tool.standardizedPaths)
        for action in Action.allCases {
            #expect(await !takes(action, tool, in: store, trash), "\(action) while waiting")
        }
        #expect(paths.isDisjoint(with: trash.trashedPaths))

        let task = store.pullRequestTask
        switch ending {
        case .answers:
            question.answer([row.path: row.facts(.init(number: 1, state: .open), known: true)])
        case .noAnswers:
            question.answer([:])
        case .switchedOff, .switchedOffAndOn:
            fake.defaults.set(false, forKey: GitHubPullRequests.userDefaultsKey)
            store.stopAwaitingPullRequests()
            if ending == .switchedOffAndOn { fake.defaults.set(true, forKey: GitHubPullRequests.userDefaultsKey) }
        case .newScan:
            fake.developerEvents = [.devToolFound(tool), Row.sized(tool)]
            await store.scanDeveloper()
            #expect(await eventually { store.devTools.count == 1 && store.isSettled(.devTools) })
        }
        switch ending {
        case .answers, .noAnswers: await task?.value
        // At once, with the old question still open.
        case .switchedOff, .switchedOffAndOn, .newScan: break
        }

        #expect(!store.awaitsPullRequest(tool))
        for action in Action.allCases {
            // An answer brings the row's own Check First text, as a scan does.
            let takesOnlySafe = action == .safeClean || action == .overview
            let expected = !(takesOnlySafe && ending == .answers)
            #expect(await takes(action, tool, in: store, trash) == expected, "\(action) after \(ending)")
        }
        question.answer([:])
        await task?.value
    }

    /// The scan asks GitHub before it has sized the rows, and a row shows once it
    /// is sized. A sheet or a finished screen from before the scan can name the
    /// worktree in between, and takes it no sooner than the row itself does.
    @Test func aWorktreeWaitsBeforeItsRowIsSizedToo() async {
        let fake = FakeScans()
        defer { fake.cleanUp() }
        let trash = FakeTrash(), question = HeldQuestion(), tool = Row().tool, other = plainTool(.medium)
        fake.hasAccess = true
        fake.defaults.set(true, forKey: GitHubPullRequests.userDefaultsKey)
        let store = fake.makeStore(fileDeleter: FileDeleter(trash: trash.trash))
        store.presentDeletionSheet(candidates: [candidate(tool, tool.paths[0]), candidate(other, other.paths[0])])
        #expect(store.showDeletionSheet)

        fake.developerEvents = [.devToolFound(tool), question.event]
        await store.scanDeveloper()
        #expect(await eventually { question.isAsked })
        #expect(store.devTools.isEmpty)

        store.userConfirmedDeletionFromPrimarySheet()
        #expect(await eventually { store.lastDeletionReport != nil && !store.isDeleting })
        #expect(trash.trashedPaths == [other.standardizedPaths[0]])
        store.dismissManualDeletionSession()
        #expect(await !takes(.sheet, tool, in: store, trash))
        #expect(await !takes(.retry, tool, in: store, trash))

        question.answer([:])
        await store.pullRequestTask?.value
        #expect(await takes(.sheet, tool, in: store, trash))
        #expect(await takes(.retry, tool, in: store, trash))
    }

    /// Every other row works as always while the worktrees wait.
    @Test func onlyWorktreesWait() async {
        let fake = FakeScans()
        defer { fake.cleanUp() }
        let question = HeldQuestion(), other = plainTool(.safe), row = Row()
        let store = await waitingStore(fake, [row.tool, other], question, trash: FakeTrash())
        #expect(!store.awaitsPullRequest(other))
        for tool in store.devTools { store.setDevToolSelected(id: tool.id, isSelected: true) }
        #expect(store.scanSelection.devToolIDs == [other.id])
        #expect(store.manualSafeCleanupCandidates().map(\.path) == other.paths)
        #expect(store.presentKeyboardDeletionSheet(.devTool(id: other.id)))
        store.dismissDeletionSheet()
        question.answer([:])
        await store.pullRequestTask?.value
    }

    /// The scan after it waits for its own answers and nobody else's.
    @Test func aNewScanWaitsForItsOwnAnswers() async {
        let fake = FakeScans()
        defer { fake.cleanUp() }
        let row = Row(), first = HeldQuestion(), second = HeldQuestion()
        let tool = row.tool
        let store = await waitingStore(fake, [tool], first, trash: FakeTrash())
        fake.developerEvents = [.devToolFound(tool), second.event, Row.sized(tool)]
        let firstTask = store.pullRequestTask
        await store.scanDeveloper()
        #expect(await eventually { second.isAsked })

        first.answer([:])
        await firstTask?.value
        #expect(store.awaitsPullRequest(tool))
        second.answer([:])
        await store.pullRequestTask?.value
        #expect(!store.awaitsPullRequest(tool))
    }

    /// A saved row can't be ticked until the scan finds it again, and ticks are
    /// never saved.
    @Test func aRowFromTheLastScanCannotBeTicked() {
        let fake = FakeScans()
        defer { fake.cleanUp() }
        let store = makeStore(fake)
        let tool = Row().tool
        store.lastScanRows.devTools = [tool]
        store.setDevToolSelected(id: tool.id, isSelected: true)
        #expect(store.scanSelection.devToolIDs.isEmpty)
        #expect(!store.presentKeyboardDeletionSheet(.devTool(id: tool.id)))
    }
}
