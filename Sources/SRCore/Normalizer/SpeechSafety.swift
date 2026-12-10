import Foundation

// Deviations from the reference that keep real content speakable (see the
// header of Normalizer.swift). Nothing here runs under `Options.reference`.
extension Normalizer {
    // MARK: - Unspeakable scalars

    /// Remove scalars that carry no speech and that TTS engines either choke
    /// on or turn into a lone unspeakable "sentence": the object-replacement
    /// character Accessibility puts where a page has an image or button,
    /// zero-width and bidi controls, soft hyphens, private-use icon-font
    /// glyphs, and stray control characters. Characters that separate lines
    /// (Unicode line and paragraph separators, vertical tab, form feed)
    /// become newlines so words and sentences stay apart.
    static func removingUnspeakableScalars(_ text: String) -> String {
        // Fast path: plain ASCII without control characters is untouched.
        if text.utf8.allSatisfy({ $0 < 0x80 && ($0 >= 0x20 || $0 == 0x0A || $0 == 0x09 || $0 == 0x0D) && $0 != 0x7F }) {
            return text
        }
        var out = String.UnicodeScalarView()
        out.reserveCapacity(text.unicodeScalars.count)
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x09, 0x0A, 0x0D:
                out.append(scalar)
            case 0x85, 0x2028,                      // next line, line separator
                 0x0B, 0x0C, 0x1C...0x1F:           // vertical tab (soft line break in
                out.append("\n")                    // slides and documents), form feed
                                                    // (PDF page break), separators
            case 0x2029:                            // paragraph separator
                out.append("\n"); out.append("\n")
            case 0x00...0x1F, 0x7F...0x9F:          // C0/C1 controls
                continue
            case 0x00AD,                            // soft hyphen
                 0x200B...0x200F,                   // zero-width, LRM/RLM
                 0x202A...0x202E,                   // bidi embeddings/overrides
                 0x2060...0x2064,                   // word joiner, invisible operators
                 0x2066...0x2069,                   // bidi isolates
                 0xFEFF,                            // BOM / zero-width no-break space
                 0xFFF9...0xFFFD,                   // annotations, object replacement, U+FFFD
                 0xE000...0xF8FF,                   // private use (icon fonts)
                 0xF0000...0xFFFFD, 0x100000...0x10FFFD:
                continue
            default:
                out.append(scalar)
            }
        }
        return String(out)
    }

    // MARK: - Citation-style detection

    static let gluedMultiCitation =
        "(?<=[a-z]{4})\\d+(?:\\s*[,\u{2013}\u{2014}-]\\s*\\d+)+(?=[\\s.,;:?!'\")\\]]|$)"
    private static let postPeriodCitation =
        "(?<=[a-z]{4})\\.\\d{1,3}(?:\\s*[,\u{2013}\u{2014}-]\\s*\\d{1,3})*(?=\\s+[A-Z])"
    private static let spacedCitation =
        #"(?<=[a-z]) \d{1,3}(?:\s*,\s*\d{1,3})*(?= [.,;:?!])"#
    private static let etAlCitation = #"(?<=et al\.)\d+"#

    /// Does this text use bare superscript-style citations? Only then is it
    /// safe to treat a stray number next to a word as a citation rather than
    /// content.
    ///
    /// The bar is deliberately high — at least two shapes that ordinary
    /// writing almost never produces ("carbon11,12", "sinks13–15",
    /// "weakening.13 The", "estimates 2 .", "et al.12"). A lone glued number
    /// proves nothing ("base64.", "covid19,"), and the costs are lopsided: a
    /// citation number read aloud is a small annoyance, a deleted real number
    /// silently changes what the text says.
    ///
    /// Bracket citations ("[12]") and author-year citations are deliberately
    /// NOT evidence: a document that cites that way does not also cite with
    /// bare numbers, so its bare numbers are real.
    static func hasSuperscriptCitationStyle(_ text: String) -> Bool {
        guard text.utf8.contains(where: { $0 >= 0x30 && $0 <= 0x39 }) else { return false }
        var evidence = 0
        for pattern in [gluedMultiCitation, postPeriodCitation, spacedCitation, etAlCitation] {
            evidence += text.allMatches(pattern).count
            if evidence >= 2 { return true }
        }
        return false
    }

    // MARK: - List structure (plain-text front-end)

    private static let orderedItemPattern = #"^\s*(\d{1,3})[.)]\s+(\S.*)$"#
    private static let unicodeBulletPattern =
        "^\\s*[\u{2022}\u{2023}\u{25e6}\u{2043}\u{2219}\u{25aa}\u{25cf}\u{25cb}\u{25a0}]\\s*(.*)$"
    private static let asciiBulletPattern = #"^\s*[-*]\s+(\S.*)$"#
    /// Three or more of the same divider character (optionally spaced), or a
    /// lone bullet/pipe left behind by a selection that ran one element long.
    private static let dividerLinePattern =
        "^\\s*(?:([-\u{2013}\u{2014}_=*~#\u{2022}\u{00b7}])(?:\\s*\\1){2,}|[\u{2022}\u{2023}\u{25e6}\u{2043}\u{2219}\u{25aa}\u{25cf}\u{25cb}\u{25a0}|])\\s*$"

    private static func endsSentence(_ line: String) -> Bool {
        var trimmed = Substring(line)
        while let last = trimmed.last, last.isWhitespace || "\"')]\u{201d}\u{2019}".contains(last) {
            trimmed = trimmed.dropLast()
        }
        guard let last = trimmed.last else { return true }
        return ".!?:;,".contains(last)
    }

    /// Runs before line re-joining, while list items are still one per line.
    ///
    /// - Divider lines are dropped (they have nothing to say).
    /// - Bullet markers are removed and ordered-list numbers kept, and the
    ///   line before each item is closed with a period when it has no end
    ///   punctuation, so every item is spoken as its own sentence instead of
    ///   "Open the app 2. Press the key 3."
    ///
    /// A number at the start of a hard-wrapped prose line ("…in Figure\n12.
    /// The next…") is not a list item: an item must follow a finished
    /// sentence, a blank line, or the previous item in sequence — or be
    /// followed by the next item ("Steps\n1. Open\n2. Press").
    static func structuringLists(_ text: String) -> String {
        guard text.contains("\n") || text.containsMatch(orderedItemPattern)
                || text.containsMatch(dividerLinePattern) || text.containsMatch(unicodeBulletPattern)
        else { return text }

        var out: [String] = []
        var lastNonEmpty: Int?          // index into `out`
        var previousWasBlank = true
        var lastItemNumber: Int?
        var previousWasListItem = false

        func closePreviousLine() {
            guard let index = lastNonEmpty, !endsSentence(out[index]) else { return }
            out[index] += "."
        }

        let lines = text.components(separatedBy: "\n")

        /// The next non-blank line after `index`, if any.
        func nextContentLine(after index: Int) -> String? {
            lines[(index + 1)...].first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        }

        for (lineIndex, line) in lines.enumerated() {
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                out.append(line)
                previousWasBlank = true
                continue
            }
            if line.containsMatch(dividerLinePattern) {
                // Keep the paragraph break a divider implies.
                out.append("")
                previousWasBlank = true
                previousWasListItem = false
                continue
            }

            let follows = previousWasBlank || lastNonEmpty.map { endsSentence(out[$0]) } ?? true
            var emitted: String?
            var isItem = false

            if let match = line.firstMatch(orderedItemPattern),
               let number = Int(match[1] ?? "") {
                let sequential = lastItemNumber.map { number == $0 + 1 } ?? false
                let startsRun = nextContentLine(after: lineIndex)
                    .flatMap { $0.firstMatch(orderedItemPattern) }
                    .flatMap { Int($0[1] ?? "") } == number + 1
                if follows || sequential || startsRun {
                    closePreviousLine()
                    emitted = "\(number). " + (match[2] ?? "")
                    lastItemNumber = number
                    isItem = true
                }
            } else if let match = line.firstMatch(unicodeBulletPattern) {
                closePreviousLine()
                emitted = match[1] ?? ""
                isItem = true
            } else if let match = line.firstMatch(asciiBulletPattern),
                      follows || previousWasListItem
                        || nextContentLine(after: lineIndex)?.containsMatch(asciiBulletPattern) == true {
                closePreviousLine()
                emitted = match[1] ?? ""
                isItem = true
            }

            let text = emitted ?? line
            previousWasBlank = false
            previousWasListItem = isItem
            if text.trimmingCharacters(in: .whitespaces).isEmpty { continue }
            out.append(text)
            lastNonEmpty = out.count - 1
        }
        return out.joined(separator: "\n")
    }

    /// Markdown list items joined into one line: end each item so the
    /// tokenizer does not glue the next item's number onto it.
    static func closingListItem(_ item: String) -> String {
        let trimmed = item.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return trimmed }
        return endsSentence(trimmed) ? trimmed : trimmed + "."
    }
}
