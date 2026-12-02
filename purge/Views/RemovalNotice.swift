import SwiftUI

/// The one warning box on removal sheets and popovers (#508). Each tone has one
/// icon, one colour and one place, so warnings never stack:
///
/// - `.permanent` leads the sheet, right under the header, when anything skips
///   the Trash. One per sheet.
/// - `.caution` comes next and holds every point the user should check. Several
///   points join this one note as lines, never a second box.
/// - `.error` and `.info` sit above the buttons. Error only after Purge tried
///   and stopped; info for plain facts with no risk.
///
/// A note sits above the list, often rows away from what it is about, so it
/// names the items (`RemovalNoteNames`) instead of saying "this one". With one
/// point the note is one sentence. With more, a heading in the tone's colour
/// sits over a row per point: the names first, then what happens to them,
/// with a hairline between rows.
/// Anything about a single row goes on that row as a `RemovalRowNote`.
struct RemovalNotice<Accessory: View>: View {
    enum Tone {
        case permanent
        case caution
        case info
        case error
    }

    let tone: Tone
    let lead: String
    var points: [RemovalNotePoint] = []
    /// A plain line under the lead and the list, such as how to get things back.
    var detail: String? = nil
    @ViewBuilder var accessory: () -> Accessory

    /// The lead reads as a heading only when something follows it.
    private var leadIsHeading: Bool { !points.isEmpty || detail != nil }

    var body: some View {
        HStack(alignment: .top, spacing: AppStyle.Spacing.xSmall) {
            Image(systemName: Self.symbol(for: tone))
                .font(AppStyle.Typography.callout)
                .foregroundStyle(Self.iconColor(for: tone))
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: AppStyle.Spacing.xxSmallPlus) {
                Text(lead)
                    .font(leadIsHeading ? AppStyle.Typography.callout.weight(.semibold) : AppStyle.Typography.callout)
                    .foregroundStyle(leadIsHeading ? Self.headingColor(for: tone) : Self.textColor(for: tone))
                    .fixedSize(horizontal: false, vertical: true)

                if !points.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        // By position: two points can read the same, such as two
                        // duplicate sets whose first files share a name.
                        ForEach(Array(points.enumerated()), id: \.offset) { index, point in
                            if index > 0 {
                                Rectangle()
                                    .fill(Self.divider(for: tone))
                                    .frame(height: 0.5)
                            }
                            VStack(alignment: .leading, spacing: AppStyle.Spacing.xxxSmall) {
                                Text(point.names)
                                    .font(AppStyle.Typography.callout.weight(.medium))
                                    .foregroundStyle(Self.textColor(for: tone))
                                Text(point.outcome)
                                    .font(AppStyle.Typography.callout)
                                    .foregroundStyle(AppColors.textSecondary)
                            }
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.vertical, AppStyle.Spacing.xxSmallPlus)
                        }
                    }
                }

                if let detail {
                    Text(detail)
                        .font(AppStyle.Typography.callout)
                        .foregroundStyle(AppColors.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                accessory()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(AppStyle.Spacing.small)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: AppStyle.Radius.lg, style: .continuous)
                .fill(Self.fill(for: tone))
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppStyle.Radius.lg, style: .continuous)
                .strokeBorder(Self.border(for: tone), lineWidth: 1)
        )
        .accessibilityElement(children: .combine)
    }

    static func symbol(for tone: Tone) -> String {
        switch tone {
        case .permanent: "trash.slash.fill"
        case .caution: "exclamationmark.triangle.fill"
        case .info: "info.circle"
        case .error: "xmark.octagon.fill"
        }
    }

    private static func iconColor(for tone: Tone) -> Color {
        switch tone {
        case .permanent, .error: AppColors.statusDangerText
        case .caution: AppColors.statusCheckText
        case .info: AppColors.textSecondary
        }
    }

    private static func textColor(for tone: Tone) -> Color {
        switch tone {
        case .permanent, .caution, .error: AppColors.textPrimary
        case .info: AppColors.textSecondary
        }
    }

    /// A heading takes the icon's colour, so it reads as the note's label and
    /// not as one more of the white item names under it.
    private static func headingColor(for tone: Tone) -> Color {
        switch tone {
        case .permanent, .error: AppColors.statusDangerText
        case .caution: AppColors.statusCheckText
        case .info: AppColors.textSecondary
        }
    }

    private static func fill(for tone: Tone) -> Color {
        switch tone {
        case .permanent, .error: AppColors.statusDangerFill
        case .caution: AppColors.statusCheckFill
        case .info: AppColors.fillSecondary
        }
    }

    /// The hairline between points: the tone's rim, or a plain border.
    private static func divider(for tone: Tone) -> Color {
        switch tone {
        case .permanent: AppColors.statusDangerText.opacity(0.22)
        case .caution: AppColors.statusCheckText.opacity(0.18)
        case .info, .error: AppColors.borderStrong
        }
    }

    /// The same faint rim `AppBadge` draws, so the red and amber boxes hold
    /// their edge on a card-coloured sheet.
    private static func border(for tone: Tone) -> Color {
        switch tone {
        case .permanent: AppColors.statusDangerText.opacity(0.22)
        case .caution: AppColors.statusCheckText.opacity(0.18)
        case .info, .error: .clear
        }
    }
}

