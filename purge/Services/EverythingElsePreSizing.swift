import Foundation

/// One open folder sized again before an Everything else walk (#527), which
/// the walk waits for. Closing the folder, or stopping the walk, ends the
/// wait at once. The sizer can't stop partway through a big folder, so the
/// sizing is cancelled and left to finish on its own, and its result is
/// dropped. Reads only: nothing here changes a file.
final class EverythingElsePreSizing {
    enum Outcome {
        /// The sizing finished. Nil contents: the folder can't be read.
        case sized(EverythingElseFolderContents?)
        /// The folder closed, or the walk stopped, before the sizing finished.
        case abandoned
    }

    /// The folder being sized, by normalized path.
    let path: String
    private var continuation: CheckedContinuation<Outcome, Never>?
    private var sizing: Task<Void, Never>?
    private var isAbandoned = false

    init(path: String) {
        self.path = path
    }

    /// Runs `size` and waits for it, or until `abandon()`.
    func run(_ size: @escaping @Sendable () async -> EverythingElseFolderContents?) async -> Outcome {
        if isAbandoned { return .abandoned }
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
            sizing = Task { [weak self] in
                let contents = await size()
                self?.finish(.sized(contents))
            }
        }
    }

    /// Stops waiting. The sizing is cancelled, and its result, if it still
    /// comes, goes nowhere.
    func abandon() {
        isAbandoned = true
        sizing?.cancel()
        finish(.abandoned)
    }

    private func finish(_ outcome: Outcome) {
        continuation?.resume(returning: outcome)
        continuation = nil
    }
}
