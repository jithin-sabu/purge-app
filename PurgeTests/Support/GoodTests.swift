import Testing

extension Tag {
    /// A test that has caught a real mistake: it failed on CI or during local
    /// work, and the app was wrong, not the test. Keep these, and read
    /// the failure before you change one. Add the tag, with a line here, when a
    /// test earns it.
    ///
    /// From 25 November to 25 December 2026:
    /// - `ExplanationFitTests.everyBundledExplanationFitsInTwoLines`: Portuguese,
    ///   Turkish and Russian texts that ran past two lines.
    /// - `YearRecapTests.drawsEachKindOfScreen` and `theShareCardsDrawAtExportSize`
    ///   (one test then): recap images drawn at half size on a 1x display.
    /// - `BuildFolderBackupExclusionTests.markThenClear` and
    ///   `clearAfterReadsReachesDisk`: a cleared Time Machine mark that came back.
    /// - `BuildFolderBackupLedgerTests.linkedAddedFolderIsRefused`: an added folder
    ///   that was a link let Purge mark a folder somewhere else.
    /// - `BuildCacheInUseSheetTests.aSystemProgramOrPurgeIsNeverStopped`: Stop could
    ///   be offered for Purge itself.
    /// - `EverythingElseFolderStoreTests.aStoppedSizingLeavesFoldersToSizeAgain`: a
    ///   folder sized before a walk lost its starting point.
    /// - `ICloudDownloadSourceAuditTests.evictionIsCalledFromOnePlace`: a second
    ///   place in the app that removed iCloud downloads.
    @Tag static var goodTest: Self
}
