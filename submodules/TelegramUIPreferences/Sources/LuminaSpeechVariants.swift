import Foundation

// LuminaGram: where nothing was picked in Settings > Transcription, the official dictation writes Chinese as the model
// does by default, in Simplified. In an app that is shown in Traditional Chinese it is Traditional that goes without
// saying. Nothing is stored: a variant the user picks stays his, and the other interface languages are as upstream.
public extension SpeechRecognitionSettings {
    /// `variants`, with the script of the app's own language for Chinese where none was picked.
    var luminaVariants: [String: String] {
        var result = self.variants
        if result["zh"] == nil, LuminaL10n.isTraditionalChinese {
            result["zh"] = "zh-Hant"
        }
        return result
    }
}
