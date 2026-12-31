import AppKit
import CoreText
import SwiftUI

/// Breaks a recap headline into lines the way the design needs, which SwiftUI's
/// own wrapping can't promise for a sentence it has never seen:
///
/// - the lines come out at similar lengths, so the last is never a stub;
/// - the punchline (the part between `**`) stays on one line;
/// - a headline that would run past the line limit is set one size smaller.
nonisolated enum YearRecapLineBreaker {
    struct Piece: Equatable {
        let text: String
        let isPunchline: Bool
    }

    struct Result: Equatable {
        let lines: [[Piece]]
        /// `true` when the headline only fit at the smaller size.
        let usesSmallSize: Bool
    }

    /// Splits `marked` on `**` into plain text and punchline, and makes the
    /// punchline unbreakable: its spaces become no-break spaces, and a word
    /// joiner follows each hyphen.
    static func pieces(_ marked: String) -> [Piece] {
        marked.components(separatedBy: "**").enumerated().compactMap { index, part in
            guard !part.isEmpty else { return nil }
            let isPunchline = index % 2 == 1
            guard isPunchline else { return Piece(text: joiningSmallKana(in: part), isPunchline: false) }
            var joined = part
                .replacingOccurrences(of: " ", with: "\u{00A0}")
                .replacingOccurrences(of: "-", with: "-\u{2060}")
            // Chinese and Japanese break between any two characters, so a word
            // joiner goes between each pair to keep the punchline in one piece.
            if joined.unicodeScalars.contains(where: isWrittenWithoutSpaces) {
                joined = joined.map(String.init).joined(separator: "\u{2060}")
            }
            return Piece(text: joined, isPunchline: true)
        }
    }

    /// The kana no Japanese line starts with: the small ones, which change the
    /// sound of the one before, and the mark that lengthens it.
    private static let kanaThatNeverStartALine = Set("ぁぃぅぇぉっゃゅょゎァィゥェォッャュョヮヵヶー")

    /// `text` with a word joiner before each of those kana. CoreText would
    /// break before them, and set "キャッシュ" as "キ" and "ャッシュ".
    private static func joiningSmallKana(in text: String) -> String {
        text.reduce(into: "") { joined, character in
            if !joined.isEmpty, kanaThatNeverStartALine.contains(character) { joined += "\u{2060}" }
            joined.append(character)
        }
    }

    static func lines(
        _ marked: String,
        font: NSFont,
        tracking: CGFloat,
        smallFont: NSFont,
        smallTracking: CGFloat,
        width: CGFloat,
        maxLines: Int
    ) -> Result {
        let pieces = pieces(marked)
        let regular = balanced(pieces, font: font, tracking: tracking, width: width)
        // A word too wide for the column at this size is cut in two. The
        // smaller size is there for that as much as for too many lines.
        if regular.count <= maxLines, !hasWordTooWide(pieces, font: font, tracking: tracking, width: width) {
            return Result(lines: regular, usesSmallSize: false)
        }
        return Result(
            lines: balanced(pieces, font: smallFont, tracking: smallTracking, width: width),
            usesSmallSize: true
        )
    }

    /// A Chinese character or Japanese kana. Unicode does not count kana as
    /// ideographs, so they are named by their two blocks.
    private static func isWrittenWithoutSpaces(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.isIdeographic || (0x3040...0x30FF).contains(scalar.value)
    }

    /// A letter of a script that writes words with spaces between them. Chinese
    /// and Japanese have none, and a line may end between any two characters.
    private static func isLetter(_ unit: UInt16) -> Bool {
        guard let scalar = Unicode.Scalar(unit) else { return false }
        return scalar.properties.isAlphabetic && !isWrittenWithoutSpaces(scalar)
    }

    /// Whether some word is wider than the column, so that it could only be
    /// set by cutting it in two. The punchline counts as one word.
    static func hasWordTooWide(_ pieces: [Piece], font: NSFont, tracking: CGFloat, width: CGFloat) -> Bool {
        pieces.map(\.text).joined().split(separator: " ").flatMap(unbreakableRuns(in:)).contains { run in
            NSAttributedString(string: run, attributes: [.font: font, .kern: tracking]).size().width > width
        }
    }

    /// The parts of `word` that no line may end inside. A line may end before
    /// or after any Chinese or Japanese character unless a word joiner is there,
    /// so a sentence with one joined phrase isn't measured as a single word.
    private static func unbreakableRuns(in word: Substring) -> [String] {
        word.reduce(into: [String]()) { runs, character in
            guard let last = runs.last?.last else { return runs.append(String(character)) }
            let isJoined = last == "\u{2060}" || character == "\u{2060}"
            let mayBreak = (String([last, character])).unicodeScalars.contains(where: isWrittenWithoutSpaces)
            if mayBreak, !isJoined {
                runs.append(String(character))
            } else {
                runs[runs.count - 1].append(character)
            }
        }
    }

    /// The fewest lines `width` allows, then the narrowest width that still
    /// gives that many, which evens the lines out.
    static func balanced(_ pieces: [Piece], font: NSFont, tracking: CGFloat, width: CGFloat) -> [[Piece]] {
        let text = pieces.map(\.text).joined()
        guard !text.isEmpty, width > 0 else { return [] }
        let attributed = NSAttributedString(string: text, attributes: [.font: font, .kern: tracking])
        let typesetter = CTTypesetterCreateWithAttributedString(attributed)
        let length = attributed.length

        func ranges(at width: CGFloat) -> [CFRange] {
            var ranges: [CFRange] = []
            var start = 0
            while start < length {
                let count = max(1, CTTypesetterSuggestLineBreak(typesetter, start, Double(width)))
                ranges.append(CFRange(location: start, length: count))
                start += count
            }
            return ranges
        }

        // A long word can be cut in two and the line count stay the same, as
        // "Procrastinat" and "ing already?" did. A width that does that is
        // never the better one.
        let characters = Array(text.utf16)
        func splitsWord(_ ranges: [CFRange]) -> Bool {
            ranges.dropLast().contains { range in
                let end = range.location + range.length
                guard end > 0, end < characters.count else { return false }
                return isLetter(characters[end - 1]) && isLetter(characters[end])
            }
        }

        var best = ranges(at: width)
        if best.count > 1 {
            var low = width / CGFloat(best.count) * 0.6
            var high = width
            for _ in 0..<14 {
                let middle = (low + high) / 2
                let attempt = ranges(at: middle)
                if attempt.count <= best.count, !splitsWord(attempt) {
                    high = middle
                    best = attempt
                } else {
                    low = middle
                }
            }
        }

        // Which characters belong to the punchline, in UTF-16 units like the ranges.
        var punchline: [NSRange] = []
        var offset = 0
        for piece in pieces {
            let count = (piece.text as NSString).length
            if piece.isPunchline { punchline.append(NSRange(location: offset, length: count)) }
            offset += count
        }

        let string = text as NSString
        return best.map { range in
            var line: [Piece] = []
            var cursor = range.location
            let end = range.location + range.length
            while cursor < end {
                let inPunchline = punchline.first { NSLocationInRange(cursor, $0) }
                let stop: Int
                if let inPunchline {
                    stop = min(end, NSMaxRange(inPunchline))
                } else {
                    stop = min(end, punchline.map(\.location).filter { $0 > cursor }.min() ?? end)
                }
                line.append(Piece(
                    text: string.substring(with: NSRange(location: cursor, length: stop - cursor)),
                    isPunchline: inPunchline != nil
                ))
                cursor = stop
            }
            return trimmingTrailingSpace(line)
        }
    }

    private static func trimmingTrailingSpace(_ line: [Piece]) -> [Piece] {
        guard let last = line.last else { return line }
        var text = last.text
        while text.last == " " || text.last == "\n" { text.removeLast() }
        var line = line
        line.removeLast()
        if !text.isEmpty { line.append(Piece(text: text, isPunchline: last.isPunchline)) }
        return line
    }
}

