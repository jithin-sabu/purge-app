import Foundation

/// How Dev Tools shows the Xcode build folder rows (#480): one card that
/// opens in place, holding the folders whose source folder is gone and the
/// folders whose source folder is still on this Mac as two parts, each with
/// its own checkbox.
typealias XcodeBuildFolderGroup = PartedRowGroup<XcodeBuildFolderPart>

enum XcodeBuildFolderPart: Hashable, CaseIterable {
    /// The folder holding the project file it was built from is gone. The
    /// project itself may still be here, in another checkout.
    case projectGone
    /// The project is still here, or Purge may not look.
    case projectHere
}

/// Claude Code's sessions in the same kind of card (#597): the projects whose
/// folder is gone, then the ones not used lately.
typealias ClaudeCodeSessionGroup = PartedRowGroup<ClaudeCodeSessionScanPolicy.Part>

/// Dev Tools rows drawn as one card in parts. Display only: every row stays its
/// own Dev Tools row, picked and cleaned like any other, so nothing here reaches
/// a deletion gate.
struct PartedRowGroup<RowPart: Hashable & CaseIterable>: Equatable {
    typealias Part = RowPart

    struct Member: Equatable {
        /// The Dev Tools row's id.
        let id: String
        let bytes: Int64
        let isSelected: Bool
        let part: Part
    }

    /// What a click ticks and clears, by row id.
    struct Change: Equatable {
        var select: [String] = []
        var deselect: [String] = []
    }

    /// In the list's order.
    let members: [Member]

    /// Nil when there is nothing to show.
    init?(members: [Member]) {
        guard !members.isEmpty else { return nil }
        self.members = members
    }

    /// The parts that hold a row, gone first.
    var parts: [Part] {
        Part.allCases.filter { !members(in: $0).isEmpty }
    }

    func members(in part: Part) -> [Member] {
        members.filter { $0.part == part }
    }

    var bytes: Int64 { members.reduce(0) { $0 + $1.bytes } }

    func bytes(in part: Part) -> Int64 {
        members(in: part).reduce(0) { $0 + $1.bytes }
    }

    var state: SelectAllTriState { Self.state(of: members) }

    func state(in part: Part) -> SelectAllTriState { Self.state(of: members(in: part)) }

    /// The card's checkbox: ticks every row, or clears them all once all
    /// are ticked.
    func toggled() -> Change { Self.toggle(members) }

    /// A part's checkbox, the same way for its rows alone.
    func toggled(part: Part) -> Change { Self.toggle(members(in: part)) }

    private static func state(of members: [Member]) -> SelectAllTriState {
        let selected = members.count(where: \.isSelected)
        if selected == 0 { return .none }
        return selected == members.count ? .all : .mixed
    }

    private static func toggle(_ members: [Member]) -> Change {
        if !members.isEmpty, members.allSatisfy(\.isSelected) {
            return Change(deselect: members.map(\.id))
        }
        return Change(select: members.filter { !$0.isSelected }.map(\.id))
    }
}

/// One list row of a card in parts. Each is a row of its own in the list, so
/// opening a part inserts rows below it and nothing above moves (#480).
struct PartedCardRow<Part: Hashable & CaseIterable>: Identifiable {
    enum Kind {
        case header
        case part(Part, count: Int, bytes: Int64)
        case tool(DevTool)
        /// The space under the header while the card is closed.
        case footer
    }

    let kind: Kind
    let id: String
    /// The first child of its parent, which gets the elbow.
    var isFirstChild = false
    /// Has its first child right below, so the elbow starts in this row.
    var showsStub = false

    var isHeader: Bool {
        if case .header = kind { return true }
        return false
    }

    var isFooter: Bool {
        if case .footer = kind { return true }
        return false
    }

    /// The card's rows in order: the header and, closed, the footer; open,
    /// each part and the tools of each open part. `prefix` keeps the ids of two
    /// cards apart.
    static func rows(
        prefix: String, tools: [DevTool], isExpanded: Bool, openParts: Set<Part>, part partOf: (DevTool) -> Part
    ) -> [PartedCardRow] {
        let parts = Part.allCases.compactMap { part -> (Part, [DevTool])? in
            let members = tools.filter { partOf($0) == part }
            return members.isEmpty ? nil : (part, members)
        }
        var rows = [PartedCardRow(kind: .header, id: "\(prefix)-header", showsStub: isExpanded && !parts.isEmpty)]
        // Closed, the footer holds the space under the header. Open, the last
        // row's own space already matches the gap above the header, and it
        // takes the card's bottom corners.
        guard isExpanded, !parts.isEmpty else { return rows + [PartedCardRow(kind: .footer, id: "\(prefix)-footer")] }
        for (partIndex, (part, members)) in parts.enumerated() {
            let isOpen = openParts.contains(part)
            rows.append(PartedCardRow(
                kind: .part(part, count: members.count, bytes: members.reduce(0) { $0 + $1.sizeBytes }),
                id: "\(prefix)-part-\(part)",
                isFirstChild: partIndex == 0,
                showsStub: isOpen
            ))
            guard isOpen else { continue }
            for (index, tool) in members.enumerated() {
                rows.append(PartedCardRow(kind: .tool(tool), id: "\(prefix)-folder-\(tool.id)", isFirstChild: index == 0))
            }
        }
        return rows
    }
}
