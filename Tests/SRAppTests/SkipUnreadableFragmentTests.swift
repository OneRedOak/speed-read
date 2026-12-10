import Foundation
import SRCore
import Testing
@testable import sr

/// A local engine that answers per text: audio, "nothing to say", an engine
/// exception, or a transport failure.
private actor ScriptedLocalProvider: TTSProvider {
    enum Behavior {
        case audio
        case nothingToSay
        case engineError(times: Int)      // fail this many attempts, then succeed
        case transportFailure
    }

    nonisolated let id = "scripted-local"
    nonisolated let isLocal = true
    private var behaviors: [String: Behavior]
    private(set) var attempts: [String: Int] = [:]

    init(_ behaviors: [String: Behavior]) {
        self.behaviors = behaviors
    }

    func voices() async throws -> [Voice] { [] }

    func synthesize(text: String, voiceID: String, settings: VoiceSettings) async throws -> SynthesisResult {
        attempts[text, default: 0] += 1
        switch behaviors[text] ?? .audio {
        case .audio:
            return SynthesisResult(audio: Data("audio:\(text)".utf8))
        case .nothingToSay:
            throw TTSError.generationFailed(reason: TTSError.noAudioReason)
        case .engineError(let times):
            if attempts[text, default: 0] <= times {
                throw TTSError.generationFailed(reason: "RuntimeError")
            }
            return SynthesisResult(audio: Data("audio:\(text)".utf8))
        case .transportFailure:
            throw TTSError.network(underlying: "kokoro: daemon unavailable")
        }
    }
}

@MainActor private final class RunRecord {
    var delivered: [Int: Data] = [:]
    var skipped: [Int: String] = [:]
    var failure: TTSError?
    var settled: Int { delivered.count + skipped.count }
}

@Suite @MainActor struct SkipUnreadableFragmentTests {
    private func chunks(_ texts: [String]) -> [Chunk] {
        texts.enumerated().map { Chunk(id: $0.offset, text: $0.element, offset: $0.offset * 10) }
    }

    /// Runs the pipeline until every chunk is settled or it reports failure.
    private func run(
        _ texts: [String],
        provider: ScriptedLocalProvider,
        handleSkips: Bool = true
    ) async throws -> RunRecord {
        let record = RunRecord()
        let pipeline = SynthesisPipeline()
        defer { pipeline.cancel() }
        var callbacks = SynthesisPipeline.Callbacks(
            deliver: { index, audio in record.delivered[index] = audio },
            billed: { _ in },
            historyID: { _ in },
            fellBack: {},
            failed: { error in record.failure = error })
        if handleSkips {
            callbacks.skipped = { index, reason in record.skipped[index] = reason }
        }
        pipeline.run(
            chunks: chunks(texts),
            primary: .init(provider: provider, voiceID: "bm_george", modelID: "kokoro"),
            fallback: nil,
            settings: VoiceSettings(),
            cache: nil,
            callbacks: callbacks)

        let deadline = Date().addingTimeInterval(5)
        while record.failure == nil && record.settled < texts.count && Date() < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        // Let a trailing "nothing was spoken" report land.
        try await Task.sleep(for: .milliseconds(60))
        return record
    }

    /// The reported bug: a triple-click picks up one stray character, which
    /// becomes a final fragment the voice cannot pronounce. The paragraph
    /// must still be read.
    @Test func aTrailingUnreadableFragmentDoesNotStopTheRead() async throws {
        let provider = ScriptedLocalProvider(["\u{FFFC}": .nothingToSay])
        let record = try await run(["One.", "Two.", "Three.", "\u{FFFC}"], provider: provider)

        #expect(record.failure == nil)
        #expect(record.delivered.keys.sorted() == [0, 1, 2])
        #expect(record.skipped == [3: TTSError.noAudioReason])
        // "Nothing to say" is definitive: no point asking the engine twice.
        #expect(await provider.attempts["\u{FFFC}"] == 1)
    }

    /// The other reported bug: a long read hits one bad fragment midway.
    @Test func anUnreadableFragmentMidReadIsSkippedAndTheRestIsRead() async throws {
        let provider = ScriptedLocalProvider(["-- --": .nothingToSay])
        let record = try await run(["One.", "Two.", "-- --", "Four.", "Five."], provider: provider)

        #expect(record.failure == nil)
        #expect(record.delivered.keys.sorted() == [0, 1, 3, 4])
        #expect(record.skipped.keys.sorted() == [2])
    }

