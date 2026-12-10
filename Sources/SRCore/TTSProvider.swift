import Foundation

/// A voice offered by a provider.
public struct Voice: Hashable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

/// Per-voice synthesis settings (ElevenLabs semantics; local providers ignore
/// what they don't support). API speed is intentionally absent: sr pins it at
/// 1.0 and applies rate client-side (F-8), so cached audio stays speed-agnostic.
public struct VoiceSettings: Hashable, Sendable {
    public var stability: Double
    public var similarityBoost: Double
    public var style: Double
    public var useSpeakerBoost: Bool

    public init(stability: Double = 0.5,
                similarityBoost: Double = 0.75,
                style: Double = 0.0,
                useSpeakerBoost: Bool = true) {
        self.stability = stability
        self.similarityBoost = similarityBoost
        self.style = style
        self.useSpeakerBoost = useSpeakerBoost
    }
}

/// Result of synthesizing one chunk of text.
public struct SynthesisResult: Sendable {
    /// Complete encoded audio (MP3 for ElevenLabs, WAV for Kokoro).
    public let audio: Data
    /// Provider-side generation identifier, when the provider retains
    /// history (feeds the history janitor, P-6). Nil for local providers.
    public let remoteHistoryItemID: String?
    /// Exact billed credits from the provider (`character-cost` header),
    /// feeding the cost ledger (C-1/C-2). Nil for local providers.
    public let billedCharacters: Int?

    public init(audio: Data, remoteHistoryItemID: String? = nil, billedCharacters: Int? = nil) {
        self.audio = audio
        self.remoteHistoryItemID = remoteHistoryItemID
        self.billedCharacters = billedCharacters
    }
}

public enum TTSError: Error, Sendable {
    case missingAPIKey
    case http(status: Int, body: String?)
    /// A billed HTTP-200 response whose body was not decodable audio. Carry
    /// provider metadata so cost accounting and optional history deletion
    /// still happen before fallback/failure handling.
    case invalidAudio(historyItemID: String?, billedCharacters: Int?)
    case network(underlying: String)
    /// The engine is healthy but produced no usable audio for THIS text
    /// (nothing pronounceable, or a one-off generation error). `reason` is a
    /// content-free code such as `no_audio` or an exception class name.
    /// The pipeline skips the fragment instead of stopping the read.
    case generationFailed(reason: String)
    case budgetExceeded
    case cancelled

    /// Reason reported when the model yields zero audio for a text.
    public static let noAudioReason = "no_audio"

    /// Errors that should trigger cloud→local fallback in Auto mode.
    public var isFallbackTrigger: Bool {
        switch self {
        case .http(let status, _): return status == 429 || status >= 500
        case .invalidAudio: return true
        case .network: return true
        case .missingAPIKey: return true
        case .generationFailed, .budgetExceeded, .cancelled: return false
        }
    }
}

/// Provider abstraction (F-3). One sentence/chunk in, complete audio out.
/// Fast start comes from sentence-level chunking upstream, not from
/// intra-chunk streaming — chunks are a few seconds of audio each.
public protocol TTSProvider: Sendable {
    var id: String { get }
    var isLocal: Bool { get }
    /// Estimated credits per input character (0.5 for Turbo/Flash cloud models,
    /// 1.0 for flagship cloud models, 0 for local models).
    var creditMultiplier: Double { get }
    /// Cache-relevant output format tag when non-default; nil keeps default keys.
    var cacheOutputFormat: String? { get }
    func voices() async throws -> [Voice]
    func synthesize(text: String, voiceID: String, settings: VoiceSettings) async throws -> SynthesisResult
    /// Optional context-aware synthesis: `previousText` passes trailing text
    /// from the already-approved preceding chunk for prosodic continuity (free
    /// on ElevenLabs — 0 extra credits, never sends future unsent text).
    func synthesize(
        text: String,
        voiceID: String,
        settings: VoiceSettings,
        previousText: String?
    ) async throws -> SynthesisResult
}

public extension TTSProvider {
    var creditMultiplier: Double { isLocal ? 0.0 : 1.0 }
    var cacheOutputFormat: String? { nil }

    func synthesize(
        text: String,
        voiceID: String,
        settings: VoiceSettings,
        previousText: String?
    ) async throws -> SynthesisResult {
        try await synthesize(text: text, voiceID: voiceID, settings: settings)
    }
}

// Error payloads can contain provider-echoed text, URLs, or history IDs.
// Only these fixed categories and numeric HTTP status codes may enter logs.
extension TTSError {
    public var logCategory: String {
        switch self {
        case .missingAPIKey: return "missing_api_key"
        case .http(let status, _): return "http_\(status)"
        case .invalidAudio: return "invalid_audio"
        case .network: return "network"
        case .generationFailed: return "generation_failed"
        case .budgetExceeded: return "budget_exceeded"
        case .cancelled: return "cancelled"
        }
    }
}
