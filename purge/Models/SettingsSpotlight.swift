import Foundation

/// A Settings row another tab can send the user to (#530): Settings scrolls
/// it into view and flashes it, so the user sees which switch was meant.
enum SettingsSpotlight: String, Hashable {
    /// Show pull requests from GitHub, from the git worktrees card's hint.
    case pullRequestsFromGitHub
}
