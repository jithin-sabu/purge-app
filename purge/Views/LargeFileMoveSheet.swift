import AppKit
import SwiftUI

/// The macOS folder picker Move to… opens (#434), with a Move Here button.
/// The external drive shows in its sidebar as it does in Finder.
enum LargeFileMoveFolderPanel {
    @MainActor
    static func pick(startingAt start: URL?) async -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = String(localized: "Move Here")
        panel.message = String(localized: "Choose a folder on another drive. Purge copies the files there, checks each copy, then moves the originals to the Trash.")
        if let start { panel.directoryURL = start }
        let response = await panel.begin()
        guard response == .OK else { return nil }
        return panel.url
    }
}

/// Move to… from review to result, in one sheet (#434): what moves and where,
/// then the progress with Stop, then what happened.
struct LargeFileMoveSheet: View {
    let request: LargeFileMoveRequest
    @ObservedObject var session: LargeFileMoveSession
    let onChangeFolder: () -> Void
    let onCancel: () -> Void
    let onConfirm: () -> Void
    let onStop: () -> Void
    let onDone: () -> Void

    init(
        request: LargeFileMoveRequest,
        onChangeFolder: @escaping () -> Void,
        onCancel: @escaping () -> Void,
        onConfirm: @escaping () -> Void,
        onStop: @escaping () -> Void,
        onDone: @escaping () -> Void
    ) {
        self.request = request
        self.session = request.session
        self.onChangeFolder = onChangeFolder
        self.onCancel = onCancel
        self.onConfirm = onConfirm
        self.onStop = onStop
        self.onDone = onDone
    }

    var body: some View {
        Group {
            switch session.phase {
            case .review:
                LargeFileMoveReview(
                    request: request,
                    onChangeFolder: onChangeFolder,
                    onCancel: onCancel,
                    onConfirm: onConfirm
                )
            case .moving(let progress):
                LargeFileMoveProgressView(request: request, progress: progress, onStop: onStop)
            case .done(let report):
                LargeFileMoveResult(report: report, onDone: onDone)
            }
        }
        .padding(AppStyle.Spacing.large)
        .frame(minWidth: 580, minHeight: 360)
        .background(AppColors.surfaceBase)
        .interactiveDismissDisabled(session.isMoving)
    }
}

/// What the review shows about the folder, read once when the sheet opens.
nonisolated struct LargeFileMoveDestinationFacts: Equatable, Sendable {
    let folderLabel: String
    let driveName: String?
    let availableBytes: Int64?
    let refusalKey: String?
    /// What the copies take on the drive: every byte of each file, read now.
    /// A clone uses less on this Mac than its copy will there. Nil when no
    /// file could be read.
    let copyBytes: Int64?

    init(destination: URL, sources: [URL]) {
        folderLabel = displayDirectoryPath(for: destination)
        driveName = LargeFileMovePolicy.volumeName(of: destination)
        availableBytes = LargeFileMovePolicy.availableBytes(at: destination)
        refusalKey = LargeFileMovePolicy.destinationRefusalKey(for: destination, sources: sources)
        let sizes = sources.compactMap { LargeFileMover.fileSize(at: $0) }
        copyBytes = sizes.isEmpty ? nil : sizes.reduce(0, +)
    }

    init(folderLabel: String, driveName: String?, availableBytes: Int64?, refusalKey: String?, copyBytes: Int64? = nil) {
        self.folderLabel = folderLabel
        self.driveName = driveName
        self.availableBytes = availableBytes
        self.refusalKey = refusalKey
        self.copyBytes = copyBytes
    }

    /// Why the Move button is off, or nil when the files fit and can go.
    /// `totalBytes` is the scan's figure, used when the files can't be read.
    func blockingNote(totalBytes: Int64) -> String? {
        if let refusalKey {
            return Bundle.main.localizedString(forKey: refusalKey, value: refusalKey, table: nil)
        }
        let needed = max(copyBytes ?? 0, totalBytes)
        if let availableBytes, availableBytes < needed {
            return String(localized: "There isn't enough space on the drive. The files need \(formatBytes(needed)) and the drive has \(formatBytes(availableBytes)) free.")
        }
        return nil
    }
}

