import Testing
@testable import Purge

/// Each old-version row's label carries what it names, and each version manager
/// reads only its own labels. One table replaces the label test each version
/// manager's file had, and checks every reader against every label, not only
/// the few other tools those tests spot-checked.
@Suite("Old tool versions: row labels")
struct ToolVersionLabelTests {
    /// Every function that reads a version back out of a row label.
    enum Reader: CaseIterable, Sendable {
        case pyenv, rustup, nvm, uv, vitePlus, androidBuildTools, androidPlatform, androidNDK

        func read(_ label: String) -> String? {
            switch self {
            case .pyenv: PyenvPythonVersionPolicy.version(inLabel: label)
            case .rustup: RustupToolchainPolicy.toolchain(inLabel: label)
            case .nvm: NvmNodeVersionPolicy.version(inLabel: label)
            case .uv: UvPythonVersionPolicy.folder(inLabel: label)
            case .vitePlus: VitePlusNodeVersionPolicy.version(inLabel: label)
            case .androidBuildTools: AndroidSDKVersionPolicy.buildToolsVersion(inLabel: label)
            case .androidPlatform: AndroidSDKVersionPolicy.platformLevel(inLabel: label)
            case .androidNDK: OldToolVersionScanPolicy.ndkVersion(inLabel: label)
            }
        }
    }

    struct Label: Sendable, CustomTestStringConvertible {
        let text: String
        /// The reader this label belongs to and what it reads, or nil when no
        /// reader may read anything from it.
        let reads: (reader: Reader, value: String)?
        var testDescription: String { text }
    }

    static let labels: [Label] = [
        Label(text: "pyenv Python 3.11.9", reads: (.pyenv, "3.11.9")),
        Label(text: "pyenv Python 3.11", reads: nil),
        Label(text: "pyenv Python pypy3.10-7.3.15", reads: nil),
        Label(text: "pyenv Python", reads: nil),
        // A rustup label carries the whole folder name, and a channel is never a row.
        Label(text: "rustup toolchain 1.84.0-aarch64-apple-darwin", reads: (.rustup, "1.84.0-aarch64-apple-darwin")),
        Label(text: "rustup toolchain stable-aarch64-apple-darwin", reads: nil),
        Label(text: "rustup toolchain 1.84.0", reads: nil),
        Label(text: "rustup toolchain", reads: nil),
        Label(text: "nvm Node.js 22.14.0", reads: (.nvm, "22.14.0")),
        Label(text: "nvm Node.js", reads: nil),
        // A uv label carries the whole folder name too.
        Label(text: "uv Python cpython-3.12.4-macos-aarch64-none", reads: (.uv, "cpython-3.12.4-macos-aarch64-none")),
        Label(text: "uv Python 3.12.4", reads: nil),
        Label(text: "uv Package Cache", reads: nil),
        Label(text: "Vite+ Node.js 22.14.0", reads: (.vitePlus, "22.14.0")),
        Label(text: "Vite+ Node.js", reads: nil),
        Label(text: "Android SDK Build-Tools 35.0.1", reads: (.androidBuildTools, "35.0.1")),
        Label(text: "Android SDK Build-Tools", reads: nil),
        Label(text: "Android SDK Build-Tools latest", reads: nil),
        Label(text: "Android SDK Platform 34", reads: (.androidPlatform, "34")),
        Label(text: "Android SDK Platform 34-ext10", reads: nil),
        Label(text: "Android NDK 27.0.12077973", reads: (.androidNDK, "27.0.12077973")),
        Label(text: "Android NDK", reads: nil),
        Label(text: "Android NDK latest", reads: nil),
        Label(text: "Old Figma Profiles", reads: nil),
    ]

    @Test(arguments: labels)
    func onlyItsOwnReaderReadsALabel(label: Label) {
        for reader in Reader.allCases {
            let expected = label.reads?.reader == reader ? label.reads?.value : nil
            #expect(reader.read(label.text) == expected, "\(reader)")
        }
    }

    @Test(arguments: ["Android SDK Build-Tools 35.0.1", "Android SDK Platform 34"])
    func androidSDKRowsShowAndroidStudio(label: String) {
        #expect(BrandIconMapping.slug(forDefinitionKey: label) == "androidstudio")
    }
}
