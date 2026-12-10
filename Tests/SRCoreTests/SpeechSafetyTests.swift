import Testing
@testable import SRCore

// Regression tests for three reported failures:
//   1. a stray character at the edge of a selection stopped the whole read,
//   2. a long read stopped midway on an unpronounceable fragment,
//   3. numbers were silently dropped from ordinary prose.
// No Foundation import here — see FixtureLoader.swift.

@Suite struct NumberPreservationTests {
    @Test(arguments: [
        "Claude 4 is the latest model.",
        "We shipped 3 of the 12 features last quarter.",
        "She is 34 and he is 36.",
        "Give me 5 or 6 examples.",
        "The iPhone 16 has a new chip.",
        "It took him 15 to finish.",
        "We used base64, then gzip.",
        "After covid19, things changed.",
        "About 30 of the users left.",
        "The answer is 42.",
    ])
    func ordinaryProseKeepsItsNumbers(sentence: String) {
        #expect(Normalizer.normalize(sentence) == sentence)
    }

    @Test func oneGluedRangeAndIdentifiersAreNotCitationEvidence() {
        let tech = "We encode with base64, hash with sha256, and ship phase1-3 before the catch22 hits. Claude 4 is faster."
        #expect(!Normalizer.hasSuperscriptCitationStyle(tech))
        #expect(Normalizer.normalize(tech) == tech)
    }

    @Test func bracketCitationsGoButRealNumbersStay() {
        let wiki = "Apollo 11 was the first crewed landing.[1] The crew of 3 that flew it returned on July 24.[2][3]"
        #expect(Normalizer.normalize(wiki)
            == "Apollo 11 was the first crewed landing. The crew of 3 that flew it returned on July 24.")
    }

    @Test func superscriptCitationsAreStillStrippedWhenTheStyleIsEvident() {
        let paper = "Deforestation threatens tropical forests11. Climate models predict warming.1,2 The consensus is robust 5 ."
        #expect(Normalizer.hasSuperscriptCitationStyle(paper))
        #expect(Normalizer.normalize(paper)
            == "Deforestation threatens tropical forests. Climate models predict warming. The consensus is robust.")
    }

    /// Even in a paper, a number between a word and "of"/"is"/"that" is
    /// content far more often than a citation.
    @Test func realNumbersSurviveInsideAPaper() {
        let paper = "Forests store vast amounts of carbon11,12. Recent estimates suggest the sink is weakening.13 "
            + "The trend was first reported in 2019 and affects 4 of the 7 regions studied."
        #expect(Normalizer.hasSuperscriptCitationStyle(paper))
        #expect(Normalizer.normalize(paper)
            == "Forests store vast amounts of carbon. Recent estimates suggest the sink is weakening. "
            + "The trend was first reported in 2019 and affects 4 of the 7 regions studied.")
    }

    @Test func citationStrippingCanBeForcedOnOrOff() {
        let sentence = "Claude 4 is the latest model."
        #expect(Normalizer.normalize(sentence, options: .reference) == "Claude is the latest model.")
        let paper = "Deforestation threatens tropical forests11. Climate models predict warming.1,2 The consensus is robust 5 ."
        let kept = Normalizer.normalize(paper, options: .init(citationStripping: .never))
        #expect(kept.contains("forests11."))
        #expect(kept.contains("robust 5."))
    }
}

@Suite struct UnspeakableTextTests {
    @Test func objectReplacementAndInvisibleScalarsAreRemoved() {
        #expect(Normalizer.normalize("First sentence here.\n\u{FFFC}") == "First sentence here.")
        #expect(Normalizer.normalize("zero\u{200B}width and soft\u{00AD}hyphen \u{E000}icon")
            == "zerowidth and softhyphen icon")
        // Unicode line separators keep sentences apart instead of vanishing.
        #expect(Normalizer.normalize("First line.\u{2028}Second line.") == "First line.\nSecond line.")
    }

    /// Soft line breaks (slides, word processors) and page breaks arrive as
    /// control characters; dropping them would glue two words together.
    @Test func lineBreakingControlCharactersStillSeparateWords() {
        #expect(Normalizer.normalize("first line\u{0B}second line") == "first line second line")
        #expect(Normalizer.normalize("The page ends here.\u{0C}The next page starts.")
            == "The page ends here.\nThe next page starts.")
        #expect(Normalizer.normalize("cell one\u{1F}cell two") == "cell one cell two")
    }

    @Test func plainASCIIIsUntouchedByTheScalarFilter() {
        let text = "Plain ASCII, with tabs\tand\nnewlines."
        #expect(Normalizer.removingUnspeakableScalars(text) == text)
    }

    @Test func invisibleScalarsAreRemovedForMarkdownToo() {
        let markdown = "# Heading\n\nSome **bold** text with a stray \u{FFFC} object.\n"
        #expect(Normalizer.detectFrontend(markdown) == .markdown)
        #expect(!Normalizer.normalize(markdown).unicodeScalars.contains("\u{FFFC}"))
    }

    @Test func dividerLinesAreDropped() {
        for divider in ["---", "-----", "* * *", "***", "___", "===", "\u{2022} \u{2022} \u{2022}", "\u{2014}\u{2014}\u{2014}"] {
            let text = "First paragraph ends here.\n\n\(divider)\n\nSecond paragraph starts here."
            #expect(Normalizer.normalize(text)
                == "First paragraph ends here.\n\nSecond paragraph starts here.",
                "divider \(divider) should be dropped")
        }
    }

    @Test func aLoneOperatorLineIsNotADivider() {
        // Equations copied from PDFs break one symbol per line.
        #expect(Normalizer.normalize("E\n=\nmc") == "E equals mc")
    }
}

