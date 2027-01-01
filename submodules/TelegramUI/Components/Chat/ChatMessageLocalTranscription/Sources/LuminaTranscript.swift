import Foundation
import TelegramCore
import ChatInputDictation
import ChatInputDictationEngine

/// LuminaGram: kept on a message beside the transcript that our own voice-to-text made for it (derived data, on this
/// device only).
public struct LuminaTranscript: Codable, Equatable {
    /// Who wrote it (`LuminaSettings.sttEngine`).
    public var engine: String
    /// Its translation stands under it, in the same text.
    public var hasTranslation: Bool

    public init(engine: String, hasTranslation: Bool) {
        self.engine = engine
        self.hasTranslation = hasTranslation
    }

    private static let key = "lumina.transcript"

    /// A message's derived data, `data`, with what belongs to this transcript in place of what belonged to another one:
    /// our mark, and the official on-device transcription's own, whose word times the bubble follows while the message
    /// plays. `words`: nil leaves the times as they are (the same transcript, now with its translation).
    public func stored(in data: [String: EngineCodableEntry], words: [TinyASRWord]?) -> [String: EngineCodableEntry] {
        var data = data
        data[LuminaTranscript.key] = EngineCodableEntry(self)
        data[LocalMessageTranscription.markKey] = EngineCodableEntry(LocalTranscriptionMark())
        data[LocalMessageTranscription.failureKey] = nil
        if let words {
            data[LocalMessageTranscription.wordTimingsKey] = words.isEmpty ? nil : EngineCodableEntry(TranscriptionWordTimings(words: words))
        }
        return data
    }

    /// Nil when the message's transcript, if it has one, isn't ours.
    public static func of(_ message: EngineMessage) -> LuminaTranscript? {
        guard LocalMessageTranscription.isMadeOnDevice(message) else {
            return nil
        }
        for attribute in message.attributes {
            if let attribute = attribute as? DerivedDataMessageAttribute {
                return attribute.data[LuminaTranscript.key]?.get(LuminaTranscript.self)
            }
        }
        return nil
    }
}
