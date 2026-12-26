import SwiftUI

/// Rebuilds `content` with the current time every `interval`, so a relative time
/// like "Scanned 5m ago" moves without a store change.
///
/// The page header uses this instead of `TimelineView(.periodic)`. While that waited
/// for its next date, SwiftUI laid the whole header out again on every frame of any
/// animation in the window: 73 M instructions a frame, against 1.5 M with this.
struct PeriodicallyUpdated<Content: View>: View {
    let interval: Duration
    @ViewBuilder let content: (Date) -> Content

    @State private var tick = 0

    var body: some View {
        // Read so that a tick rebuilds the body. The time itself is read here too:
        // a store change between two ticks also shows the current time.
        let _ = tick
        content(Date())
            // Runs on its own rather than on a timer made in the body, which every
            // store change would start over. It ends with the view.
            .task {
                while (try? await Task.sleep(for: interval)) != nil {
                    tick &+= 1
                }
            }
    }
}