private struct LargeFileMoveReview: View {
    let request: LargeFileMoveRequest
    let onChangeFolder: () -> Void
    let onCancel: () -> Void
    let onConfirm: () -> Void

    @State private var facts: LargeFileMoveDestinationFacts?

    private var files: [LargeFile] {
        request.files.sorted { $0.sizeBytes > $1.sizeBytes }
    }

    private var title: String {
        let folder = request.destination.lastPathComponent
        return request.files.count == 1
            ? String(localized: "Move this file to “\(folder)”?")
            : String(localized: "Move \(request.files.count) files to “\(folder)”?")
    }

    private var leftOutNote: String? {
        switch request.leftOutCount {
        case 0: return nil
        case 1: return String(localized: "1 other selected item can't be moved this way, so it stays.")
        default: return String(localized: "\(request.leftOutCount) other selected items can't be moved this way, so they stay.")
        }
    }

    private var iCloudNote: String? {
        LargeFile.iCloudDeletionWarning(
            syncedCount: request.files.filter(\.syncsWithICloud).count,
            totalCount: request.files.count
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppStyle.Spacing.medium) {
            VStack(alignment: .leading, spacing: AppStyle.Spacing.xSmall) {
                Text(title)
                    .font(AppStyle.Typography.pageTitle)
                    .foregroundStyle(AppColors.textPrimary)

                HStack(spacing: AppStyle.Spacing.xSmall) {
                    Image(systemName: "externaldrive")
                        .font(AppStyle.Typography.callout)
                        .foregroundStyle(AppColors.textSecondary)
                        .accessibilityHidden(true)
                    Text(facts?.folderLabel ?? displayDirectoryPath(for: request.destination))
                        .font(AppStyle.Typography.callout)
                        .foregroundStyle(AppColors.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Button(String(localized: "Change…"), action: onChangeFolder)
                        .buttonStyle(.purge(.secondary))
                        .controlSize(.small)
                        .fixedSize()
                }
            }

            ScrollView {
                LazyVStack(spacing: AppStyle.Spacing.small) {
                    ForEach(files) { file in
                        LargeFileMoveCard(name: file.displayName, location: file.locationLabel, trailing: file.formattedSize)
                    }
                }
                .padding(.vertical, AppStyle.Spacing.xxxSmall)
            }
            .frame(minHeight: 140)

            HStack(spacing: AppStyle.Spacing.small) {
                LargeFileMoveFact(label: String(localized: "Frees on this Mac"), value: formatBytes(request.totalBytes))
                LargeFileMoveFact(
                    label: facts?.driveName.map { String(localized: "Free on \($0)") } ?? String(localized: "Free on the drive"),
                    value: facts?.availableBytes.map(formatBytes) ?? "—"
                )
            }

            if let blocking = facts?.blockingNote(totalBytes: request.totalBytes) {
                RemovalNotice(tone: .caution, lead: blocking)
            } else {
                if let iCloudNote {
                    RemovalNotice(tone: .caution, lead: iCloudNote)
                }
                RemovalNotice(
                    tone: .info,
                    lead: String(localized: "Purge copies each file, checks that the copy matches, then moves the original to the Trash. If the drive is unplugged or fills up, the original stays on this Mac."),
                    detail: leftOutNote
                )
            }

            HStack(spacing: AppStyle.Spacing.small) {
                Spacer()

                Button("Cancel", action: onCancel)
                    .buttonStyle(.purge(.secondary))
                    .keyboardShortcut(.cancelAction)

                Button(moveTitle, action: onConfirm)
                    .buttonStyle(.purge(.primary))
                    .disabled(facts == nil || facts?.blockingNote(totalBytes: request.totalBytes) != nil)
            }
        }
        .task(id: request.id) {
            let destination = request.destination
            let sources = request.files.map(\.path)
            facts = await Task.detached { LargeFileMoveDestinationFacts(destination: destination, sources: sources) }.value
        }
    }

    private var moveTitle: String {
        request.files.count == 1
            ? String(localized: "Move File")
            : String(localized: "Move \(request.files.count) Files")
    }
}

private struct LargeFileMoveProgressView: View {
    let request: LargeFileMoveRequest
    let progress: LargeFileMoveProgress?
    let onStop: () -> Void