@Suite struct ListStructureTests {
    @Test func orderedListNumbersAreSpokenAndItemsStaySeparate() {
        let list = "Steps:\n1. Open the app\n2. Press the key\n3. Listen"
        #expect(Normalizer.normalize(list) == "Steps:\n1. Open the app.\n2. Press the key.\n3. Listen")
        let chunks = Chunker.split(Normalizer.normalize(list)).map(\.text)
        #expect(chunks == ["Steps: 1. Open the app.", "2. Press the key.", "3. Listen"])
    }

    @Test func aListUnderAHeadingWithoutPunctuationIsStillAList() {
        #expect(Normalizer.normalize("Steps\n1. Open the app\n2. Press the key\n3. Listen")
            == "Steps.\n1. Open the app.\n2. Press the key.\n3. Listen")
        #expect(Normalizer.normalize("Things to do\n- buy milk\n- call home")
            == "Things to do.\nbuy milk.\ncall home")
    }

    @Test func bulletItemsBecomeSentences() {
        let list = "Here is the plan:\n\n\u{2022} Ship the fix\n\u{2022} Write the tests\n\u{2022} Tell the team"
        let chunks = Chunker.split(Normalizer.normalize(list)).map(\.text)
        #expect(chunks == ["Here is the plan:", "Ship the fix.", "Write the tests.", "Tell the team"])
    }

    @Test func aWrappedLineStartingWithANumberIsNotAListItem() {
        let wrapped = "The total reached a record, as shown in Figure\n12. The next sentence continues here."
        #expect(Normalizer.normalize(wrapped)
            == "The total reached a record, as shown in Figure 12. The next sentence continues here.")
    }

    @Test func markdownListItemsEndAsSentences() {
        let markdown = "# Plan\n\n1. first step\n2. second step\n"
        #expect(Normalizer.detectFrontend(markdown) == .markdown)
        #expect(Normalizer.normalize(markdown).contains("1. first step. 2. second step."))
    }
}

@Suite struct UnspeakableChunkTests {
    @Test(arguments: ["\u{FFFC}", "\u{2022}", "|", "\u{2713}", "* * *", "-- --", "...", "\u{21A9}\u{FE0E}"])
    func aStrayTrailingFragmentNeverBecomesAChunk(junk: String) {
        // The exact shape of the failure: a real paragraph plus one stray
        // character picked up by a triple-click.
        let chunks = Chunker.split("First sentence of the paragraph. Second sentence of it.\n\(junk)")
        #expect(chunks.map(\.text) == ["First sentence of the paragraph.", "Second sentence of it."])
        #expect(chunks.map(\.id) == [0, 1])
    }

    @Test func everyChunkHasSomethingToPronounce() {
        let text = "Intro line.\n\n -- -- \n\nNext section begins here.\n\u{2022}\n|\n* * *"
        let chunks = Chunker.split(text)
        #expect(!chunks.isEmpty)
        #expect(chunks.allSatisfy { Chunker.isSpeakable($0.text) })
    }

    @Test func textWithNothingToPronounceYieldsNoChunks() {
        #expect(Chunker.split("\u{FFFC} \u{2022} | * * *").isEmpty)
    }

    @Test func aSentenceEndingInANumberDoesNotSwallowTheNextOne() {
        let chunks = Chunker.split("The answer is 42. The next sentence stands alone.")
        #expect(chunks.map(\.text) == ["The answer is 42.", "The next sentence stands alone."])
    }
}

@Suite struct SilentAudioTests {
    @Test func placeholderIsASmallValidWAVWithSamples() {
        let wav = SilentAudio.wav()
        #expect(AudioPayloadValidator.isWAV(wav))
        // Above the provider's "header only" limit, so it is never mistaken
        // for the empty audio it stands in for.
        #expect(wav.count > KokoroProvider.emptyWAVByteLimit)
        #expect(wav.count == 44 + 480 * 2)   // 20 ms of 24 kHz 16-bit mono
    }
}

@Suite struct KokoroErrorMappingTests {
    @Test func daemonReasonsAreMadeLogSafe() {
        #expect(KokoroProvider.logSafe("no_audio") == "no_audio")
        #expect(KokoroProvider.logSafe("RuntimeError") == "RuntimeError")
        #expect(KokoroProvider.logSafe("secret text: hello!") == "secret_text__hello_")
        #expect(KokoroProvider.logSafe("") == "unknown")
        #expect(KokoroProvider.logSafe(String(repeating: "x", count: 200)).count == 40)
    }

    @Test func generationFailuresNeverTriggerCloudFallbackLogic() {
        #expect(!TTSError.generationFailed(reason: TTSError.noAudioReason).isFallbackTrigger)
        #expect(TTSError.generationFailed(reason: "RuntimeError").logCategory == "generation_failed")
    }
}
