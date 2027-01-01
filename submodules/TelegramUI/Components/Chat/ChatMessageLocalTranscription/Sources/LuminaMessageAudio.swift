import Foundation
import SwiftSignalKit
import TelegramCore
import AccountContext
import ConvertOpusToAAC
import ChatInputDictationEngine

/// LuminaGram: what is heard in a voice or round video message, as the recognizers take it: mono, 16 kHz
/// (`MessageAudioDecoder.sampleRate`). The same steps as the official on-device transcription's
/// (`LocalMessageTranscription.work`), as signals that say what went wrong.
public enum LuminaMessageAudio {
    public enum Failure: Error {
        /// The message's file isn't on the device and didn't come.
        case notDownloaded
        /// It has no sound that can be read.
        case unreadable
    }

    /// A message's sound file, for as long as this is kept. The cache's own may be gone by the time it is the message's
    /// turn: it is moved when a message that was being sent arrives, and it may be cleared. A link takes no space.
    public final class File {
        fileprivate let media: TelegramMediaFile
        private let copy: EngineTempBoxFile

        fileprivate var path: String {
            return self.copy.path
        }

        /// Nil: there is no file at `path`, any more.
        public init?(media: TelegramMediaFile, path: String) {
            self.media = media
            // AVAudioFile goes by the extension, which a file in the cache doesn't have.
            self.copy = EngineTempBox.shared.tempFile(fileName: LuminaMessageAudio.pathExtension(of: media).map { "audio.\($0)" } ?? "audio")
            let fileManager = FileManager.default
            try? fileManager.removeItem(atPath: self.copy.path)
            guard (try? fileManager.linkItem(atPath: path, toPath: self.copy.path)) != nil || (try? fileManager.copyItem(atPath: path, toPath: self.copy.path)) != nil else {
                EngineTempBox.shared.dispose(self.copy)
                return nil
            }
        }

        deinit {
            EngineTempBox.shared.dispose(self.copy)
        }
    }

    /// For a file that isn't on the device yet.
    private static let downloadTime = 300.0

    private static let queue = Queue(name: "luminagram.message-audio", qos: .userInitiated)

    /// The message's file, once it is here. `downloading`: it is downloaded if it isn't; otherwise it is only waited for,
    /// as the chat downloads it or the user does.
    public static func file(context: AccountContext, message: EngineMessage, media file: TelegramMediaFile, downloading: Bool) -> Signal<File, Failure> {
        return Signal { subscriber in
            let disposable = DisposableSet()
            if downloading {
                disposable.add(context.engine.resources.fetch(reference: FileMediaReference.message(message: MessageReference(message._asMessage()), media: file).resourceReference(file.resource), userLocation: .peer(message.id.peerId), userContentType: MediaResourceUserContentType(file: file)).startStrict(error: { _ in
                    subscriber.putError(.notDownloaded)
                }))
            }
            disposable.add((context.engine.resources.data(resource: EngineMediaResource(file.resource))
            |> filter { $0.isComplete }
            |> take(1)).startStrict(next: { data in
                // Before anything else can happen to it.
                if let file = File(media: file, path: data.path) {
                    subscriber.putNext(file)
                    subscriber.putCompletion()
                } else {
                    subscriber.putError(.unreadable)
                }
            }))
            return disposable
        }
        |> timeout(LuminaMessageAudio.downloadTime, queue: Queue.concurrentDefaultQueue(), alternate: .fail(.notDownloaded))
    }

    /// The sound of `file`: one value, on a queue of its own. Disposing of it stops the work.
    public static func samples(of file: File) -> Signal<[Float], Failure> {
        return Signal { subscriber in
            var converted: EngineTempBoxFile?
            let readable: Signal<String?, NoError>
            if LuminaMessageAudio.pathExtension(of: file.media) != nil {
                readable = .single(file.path)
            } else {
                let aac = EngineTempBox.shared.tempFile(fileName: "audio.m4a")
                converted = aac
                readable = convertOpusToAAC(sourcePath: file.path, allocateTempFile: {
                    return aac.path
                })
            }
            let disposable = (readable
            |> take(1)
            |> deliverOn(LuminaMessageAudio.queue)).startStrict(next: { path in
                if let path, let samples = MessageAudioDecoder.decode(url: URL(fileURLWithPath: path)), !samples.isEmpty {
                    subscriber.putNext(samples)
                    subscriber.putCompletion()
                } else {
                    subscriber.putError(.unreadable)
                }
            })
            return ActionDisposable { [converted] in
                disposable.dispose()
                if let converted {
                    EngineTempBox.shared.dispose(converted)
                }
                // It is read from its path until here.
                withExtendedLifetime(file) {
                }
            }
        }
        |> runOn(LuminaMessageAudio.queue)
    }

    /// What AVAudioFile reads as it is: a round video, and the voice messages that bots send as MP3 or M4A. Nil for all
    /// others, which are Opus.
    private static func pathExtension(of file: TelegramMediaFile) -> String? {
        if file.isInstantVideo {
            return "mp4"
        }
        switch file.mimeType.lowercased() {
        case "audio/mpeg", "audio/mpeg3", "audio/mp3":
            return "mp3"
        case "audio/mp4", "audio/m4a", "audio/x-m4a", "audio/aac":
            return "m4a"
        default:
            return nil
        }
    }

    /// How long the message is, in seconds; nil if it doesn't say.
    public static func duration(of file: TelegramMediaFile) -> Double? {
        for attribute in file.attributes {
            switch attribute {
            case let .Audio(_, duration, _, _, _):
                return Double(duration)
            case let .Video(duration, _, _, _, _, _):
                return duration
            default:
                break
            }
        }
        return nil
    }
}