    private var title: String {
        guard let progress else { return String(localized: "Getting ready…") }
        switch progress.phase {
        case .copying:
            return String(localized: "Copying \(progress.fileName) (\(progress.fileNumber) of \(progress.fileCount))")
        case .checking:
            return String(localized: "Checking \(progress.fileName) (\(progress.fileNumber) of \(progress.fileCount))")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppStyle.Spacing.medium) {
            Text(String(localized: "Moving to “\(request.destination.lastPathComponent)”"))
                .font(AppStyle.Typography.pageTitle)
                .foregroundStyle(AppColors.textPrimary)

            VStack(alignment: .leading, spacing: AppStyle.Spacing.xSmall) {
                Text(figures: title, style: AppStyle.Typography.callout)
                    .foregroundStyle(AppColors.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                ProgressView(value: progress?.fraction ?? 0)
                    .progressViewStyle(.linear)
                    .tint(AppColors.actionPrimary)
            }

            Text("Stop keeps every original that isn't copied and checked yet.")
                .font(AppStyle.Typography.metadata)
                .foregroundStyle(AppColors.textTertiary)

            Spacer()

            HStack {
                Spacer()
                Button(String(localized: "Stop"), action: onStop)
                    .buttonStyle(.purge(.secondary))
                    .keyboardShortcut(.cancelAction)
            }
        }
    }
}

struct LargeFileMoveResult: View {
    let report: LargeFileMoveReport
    let onDone: () -> Void

    private var copiesLeft: [LargeFileMoveSkip] { report.skipped.filter { $0.copyPath != nil && $0.copyConfirmed } }
    private var stayed: [LargeFileMoveSkip] { report.skipped.filter { $0.copyPath == nil || !$0.copyConfirmed } }

    private var title: String {
        let total = report.moved.count + report.skipped.count
        switch (report.moved.count, report.skipped.count) {
        case (0, _): return String(localized: "Nothing moved")
        case (1, 0): return String(localized: "Moved 1 file")
        case (_, 0): return String(localized: "Moved \(report.moved.count) files")
        default: return String(localized: "Moved \(report.moved.count) of \(total) files")
        }
    }

