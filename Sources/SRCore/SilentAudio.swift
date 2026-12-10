import Foundation

/// A tiny, valid, silent WAV.
///
/// The playback timeline is strictly ordered: every sentence index must
/// arrive before the read can continue or finish. When a fragment cannot be
/// synthesized and is skipped, this stands in for it so the timeline keeps
/// moving. It is never cached and never billed.
public enum SilentAudio {
    /// 16-bit mono PCM WAV of silence.
    public static func wav(milliseconds: Int = 20, sampleRate: Int = 24_000) -> Data {
        let frames = max(1, sampleRate * max(milliseconds, 1) / 1000)
        let dataBytes = frames * 2
        var data = Data(capacity: 44 + dataBytes)

        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }

        data.append(contentsOf: Array("RIFF".utf8))
        append(UInt32(36 + dataBytes))
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8))
        append(UInt32(16))                    // PCM fmt chunk size
        append(UInt16(1))                     // PCM
        append(UInt16(1))                     // mono
        append(UInt32(sampleRate))
        append(UInt32(sampleRate * 2))        // byte rate
        append(UInt16(2))                     // block align
        append(UInt16(16))                    // bits per sample
        data.append(contentsOf: Array("data".utf8))
        append(UInt32(dataBytes))
        data.append(Data(count: dataBytes))
        return data
    }
}
