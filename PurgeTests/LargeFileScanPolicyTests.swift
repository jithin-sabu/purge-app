import Foundation
import Testing
@testable import Purge

@Suite("Large file scan policy stays separate from cache safety")
struct LargeFileScanPolicyTests {
    private var home: URL {
        FileManager.default.homeDirectoryForCurrentUser
    }

    /// Both of these were listed individually in Large Files. They are project
    /// dependencies restored by `npm install` / `pod install`, and Dev Projects
    /// already offers the folders that hold them.
    @Test(arguments: [
        "Documents/purge-landing-page/node_modules/@next/swc-darwin-arm64/next-swc.darwin-arm64.node",
        "Documents/app/ios/Pods/hermes-engine-artifacts/hermes-ios-0.79.6-release.tar.gz",
        "Documents/api/vendor/github.com/some/dep/blob.bin",
        "Documents/rust-app/target/release/binary",
        "Documents/py/venv/lib/site-packages/torch/lib/libtorch.dylib",
        "Desktop/old-project/node_modules/esbuild/bin/esbuild",
        // Xcode's SwiftPM checkout — a bare git repo of .pack files.
        "Documents/app/build/SourcePackages/repositories/GRDB.swift-dd0599db/objects/pack/pack-030a.pack",
        // Gradle build output: stripped native libs and React Native source maps.
        "Documents/app/android/app/build/intermediates/merged_native_libs/debug/out/lib/arm64-v8a/libreactnative.so",
        "Documents/app/android/app/build/intermediates/sourcemaps/react/release/index.android.bundle.map",
        "Documents/app/build/Debug/MyApp.app/Contents/MacOS/MyApp",
    ])
    func projectDependencyFilesAreNotOfferedAsLargeFiles(relativePath: String) {
        let url = home.appendingPathComponent(relativePath)
        #expect(LargeFileScanPolicy.isInsideExcludedDirectory(url))
        #expect(!LargeFileScanPolicy.isEligibleForDeletion(url))
    }

    @Test(arguments: ["node_modules", "Pods", "vendor", "target", "__pycache__", "build", "SourcePackages"])
    func projectArtifactDirectoriesAreNotDescendedInto(folderName: String) {
        let url = home.appendingPathComponent("Documents/project/\(folderName)")
        #expect(LargeFileScanPolicy.isExcludedDirectory(url))
    }

    @Test
    func scanRootsCoverUserContentFolders() {
        let roots = LargeFileScanPolicy.scanRoots(home: home).map(\.lastPathComponent)
        #expect(roots.contains("Downloads"))
        #expect(roots.contains("Movies"))
        #expect(roots.contains("Documents"))
    }
}
