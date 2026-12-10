import Foundation

/// Text normalization for TTS (F-4).
///
/// Swift port of Speak11's normalize.py (reference/normalize.py):
/// source detection → format-specific front-end → shared back-end.
/// Parity-tested against the reference implementation (T-4).
///
/// Intentional deviations from the reference (documented per T-4):
/// - No ftfy mojibake repair in the PDF front-end (clipboard text on
///   modern macOS is valid UTF-8; ftfy has no Swift equivalent).
/// - LaTeX accent handling uses the reference's fallback table rather
///   than pylatexenc.
/// - `Options.standard` (what the app speaks) differs from the reference in
///   three ways, each of which `Options.reference` switches back off so the
///   parity fixtures still compare byte-for-byte:
///   1. Bare-number citation stripping ("forests11.", "warming.1,2 The")
///      only runs when the text actually shows superscript-style citations.
///      The reference applies it to everything, which silently deletes real
///      numbers from ordinary prose ("base64." → "base."). Its mid-sentence
///      rule ("study 4 that" → "study that") never runs: no context makes
///      it safe ("Claude 4 is" → "Claude is", "affects 4 of the 7 regions").
///   2. Invisible and unspeakable scalars (object-replacement U+FFFC,
///      zero-width and bidi controls, private-use icon glyphs) are removed
///      for every front-end, not only PDF text.
///   3. List structure is kept: ordered-list numbers are spoken, each item
///      ends as its own sentence, and divider lines ("---", "* * *") go.
public enum Normalizer {
    public enum Frontend: String {
        case latex, markdown, pdf
    }

    public static func detectFrontend(_ text: String) -> Frontend {
        if isLatex(text) { return .latex }
        if isMarkdown(text) { return .markdown }
        return .pdf
    }

    /// Behaviour switches. `standard` is what the app uses; `reference`
    /// reproduces normalize.py exactly (parity tests).
    public struct Options: Sendable, Equatable {
        public enum CitationStripping: Sendable, Equatable {
            /// Strip bare-number citations only when the text shows that
            /// citation style (see `hasSuperscriptCitationStyle`), and even
            /// then never the ambiguous mid-sentence shape.
            case auto
            /// Reference behaviour: always strip.
            case always
            /// Never strip bare numbers.
            case never
        }

        public var citationStripping: CitationStripping
        public var stripUnspeakableScalars: Bool
        public var keepListStructure: Bool

        public init(citationStripping: CitationStripping = .auto,
                    stripUnspeakableScalars: Bool = true,
                    keepListStructure: Bool = true) {
            self.citationStripping = citationStripping
            self.stripUnspeakableScalars = stripUnspeakableScalars
            self.keepListStructure = keepListStructure
        }

        public static let standard = Options()
        public static let reference = Options(
            citationStripping: .always,
            stripUnspeakableScalars: false,
            keepListStructure: false)
    }

    /// Which bare-number citation rules run (see `Options.CitationStripping`).
    enum BareCitationRules: Sendable, Equatable {
        /// None: every bare number is content.
        case off
        /// The text shows superscript citations: strip the unambiguous
        /// shapes (glued to a word, after a period, before punctuation).
        case evident
        /// normalize.py behaviour, including the mid-sentence rule.
        case reference
    }

    /// Full pipeline: front-end + shared back-end phases 0/A/B/C/D.
    public static func normalize(_ text: String, options: Options = .standard) -> String {
        let input = options.stripUnspeakableScalars ? removingUnspeakableScalars(text) : text
        let citations: BareCitationRules
        switch options.citationStripping {
        case .always: citations = .reference
        case .never: citations = .off
        case .auto: citations = hasSuperscriptCitationStyle(input) ? .evident : .off
        }

        let frontend = detectFrontend(input)
        var t: String
        switch frontend {
        case .latex:
            t = frontendLatex(input)
        case .markdown:
            t = frontendMarkdown(input, keepListStructure: options.keepListStructure)
        case .pdf:
            t = frontendPDF(input,
                            citations: citations,
                            keepListStructure: options.keepListStructure)
        }
        t = phase0(t)
        t = phaseA(t, citations: citations)
        t = phaseB(t)
        t = phaseC(t)
        t = phaseD(t)
        return t
    }
}
