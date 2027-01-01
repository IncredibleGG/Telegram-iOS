import Foundation
import TinyLID

/// tinylid with Silero VAD: which language someone speaks. Only the speech is listened to, not the music, noise or
/// silence around it, which tinylid would have an opinion about too. One queue at a time.
final class LuminaSpeechListener {
    /// tinylid looks at no more than this.
    static let window = 30 * LuminaSpeechRecognizer.sampleRate
    /// The recording is searched for speech in pieces of this length, until there is enough.
    private static let piece = 60 * LuminaSpeechRecognizer.sampleRate

    private let handle: OpaquePointer
    private let labels: [String]

    /// Nil when one of the files isn't what it should be. The bytes are copied.
    init?(languageIdentifier: Data, voiceActivity: Data) {
        let handle: OpaquePointer? = languageIdentifier.withUnsafeBytes { bytes in
            return tinylid_load(bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count)
        }
        guard let handle else {
            return nil
        }
        let status = voiceActivity.withUnsafeBytes { bytes in
            return tinylid_set_vad(handle, bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count)
        }
        guard status == 0 else {
            tinylid_free(handle)
            return nil
        }
        self.handle = handle
        self.labels = (0 ..< tinylid_num_languages(handle)).map { index in
            return tinylid_language(handle, index).map { String(cString: $0) } ?? ""
        }
    }

    deinit {
        tinylid_free(self.handle)
    }

    /// The first 30 s of speech in `samples` (16 kHz mono).
    func speech(in samples: [Float]) -> [Float] {
        var result: [Float] = []
        var offset = 0
        while offset < samples.count && result.count < LuminaSpeechListener.window {
            let end = min(offset + LuminaSpeechListener.piece, samples.count)
            let found = samples[offset ..< end].withUnsafeBufferPointer { input -> [Float] in
                return [Float](unsafeUninitializedCapacity: input.count) { output, count in
                    count = max(0, Int(tinylid_speech(self.handle, input.baseAddress, input.count, output.baseAddress)))
                }
            }
            result += found
            offset = end
        }
        return Array(result.prefix(LuminaSpeechListener.window))
    }

    /// How likely `speech` is in each language, by tinylid's label.
    func languages(of speech: [Float]) -> [String: Double] {
        var probabilities = [Float](repeating: 0.0, count: self.labels.count)
        // Not padded to 30 s (`exact`): as right, and eight times faster.
        guard !speech.isEmpty, tinylid_predict(self.handle, speech, speech.count, UInt32(LuminaSpeechRecognizer.sampleRate), 0, &probabilities) == 0 else {
            return [:]
        }
        var result: [String: Double] = [:]
        for (label, probability) in zip(self.labels, probabilities) where !label.isEmpty {
            result[label] = Double(probability)
        }
        return result
    }
}
