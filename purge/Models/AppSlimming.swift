import Foundation

/// Byte range of the arm64 slice inside a Universal (FAT) Mach-O binary.
nonisolated struct MachOArm64Slice: Equatable, Sendable {
    let offset: UInt64
    let size: UInt64
    let originalFileSize: UInt64

    var reclaimableBytes: Int64 {
        guard originalFileSize > size else { return 0 }
        return Int64(originalFileSize - size)
    }
}

/// An installed Universal app whose Intel (x86_64) slices can be removed on Apple Silicon.
nonisolated struct SlimmableApp: Identifiable, Hashable, Sendable {
    /// Standardized path to the `.app` bundle.
    let id: String
    let name: String
    let bundleURL: URL
    let bundleIdentifier: String
    let version: String
    let universalBinaryCount: Int
    let reclaimableBytes: Int64
    let bundleSizeBytes: Int64
    var isRunning: Bool
}

/// Selection of Universal apps awaiting user confirmation before slimming.
nonisolated struct AppSlimmingPlan: Identifiable, Hashable, Sendable {
    var apps: [SlimmableApp]

    var id: String {
        apps.map(\.id).sorted().joined(separator: "|")
    }

    var totalReclaimableBytes: Int64 {
        apps.reduce(Int64(0)) { $0 + max(0, $1.reclaimableBytes) }
    }
}

/// Live progress reported while thinning selected app bundles.
nonisolated struct AppSlimmingProgress: Equatable, Sendable {
    let currentAppName: String
    let stage: String
    let completedCount: Int
    let totalCount: Int
    let savedBytes: Int64
}

/// Outcome for one app bundle in a slimming run.
nonisolated struct AppSlimmingOutcome: Identifiable, Equatable, Sendable {
    var id: String { appPath }
    let appName: String
    let appPath: String
    let thinnedBinaries: Int
    let savedBytes: Int64
    let succeeded: Bool
    let errorMessage: String?
}

/// Summary report shown after a slimming run completes.
nonisolated struct AppSlimmingReport: Identifiable, Equatable, Sendable {
    let id = UUID()
    let finishedAt: Date
    let outcomes: [AppSlimmingOutcome]
    let wasCancelled: Bool

    var slimmedCount: Int { outcomes.filter(\.succeeded).count }
    var failedOutcomes: [AppSlimmingOutcome] { outcomes.filter { !$0.succeeded } }
    var savedBytes: Int64 {
        outcomes.filter(\.succeeded).reduce(Int64(0)) { $0 + max(0, $1.savedBytes) }
    }
}
