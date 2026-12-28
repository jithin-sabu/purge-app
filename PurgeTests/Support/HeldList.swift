import Foundation

/// A scan's finds, sent one batch at a time by the test. `taken` counts the ones
/// the scan is done with: it has come back for the next one.
@MainActor
final class HeldList<Element> {
    private var waiting: [Element] = []
    private var isFinished = false
    private var asker: CheckedContinuation<Void, Never>?
    private var asked = 0
    var taken: Int { asked - 1 }

    func send(_ elements: some Sequence<Element>) {
        waiting += elements
        wake()
    }

    func finish() {
        isFinished = true
        wake()
    }

    func stream() -> AsyncStream<Element> {
        AsyncStream { await self.next() } onCancel: { Task { @MainActor in self.finish() } }
    }

    private func next() async -> Element? {
        asked += 1
        while waiting.isEmpty, !isFinished {
            await withCheckedContinuation { asker = $0 }
        }
        return waiting.isEmpty ? nil : waiting.removeFirst()
    }

    private func wake() {
        asker?.resume()
        asker = nil
    }
}
