import Foundation

/// What the whole app shares: the models on this device, and the one recognizer that uses them.
public enum LuminaSpeech {
    /// Next to the official dictation's folder, which drops every file it doesn't know. A model the dictation already
    /// has is taken from there instead of downloaded again; its files are only read.
    public static let store: LuminaSpeechModelStore = {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        return LuminaSpeechModelStore(
            folder: support.appendingPathComponent("LuminaSpeechModels", isDirectory: true),
            officialFolder: support.appendingPathComponent("SpeechModels", isDirectory: true),
            log: LuminaSpeech.log
        )
    }()

    public static let recognizer = LuminaSpeechRecognizer(store: LuminaSpeech.store, log: LuminaSpeech.log)

    private static func log(_ line: String) {
        #if DEBUG
        NSLog("[LuminaSpeech] %@", line)
        #endif
    }
}
