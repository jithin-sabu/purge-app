import SwiftUI

/// The unit tests run inside a hosted copy of the app, which shares the user's
/// real defaults and files. Anything that acts on those at launch (a scheduled
/// clean, the deleted-apps agent, recorded access state) checks this first.
nonisolated enum TestHost {
    static func isActive(environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        let testHostKeys = ["XCTestConfigurationFilePath", "XCTestBundlePath", "XCTestSessionIdentifier"]
        return testHostKeys.contains { environment[$0] != nil }
    }

    /// Where stores keep the files they would keep in Application Support while
    /// the tests run: one temporary folder per test run, shared by every test in it.
    static func supportDirectory() -> URL {
        runSupportDirectory
    }

    /// What the app's shared store reads and writes while the tests run, in place of
    /// the user's defaults. The suite name is a path, so its file is in that folder.
    static let defaults = UserDefaults(suiteName: defaultsName)!
    static let defaultsName = runSupportDirectory.appendingPathComponent("defaults").path

    /// A later run can get the same process ID, and an earlier run's folder can still
    /// be there, so the name also carries an ID made once per run.
    private static let runSupportDirectory = FileManager.default.temporaryDirectory
        .appendingPathComponent(
            "PurgeTestSupport-\(ProcessInfo.processInfo.processIdentifier)-\(UUID().uuidString)",
            isDirectory: true
        )
}

/// The only thing the test host's window shows. It used to show the whole app, and
/// on December 28 someone took it for the installed Purge: Full Disk Access was
/// turned on from it, it scanned the real disk, and an app went to the Trash.
struct TestHostNotice: View {
    static let windowID = "purge.tests"
    static let windowTitle = "Purge test run"

    var body: some View {
        Text(verbatim: "Purge's unit tests are running. This window closes when they end.")
            .padding(AppStyle.Spacing.xLarge)
            .fixedSize()
            .navigationTitle(Text(verbatim: Self.windowTitle))
            .background(FrameSavingOff())
    }

    /// Keeps the window's frame out of the real defaults. Quitting the host by hand
    /// still saves it, under `windowID`, which the app never reads.
    private struct FrameSavingOff: NSViewRepresentable {
        final class Probe: NSView {
            override func viewDidMoveToWindow() {
                super.viewDidMoveToWindow()
                // SwiftUI names the frame after it has put the content in.
                DispatchQueue.main.async { [weak self] in
                    self?.window?.setFrameAutosaveName("")
                }
            }
        }

        func makeNSView(context: Context) -> Probe { Probe() }
        func updateNSView(_ view: Probe, context: Context) {}
    }
}