    /// Callers that do not handle skips still get an ordered, complete
    /// timeline: a silent placeholder arrives through `deliver`.
    @Test func withoutASkipHandlerASilentPlaceholderFillsTheSlot() async throws {
        let provider = ScriptedLocalProvider(["|": .nothingToSay])
        let record = try await run(["One.", "|", "Three."], provider: provider, handleSkips: false)

        #expect(record.failure == nil)
        #expect(record.delivered.keys.sorted() == [0, 1, 2])
        #expect(record.delivered[1] == SilentAudio.wav())
        #expect(record.delivered[0] == Data("audio:One.".utf8))
    }

    @Test func aOneOffEngineErrorIsRetriedAndThenSpoken() async throws {
        let provider = ScriptedLocalProvider(["Two.": .engineError(times: 1)])
        let record = try await run(["One.", "Two.", "Three."], provider: provider)

        #expect(record.failure == nil)
        #expect(record.skipped.isEmpty)
        #expect(record.delivered[1] == Data("audio:Two.".utf8))
        #expect(await provider.attempts["Two."] == 2)
    }

    @Test func aPersistentEngineErrorOnOneFragmentIsSkipped() async throws {
        let provider = ScriptedLocalProvider(["Two.": .engineError(times: .max)])
        let record = try await run(["One.", "Two.", "Three."], provider: provider)

        #expect(record.failure == nil)
        #expect(record.skipped == [1: "RuntimeError"])
        #expect(record.delivered.keys.sorted() == [0, 2])
    }

    /// A broken engine must not "play" a read of silence.
    @Test func adjacentEngineErrorsStopTheRead() async throws {
        let provider = ScriptedLocalProvider([
            "Two.": .engineError(times: .max),
            "Three.": .engineError(times: .max),
            "Four.": .engineError(times: .max),
        ])
        let record = try await run(["One.", "Two.", "Three.", "Four.", "Five."], provider: provider)

        #expect(record.failure == .generationFailed(reason: "RuntimeError"))
        #expect(record.skipped.keys.sorted() == [1, 2])
    }

    @Test func aSingleFragmentThatFailsIsAnErrorNotASilentSuccess() async throws {
        let provider = ScriptedLocalProvider(["Only.": .engineError(times: .max)])
        let record = try await run(["Only."], provider: provider)
        #expect(record.failure == .generationFailed(reason: "RuntimeError"))
        #expect(record.skipped.isEmpty)
    }

    /// Text the voice cannot pronounce at all (another script, say): every
    /// fragment is skipped, and the read reports that nothing was spoken.
    @Test func aReadWithNothingPronounceableReportsFailure() async throws {
        let provider = ScriptedLocalProvider(["A": .nothingToSay, "B": .nothingToSay])
        let record = try await run(["A", "B"], provider: provider)

        #expect(record.skipped.keys.sorted() == [0, 1])
        #expect(record.failure == .generationFailed(reason: TTSError.noAudioReason))
    }

    /// Skipping is for text the engine cannot say — never for an engine that
    /// cannot be reached.
    @Test func transportFailuresStillStopTheRead() async throws {
        let provider = ScriptedLocalProvider(["Two.": .transportFailure])
        let record = try await run(["One.", "Two.", "Three."], provider: provider)

        #expect(record.failure == .network(underlying: "kokoro: daemon unavailable"))
        #expect(record.skipped.isEmpty)
    }

    @Test func theSilentPlaceholderDecodes() throws {
        let buffer = try #require(PlaybackEngine.decode(SilentAudio.wav()))
        #expect(buffer.frameLength > 0)
        #expect(buffer.format.sampleRate == PlaybackEngine.sampleRate)
    }
}

/// Drives the real audio engine, so it is opt-in (`SR_AUDIO_TESTS=1`): CI
/// runners have no reliable output device. Everything fed is silence.
@Suite @MainActor struct SkippedFragmentPlaybackTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SR_AUDIO_TESTS"] == "1"),
          arguments: [[false, true], [true, false], [false, true, false], [true, true]])
    func aSessionWithSkippedFragmentsPlaysThroughToTheEnd(gaps: [Bool]) async throws {
        let engine = PlaybackEngine()
        var finished = false
        var failure: String?
        engine.onFinished = { finished = true }
        engine.onError = { failure = $0 }

        engine.startSession(totalSentences: gaps.count)
        // Out of order on purpose: the timeline must still append in order.
        for index in gaps.indices.reversed() {
            if gaps[index] {
                engine.feed(index: index, audio: SilentAudio.wav(), isGap: true)
            } else {
                engine.feed(index: index, audio: SilentAudio.wav(milliseconds: 150))
            }
        }

        let deadline = Date().addingTimeInterval(10)
        while !finished && failure == nil && Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(failure == nil)
        #expect(finished, "a read whose fragments were skipped must still finish")
        #expect(engine.state == .idle)
    }
}