extension YearRecapHeadline {
    struct ShownPiece {
        let text: String
        let isPunchline: Bool
        let isShown: Bool
    }

    /// The lines with each piece cut where the typing has reached. What is not
    /// typed yet is still set, in no colour, so every line keeps its place.
    static func splitting(_ lines: [[YearRecapLineBreaker.Piece]], shownCharacters reveal: Double) -> [[ShownPiece]] {
        let total = lines.reduce(0) { $0 + $1.reduce(0) { $0 + $1.text.count } }
        var remaining = reveal >= 1 ? total : Int((Double(total) * max(0, reveal)).rounded())
        return lines.map { line in
            line.flatMap { piece -> [ShownPiece] in
                let count = piece.text.count
                let take = min(count, remaining)
                remaining -= take
                if take == count { return [ShownPiece(text: piece.text, isPunchline: piece.isPunchline, isShown: true)] }
                let cut = piece.text.index(piece.text.startIndex, offsetBy: take)
                var parts: [ShownPiece] = []
                if take > 0 {
                    parts.append(ShownPiece(text: String(piece.text[..<cut]), isPunchline: piece.isPunchline, isShown: true))
                }
                parts.append(ShownPiece(text: String(piece.text[cut...]), isPunchline: piece.isPunchline, isShown: false))
                return parts
            }
        }
    }
}