    private var explanation: String {
        let folder = report.destination.lastPathComponent
        if report.moved.isEmpty {
            return String(localized: "The files are still on this Mac.")
        }
        return report.moved.count == 1
            ? String(localized: "It's in “\(folder)” on the drive. The original is in the Trash.")
            : String(localized: "They're in “\(folder)” on the drive. The originals are in the Trash.")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppStyle.Spacing.medium) {
            VStack(alignment: .leading, spacing: AppStyle.Spacing.xSmall) {
                Text(title)
                    .font(AppStyle.Typography.pageTitle)
                    .foregroundStyle(AppColors.textPrimary)

                Text(figures: explanation, style: AppStyle.Typography.callout)
                    .foregroundStyle(AppColors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: AppStyle.Spacing.small) {
                    ForEach(report.moved, id: \.sourcePath) { item in
                        let copy = URL(fileURLWithPath: item.copyPath)
                        LargeFileMoveCard(
                            name: copy.lastPathComponent,
                            location: displayDirectoryPath(for: copy.deletingLastPathComponent()),
                            trailing: formatBytes(item.sizeBytes)
                        )
                    }

                    if !copiesLeft.isEmpty {
                        sectionLabel(String(localized: "On the drive and still on this Mac"))
                        ForEach(copiesLeft, id: \.path) { item in
                            let url = URL(fileURLWithPath: item.path)
                            LargeFileMoveCard(
                                name: url.lastPathComponent,
                                location: displayDirectoryPath(for: url.deletingLastPathComponent()),
                                detail: item.localizedReason
                            )
                        }
                    }

                    if !stayed.isEmpty {
                        sectionLabel(String(localized: "Left on this Mac"))
                        ForEach(stayed, id: \.path) { item in
                            let url = URL(fileURLWithPath: item.path)
                            LargeFileMoveCard(
                                name: url.lastPathComponent,
                                location: displayDirectoryPath(for: url.deletingLastPathComponent()),
                                detail: Self.detail(for: item)
                            )
                        }
                    }
                }
                .padding(.vertical, AppStyle.Spacing.xxxSmall)
            }
            .frame(minHeight: 140)

            HStack(spacing: AppStyle.Spacing.small) {
                Spacer()

                let copies = report.moved.map { URL(fileURLWithPath: $0.copyPath) }
                    + copiesLeft.compactMap { $0.copyPath.map { URL(fileURLWithPath: $0) } }
                if !copies.isEmpty {
                    Button("Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting(copies)
                    }
                    .buttonStyle(.purge(.secondary))
                }

                Button("Done", action: onDone)
                    .buttonStyle(.purge(.primary))
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    /// The reason, and for a file Purge couldn't confirm or clear away, where
    /// it may still be: it is not said to be there.
    static func detail(for item: LargeFileMoveSkip) -> String {
        guard let path = item.copyPath, !item.copyConfirmed else { return item.localizedReason }
        let note = String(localized: "A file may still be on the drive: \(path)")
        return item.localizedReason + "\n" + note
    }

    private func sectionLabel(_ text: String) -> some View {
        Text(text)
            .font(AppStyle.Typography.metadata.weight(.semibold))
            .foregroundStyle(AppColors.textSecondary)
            .textCase(.uppercase)
            .padding(.top, AppStyle.Spacing.xSmall)
    }
}

private struct LargeFileMoveFact: View {
    let label: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: AppStyle.Spacing.xxxSmall) {
            Text(label)
                .font(AppStyle.Typography.metadata)
                .foregroundStyle(AppColors.textSecondary)
                .lineLimit(1)
            Text(figures: value, style: AppStyle.Typography.rowTitle)
                .foregroundStyle(AppColors.textPrimary)
        }
        .padding(AppStyle.Spacing.small)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: AppStyle.Radius.lg, style: .continuous)
                .fill(AppColors.fillSecondary)
        )
        .accessibilityElement(children: .combine)
    }
}

/// One file on the Move to… sheet, styled like the trash sheet's cards.
private struct LargeFileMoveCard: View {
    let name: String
    let location: String
    var trailing: String?
    var detail: String?

    var body: some View {
        HStack(spacing: AppStyle.Spacing.small) {
            Image(systemName: "doc")
                .foregroundStyle(AppColors.textSecondary)
                .frame(width: 20)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: AppStyle.Spacing.xxxSmall) {
                Text(name)
                    .font(AppStyle.Typography.rowTitle)
                    .foregroundStyle(AppColors.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Text(location)
                    .font(AppStyle.Typography.metadata)
                    .foregroundStyle(AppColors.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                if let detail {
                    Text(detail)
                        .font(AppStyle.Typography.metadata)
                        .foregroundStyle(AppColors.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: AppStyle.Spacing.xSmall)

            if let trailing {
                Text(trailing)
                    .font(AppStyle.Typography.metadataEmphasis.numbers)
                    .foregroundStyle(AppColors.textSecondary)
                    .monospacedDigit()
            }
        }
        .padding(.horizontal, AppStyle.Spacing.small)
        .padding(.vertical, AppStyle.Spacing.small)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: AppStyle.Radius.lg, style: .continuous)
                .fill(AppColors.surfaceCard)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppStyle.Radius.lg, style: .continuous)
                .strokeBorder(AppColors.borderSubtle, lineWidth: 1)
        )
        .accessibilityElement(children: .combine)
    }
}
