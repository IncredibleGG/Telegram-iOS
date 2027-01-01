import Foundation
import AVFoundation
import Speech
import SwiftSignalKit

/// LuminaGram: Apple Speech behind our transcribe button: the engine before TinyASR, still there to choose, and what
/// writes a language that TinyASR has no model for.
///
/// CRITICAL (ToS, privacy): the sound never leaves the device. `supportsOnDeviceRecognition` is checked and
/// `requiresOnDeviceRecognition` is set; where the device can't do a language by itself there is no text, rather than
/// one from Apple's servers.
enum LuminaAppleSpeech {
    enum Failure: Error {
        case notPermitted
        /// Not on this device, for this language.
        case unavailable
        /// Nothing was said.
        case noSpeech
        case failed
    }

    /// What `SFSpeechRecognizer` reports for a recording without speech.
    private static let noSpeechErrorCode = 1110

    /// Whether the user lets the app use it. `asking`: the system's question may be shown, which it is once.
    static func isPermitted(asking: Bool) -> Signal<Bool, NoError> {
        return Signal { subscriber in
            switch SFSpeechRecognizer.authorizationStatus() {
            case .authorized:
                subscriber.putNext(true)
                subscriber.putCompletion()
            case .notDetermined where asking:
                SFSpeechRecognizer.requestAuthorization { status in
                    subscriber.putNext(status == .authorized)
                    subscriber.putCompletion()
                }
            default:
                subscriber.putNext(false)
                subscriber.putCompletion()
            }
            return EmptyDisposable
        }
    }

    /// Whether it has this language at all: otherwise the user isn't asked for the permission in vain.
    static func knows(language: String) -> Bool {
        return SFSpeechRecognizer.supportedLocales().contains(where: { LuminaAppleSpeech.languageCode(of: $0) == language })
    }

    private static func languageCode(of locale: Locale) -> String? {
        return locale.identifier.split(whereSeparator: { $0 == "-" || $0 == "_" }).first?.lowercased()
    }

    /// The text of `samples` (mono, 16 kHz). `language`: what it is in, as a language code ("zh-Hans" is understood);
    /// nil, or one that Apple doesn't know: the device's own, unless it `mustKnowLanguage`. Main queue.
    static func text(of samples: [Float], language: String?, mustKnowLanguage: Bool) -> Signal<String, Failure> {
        return Signal { subscriber in
            var recognizer: SFSpeechRecognizer?
            if let language, !language.isEmpty {
                recognizer = SFSpeechRecognizer(locale: Locale(identifier: language))
            }
            if recognizer == nil, !mustKnowLanguage {
                recognizer = SFSpeechRecognizer(locale: Locale.autoupdatingCurrent) ?? SFSpeechRecognizer()
            }
            guard let recognizer, recognizer.supportsOnDeviceRecognition else {
                subscriber.putError(.unavailable)
                return EmptyDisposable
            }
            guard recognizer.isAvailable, let buffer = LuminaAppleSpeech.buffer(samples) else {
                subscriber.putError(.failed)
                return EmptyDisposable
            }

            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = false
            request.requiresOnDeviceRecognition = true
            if #available(iOS 16.0, *) {
                request.addsPunctuation = true
            }
            request.append(buffer)
            request.endAudio()

            let task = recognizer.recognitionTask(with: request, resultHandler: { result, error in
                if let result {
                    if result.isFinal {
                        subscriber.putNext(result.bestTranscription.formattedString)
                        subscriber.putCompletion()
                    }
                } else if let error {
                    subscriber.putError((error as NSError).code == LuminaAppleSpeech.noSpeechErrorCode ? .noSpeech : .failed)
                }
            })
            return ActionDisposable {
                task.cancel()
                // The task doesn't keep its recognizer.
                withExtendedLifetime(recognizer) {}
            }
        }
    }

    private static func buffer(_ samples: [Float]) -> AVAudioPCMBuffer? {
        guard !samples.isEmpty, let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000.0, channels: 1, interleaved: false), let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)), let channel = buffer.floatChannelData?[0] else {
            return nil
        }
        samples.withUnsafeBufferPointer { samples in
            if let base = samples.baseAddress {
                channel.update(from: base, count: samples.count)
            }
        }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        return buffer
    }
}