/// A headline that types itself in as `reveal` animates from 0 to 1.
struct YearRecapTypedHeadline: View, Animatable {
    let marked: String
    let style: AppStyle.TextStyle
    let smallStyle: AppStyle.TextStyle
    let width: CGFloat
    var reveal: Double

    var animatableData: Double {
        get { reveal }
        set { reveal = newValue }
    }

    var body: some View {
        YearRecapHeadline(marked: marked, style: style, smallStyle: smallStyle, width: width, reveal: reveal)
    }
}

/// A whole number that counts up to `total` as `progress` animates from 0 to 1.
///
/// The animation moves `progress`, and the number is worked out from it on
/// every frame. Animating the number itself would run it straight from 0 to
/// the total at one speed, whatever pace it was meant to keep.
struct YearRecapCountingText: View, Animatable {
    var progress: Double
    let total: Double
    /// The number showing at a given progress. `nil` counts at the
    /// animation's own pace.
    var pacing: YearRecapCountPacing?
    /// How far the screen is into leaving, 0 to 1. The number runs back down
    /// to nothing, quickly at first.
    var leaving: Double = 0
    let style: AppStyle.TextStyle

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        let counted = pacing.map { $0.value(at: progress * $0.duration) } ?? total * progress
        let value = counted * (1 - leaving) * (1 - leaving)
        Text(verbatim: leaving >= 1 ? " " : Int(value.rounded()).formatted(.number.grouping(.never)))
            .font(style)
    }
}

/// A recap headline: grey, with its punchline in full ink, on balanced lines.
struct YearRecapHeadline: View {
    /// The sentence, with `**` on each side of the punchline.
    let marked: String
    let style: AppStyle.TextStyle
    let smallStyle: AppStyle.TextStyle
    let width: CGFloat
    /// How much of the sentence shows, 0 to 1, for typing it in. The lines are
    /// broken for the whole sentence either way, so nothing moves as it types.
    var reveal: Double = 1

    @Environment(\.layoutDirection) private var layoutDirection

    var body: some View {
        let localization = Bundle.main.preferredLocalizations.first
        let result = YearRecapLineBreaker.lines(
            marked,
            font: AppFonts.pixelNSFont(size: style.size, localization: localization),
            tracking: style.tracking,
            smallFont: AppFonts.pixelNSFont(size: smallStyle.size, localization: localization),
            smallTracking: smallStyle.tracking,
            width: width,
            maxLines: AppStyle.Recap.headlineMaxLines
        )
        let used = result.usesSmallSize ? smallStyle : style
        // Where the pixel face can't set the language, the headline is in the
        // interface font, and its figures are SF Rounded like any other.
        let usesPixel = AppFonts.usesPixel(for: localization)
        let shown = Self.splitting(result.lines, shownCharacters: reveal)
        // A line of Arabic that begins with a Latin name, such as "Purge",
        // would be laid out left to right and leave its full stop at the wrong
        // end. A right-to-left mark at the start of each line settles it.
        let lineStart = layoutDirection == .rightToLeft ? "\u{200F}" : ""
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(shown.enumerated()), id: \.offset) { _, line in
                line.reduce(Text(verbatim: lineStart)) { text, piece in
                    let part = usesPixel
                        ? Text(verbatim: piece.text).font(used)
                        : Text(figures: piece.text, style: used)
                    let color = piece.isPunchline ? AppColors.Recap.ink : AppColors.Recap.secondary
                    return text + part.foregroundColor(piece.isShown ? color : .clear)
                }
                .lineLimit(1)
                .fixedSize()
                .frame(height: used.size * AppStyle.Recap.headlineLineHeight, alignment: .center)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(marked.replacingOccurrences(of: "**", with: ""))
        .accessibilityAddTraits(.isHeader)
    }
}
