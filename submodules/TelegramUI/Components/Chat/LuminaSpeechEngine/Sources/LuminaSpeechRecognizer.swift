import Foundation
import ChatInputDictationEngine

/// TinyASR for a recorded message: which language it is in, and what is said. One thing at a time on a queue of its
/// own, over as many threads as the phone has fast cores. The models stay loaded for a minute, for the next message.
///
/// Any thread; the callbacks come on `callbackQueue`.
public final class LuminaSpeechRecognizer {
    /// What the library takes: mono floats in -1...1 at this rate (`MessageAudioDecoder`).
    public static let sampleRate = 16000
    /// With less speech than this there is nothing to tell a language by, and what is written is nonsense.
    public static let minimumSpeechSeconds = 0.5
    /// The longest recording: its samples are 230 MB.
    public static let maximumSeconds = 3600.0

    /// One message's work here.
    public final class Ticket {
        private let lock = NSLock()
        private var cancelled = false

        public init() {
        }

        /// It stops soon, and its callbacks don't come any more.
        public func cancel() {
            self.lock.lock()
            self.cancelled = true
            self.lock.unlock()
        }

        public var isCancelled: Bool {
            self.lock.lock()
            defer {
                self.lock.unlock()
            }
            return self.cancelled
        }
    }

    public struct Heard: Equatable {
        /// How much speech tinylid heard; it listens to 30 s at most.
        public let speechSeconds: Double
        /// How likely each language is, by tinylid's label.
        public let probabilities: [String: Double]

        public var isSpeech: Bool {
            return self.speechSeconds >= LuminaSpeechRecognizer.minimumSpeechSeconds && !self.probabilities.isEmpty
        }

        /// For a second choice, when the pack of `language` found nothing to write: without that language and those close to
        /// it. Nil after less than a second of speech: then it is no wonder, and no sign of another language.
        public func without(_ language: String) -> Heard? {
            guard self.speechSeconds >= 1.0 else {
                return nil
            }
            return Heard(speechSeconds: self.speechSeconds, probabilities: LuminaSpeechLanguageChoice.probabilities(self.probabilities, without: language))
        }
    }

    public enum Failure: Error, Equatable {
        /// A model isn't on the device (any more).
        case missingModel
        /// The library doesn't take the model or the audio.
        case refused(String)
    }

    /// How many readings the recognizer follows side by side. It takes the most probable one at the end, whatever its
    /// length is, and with four (`DictationDeviceCapability.beamWidth`) it preferred one without a passage that is clearly
    /// spoken in 3 of 1500 recordings of real people; with two it did so once. The share of wrong words is the same.
    private static let readings: UInt32 = 2

    private let store: LuminaSpeechModelStore
    private let callbackQueue: DispatchQueue
    private let idleRelease: Double
    private let longestPart: Double
    private let log: ((String) -> Void)?
    private let queue = DispatchQueue(label: "luminagram.speech", qos: .userInitiated)

    // On the queue.
    private var listener: LuminaSpeechListener?
    private var recognizer: (model: LuminaSpeechModel, models: TinyASRModels)?
    private var release: DispatchWorkItem?

    /// `idleRelease`: for how long the models stay loaded after the last message. `longestPart`: see `LuminaSpeechParts`.
    /// Both in seconds.
    public init(store: LuminaSpeechModelStore, callbackQueue: DispatchQueue = .main, idleRelease: Double = 60.0, longestPart: Double = 600.0, log: ((String) -> Void)? = nil) {
        self.store = store
        self.callbackQueue = callbackQueue
        self.idleRelease = idleRelease
        self.longestPart = longestPart
        self.log = log
    }

    /// Which languages `samples` may be in. Needs the language identifier and the VAD.
    public func listen(to samples: [Float], ticket: Ticket, completion: @escaping (Result<Heard, Failure>) -> Void) {
        self.run(ticket, completion: completion) {
            let start = CFAbsoluteTimeGetCurrent()
            let listener = try self.loadedListener()
            let speech = listener.speech(in: samples)
            let speechSeconds = Double(speech.count) / Double(LuminaSpeechRecognizer.sampleRate)
            let probabilities = speechSeconds >= LuminaSpeechRecognizer.minimumSpeechSeconds ? listener.languages(of: speech) : [:]
            self.log?("\(LuminaSpeechRecognizer.string(Double(samples.count) / Double(LuminaSpeechRecognizer.sampleRate))) s, \(LuminaSpeechRecognizer.string(speechSeconds)) s of speech listened to in \(LuminaSpeechRecognizer.string(CFAbsoluteTimeGetCurrent() - start)) s")
            return Heard(speechSeconds: speechSeconds, probabilities: probabilities)
        }
    }