extension RemovalNotice where Accessory == EmptyView {
    init(tone: Tone, lead: String, points: [RemovalNotePoint] = [], detail: String? = nil) {
        self.init(tone: tone, lead: lead, points: points, detail: detail) { EmptyView() }
    }
}

/// One point in a note with several (#508): the items it names, then what
/// happens to them. `sentence` is the same point said in one sentence, for a
/// note that has only this point.
struct RemovalNotePoint: Hashable {
    let names: String
    let outcome: String
    let sentence: String
}

extension RemovalNotice where Accessory == EmptyView {
    /// One point is one sentence; several are a heading over a row each.
    init?(tone: Tone, heading: String, points: [RemovalNotePoint]) {
        guard let first = points.first else { return nil }
        if points.count == 1 {
            self.init(tone: tone, lead: first.sentence)
        } else {
            self.init(tone: tone, lead: heading, points: points)
        }
    }
}

/// One fact on a row in a removal sheet (#508): what else goes with it, what
/// Purge does first, or why it stays. Small icon, metadata text.
struct RemovalRowNote: View {
    enum Tone {
        /// Worth reading before you confirm: settings that go too, a job Purge
        /// stops, an app Purge quits, changes not committed to git.
        case caution
        /// A plain fact: the row stays, or how it was matched.
        case info
    }

    let text: String
    var tone: Tone = .caution
    /// Replaces the tone's icon, as the cloud does on a file that syncs.
    var symbol: String? = nil

    init(_ text: String, tone: Tone = .caution, symbol: String? = nil) {
        self.text = text
        self.tone = tone
        self.symbol = symbol
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: AppStyle.Spacing.xxSmallPlus) {
            Image(systemName: symbol ?? defaultSymbol)
                .font(AppStyle.Typography.metadata)
                .foregroundStyle(iconColor)
                .accessibilityHidden(true)
            Text(text)
                .font(AppStyle.Typography.metadata)
                .foregroundStyle(AppColors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var defaultSymbol: String {
        switch tone {
        case .caution: "exclamationmark.circle.fill"
        case .info: "info.circle"
        }
    }

    private var iconColor: Color {
        switch tone {
        case .caution: AppColors.statusCheckText
        case .info: AppColors.textTertiary
        }
    }
}

/// The title and intro every removal sheet opens with. `symbol` is for the Not
/// Sure layout, which keeps its question mark.
struct RemovalSheetHeader: View {
    let title: String
    var intro: String? = nil
    var symbol: String? = nil

    var body: some View {
        HStack(alignment: .top, spacing: AppStyle.Spacing.small) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 26))
                    .foregroundStyle(AppColors.statusCheckText)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: AppStyle.Spacing.xSmall) {
                Text(title)
                    .font(AppStyle.Typography.pageTitle)
                    .foregroundStyle(AppColors.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                if let intro {
                    Text(intro)
                        .font(AppStyle.Typography.callout)
                        .foregroundStyle(AppColors.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Names for a note's text (#508). A note names what it is about, up to two
/// names, then "and N more".
enum RemovalNoteNames {
    static let shown = 2

    /// Names in order, each once. Choose singular or plural wording from this
    /// count, not from the items: a grouped row gives several with one name.
    static func unique(_ names: [String]) -> [String] {
        names.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
    }

    static func list(_ names: [String]) -> String {
        let unique = unique(names)
        guard unique.count > shown else { return ListFormatter.localizedString(byJoining: unique) }
        let first = unique[0]
        let second = unique[1]
        let more = unique.count - shown
        return String(localized: "\(first), \(second) and \(more) more")
    }
}
