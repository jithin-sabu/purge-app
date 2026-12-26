import Foundation

/// An Overview row another screen can send the user to (#608): the Overview
/// scrolls it into view and lifts it for a moment.
enum OverviewSpotlight: Hashable {
    /// The Time Machine snapshots row, from the finished screen's line about them.
    case timeMachineSnapshots
}