    /// Writes what is said in `samples`, in the language of `pack`. Needs the pack's model and the VAD. No words: there
    /// is no speech, or none in that language. `progress`: 0...1.
    public func write(_ samples: [Float], pack: LuminaSpeechPack, ticket: Ticket, progress: @escaping (Double) -> Void, completion: @escaping (Result<[TinyASRWord], Failure>) -> Void) {
        self.run(ticket, completion: completion) {
            let start = CFAbsoluteTimeGetCurrent()
            let models = try self.loadedRecognizer(pack.model)
            // The engine's name for the language, and the code it stands for in this pack ("zh": "zh-Hant").
            let label = TinyASRLanguageCodes.label(of: pack.code)
            var words: [TinyASRWord] = []
            var percent = -1
            for range in LuminaSpeechParts.ranges(of: samples, sampleRate: LuminaSpeechRecognizer.sampleRate, longest: self.longestPart) {
                let silence = LuminaSpeechParts.leadingSilence(before: samples[range], sampleRate: LuminaSpeechRecognizer.sampleRate)
                guard let file = TinyASRFile(models: models, samples: LuminaSpeechParts.samples(of: samples[range], after: silence), languages: [label], beam: LuminaSpeechRecognizer.readings, preferredCodes: [label: pack.code]) else {
                    throw Failure.refused("\(pack.model.name) has no \(pack.code)")
                }
                let partStart = Double(range.lowerBound) / Double(LuminaSpeechRecognizer.sampleRate)
                // That silence isn't in the recording, and the words' times are the recording's.
                let offset = Double(range.lowerBound - silence) / Double(LuminaSpeechRecognizer.sampleRate)
                while !ticket.isCancelled, let piece = file.next() {
                    for word in piece where !word.text.isEmpty {
                        // The library says nothing about a window's first word: a long Chinese message would get a space
                        // every 30 seconds.
                        let joinsPrevious = word.joinsPrevious || (words.last.map { LuminaTextSpacing.joins(word.text, after: $0.text) } ?? false)
                        words.append(TinyASRWord(text: word.text, start: max(partStart, word.start + offset), end: max(partStart, word.end + offset), joinsPrevious: joinsPrevious))
                    }
                    let done = (Double(range.lowerBound) + Double(min(max(file.progress, 0.0), 1.0)) * Double(range.count)) / Double(samples.count)
                    let donePercent = Int(done * 100.0)
                    if donePercent != percent {
                        percent = donePercent
                        self.callbackQueue.async {
                            if !ticket.isCancelled {
                                progress(Double(donePercent) / 100.0)
                            }
                        }
                    }
                }
                if ticket.isCancelled {
                    break
                }
            }
            self.log?("\(pack.code) with \(pack.model.name): \(words.count) words in \(LuminaSpeechRecognizer.string(CFAbsoluteTimeGetCurrent() - start)) s, \(models.threads) threads")
            return words
        }
    }

    /// Lets go of the loaded models as soon as nothing uses them (the phone is short of memory).
    public func releaseModels() {
        self.queue.async {
            self.release?.cancel()
            self.release = nil
            self.listener = nil
            self.recognizer = nil
        }
    }

    // MARK: - On the queue

    private func run<T>(_ ticket: Ticket, completion: @escaping (Result<T, Failure>) -> Void, _ work: @escaping () throws -> T) {
        self.queue.async {
            guard !ticket.isCancelled else {
                return
            }
            self.release?.cancel()
            self.release = nil
            let result: Result<T, Failure>
            do {
                result = .success(try work())
            } catch let failure as Failure {
                self.log?("failed: \(failure)")
                result = .failure(failure)
            } catch {
                self.log?("failed: \(error)")
                result = .failure(.refused("\(error)"))
            }
            self.releaseWhenIdle()
            self.callbackQueue.async {
                if !ticket.isCancelled {
                    completion(result)
                }
            }
        }
    }

    private func releaseWhenIdle() {
        let release = DispatchWorkItem { [weak self] in
            self?.release = nil
            self?.listener = nil
            self?.recognizer = nil
        }
        self.release = release
        self.queue.asyncAfter(deadline: .now() + self.idleRelease, execute: release)
    }

    private func loadedListener() throws -> LuminaSpeechListener {
        if let listener = self.listener {
            return listener
        }
        guard let languageIdentifier = self.store.contents(of: LuminaSpeechManifest.languageIdentifier), let voiceActivity = self.store.contents(of: LuminaSpeechManifest.voiceActivity) else {
            throw Failure.missingModel
        }
        guard let listener = LuminaSpeechListener(languageIdentifier: languageIdentifier, voiceActivity: voiceActivity) else {
            throw Failure.refused("\(LuminaSpeechManifest.languageIdentifier.name) doesn't load")
        }
        self.listener = listener
        return listener
    }

    private func loadedRecognizer(_ model: LuminaSpeechModel) throws -> TinyASRModels {
        if let recognizer = self.recognizer, recognizer.model == model {
            return recognizer.models
        }
        // One pack at a time: a loaded one takes 50 MB.
        self.recognizer = nil
        guard let pack = self.store.contents(of: model), let voiceActivity = self.store.contents(of: LuminaSpeechManifest.voiceActivity) else {
            throw Failure.missingModel
        }
        let models: TinyASRModels
        do {
            models = try TinyASRModels(asr: pack, vad: voiceActivity, threads: DictationDeviceCapability.tinyASRThreads)
        } catch let TinyASRError.load(reason) {
            throw Failure.refused("\(model.name) doesn't load: \(reason)")
        }
        self.recognizer = (model, models)
        return models
    }

    private static func string(_ seconds: Double) -> String {
        return String(format: "%.2f", seconds)
    }
}
