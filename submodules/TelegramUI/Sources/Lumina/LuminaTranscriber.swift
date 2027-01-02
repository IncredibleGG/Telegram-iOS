import Foundation
import UIKit
import Display
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import TelegramStringFormatting
import TelegramUIPreferences
import AccountContext
import AlertComponent
import PresentationDataUtils
import UndoUI
import SettingsUI
import ChatInputDictation
import ChatInputDictationEngine
import ChatMessageLocalTranscription
import LuminaSpeechEngine

/// LuminaGram: voice messages on the way from a tap to their text, one at a time. With TinyASR: its two small models,
/// the language that is heard, a question before that language's model is downloaded (once), the text. With Apple
/// Speech: the permission, the text.
///
/// The button on the message turns as long as a job runs (`LuminaTranscriptionJobs`), and is let go of however the job
/// ends. A toast in the chat tells what takes long and how far it is, with the way to stop it, and what went wrong.
///
/// Main queue.
final class LuminaTranscriber {
    static let shared = LuminaTranscriber()

    /// A message that is being sent is still the same one when it has arrived.
    private typealias Key = LuminaTranscriptionJobs.Key

    /// The fractions are 0...1.
    private enum Stage: Equatable {
        /// The message's own file isn't on the device yet.
        case fetching
        /// TinyASR's two small models are downloading.
        case preparing(Double)
        /// Others are before it, or a dictation is.
        case waiting
        /// It is listened to, then written down (from then on with a fraction).
        case writing(Double?)
        /// The user is asked whether to download the language.
        case asking
        /// The language's model is downloading.
        case downloading(Double)
    }

    private enum Failure {
        case tooLong
        case audio(LuminaMessageAudio.Failure)
        case download(LuminaSpeechDownloadError)
        case noSpeech
        case unknownLanguage
        /// tinylid's label of a language without a model.
        case unsupportedLanguage(String)
        case appleSpeech(LuminaAppleSpeech.Failure)
        case failed
    }

    private final class Job {
        let key: Key
        let context: AccountContext
        let message: EngineMessage
        let file: TelegramMediaFile
        let engine: LuminaSttEngine
        /// Nobody tapped ("Auto-transcribe"): it asks nothing, downloads nothing, and ends without a word when it can't.
        var isAutomatic: Bool
        weak var controller: ViewController?

        var stage: Stage = .fetching
        /// The message's sound file, once it is here.
        var audio: LuminaMessageAudio.File?
        /// Known once the message was listened to. Then it can wait for a download, and only the text is left to do.
        var language: String?
        var pack: LuminaSpeechPack?
        /// What was heard, for a second choice in case that pack finds nothing to write. Gone once it is made.
        var heard: LuminaSpeechRecognizer.Heard?
        /// What the author writes in, once that was looked up (nil inside: it isn't clear). A second choice goes by it too.
        var authorLanguage: String??
        /// It started over because a model on the device was damaged: once.
        var isRestarted = false
        var isEnded = false

        /// What is under way for it. The ticket is a new one for each turn: what comes with an older one is too late.
        let fetch = MetaDisposable()
        let work = MetaDisposable()
        let lookup = MetaDisposable()
        var ticket = LuminaSpeechRecognizer.Ticket()
        var download: LuminaSpeechModelStore.Request?

        weak var toast: UndoOverlayController?
        /// The user tapped the toast away: it comes back only for a tap on the message's button.
        var isToastDismissed = false

        init(key: Key, context: AccountContext, message: EngineMessage, file: TelegramMediaFile, engine: LuminaSttEngine, isAutomatic: Bool, controller: ViewController?) {
            self.key = key
            self.context = context
            self.message = message
            self.file = file
            self.engine = engine
            self.isAutomatic = isAutomatic
            self.controller = controller
        }

        var duration: Double {
            return LuminaMessageAudio.duration(of: self.file) ?? 0.0
        }
    }

    /// A job that ends sooner says nothing but the text.
    private static let quickTime = 3.0
    /// For steps that always end, unless something underneath breaks: the button must not turn for ever. On top of the
    /// length of the message where the step grows with it.
    private static let stepTime = 60.0

    private var jobs: [Key: Job] = [:]
    /// Those that wait for their turn, in the order they came.
    private var queue: [Job] = []
    private var running: Job?
    private var isDictationActive = false
    private var dictationDisposable: Disposable?
    private var settingsDisposable: Disposable?
    private var accountsDisposable: Disposable?
    /// Those that are logged in. Nil until they are known: on a cold start a chat may be on the screen before that.
    private var accountPeerIds: Set<EnginePeer.Id>?
    private var observers: [NSObjectProtocol] = []

    /// The model the user is being asked about, and the question itself.
    private var question: LuminaSpeechModel?
    private weak var questionAlert: ViewController?
    /// Those the user wants and that haven't arrived yet: not asked about again. So are those on their way from the
    /// list in the settings.
    private var agreed = Set<LuminaSpeechModel>()
    /// Messages "Auto-transcribe" has had a go at, and with which engine: after a change of the engine in the settings
    /// the other one has its go as well.
    private var triedAutomatically: [Key: LuminaSttEngine] = [:]

    private init() {
        self.dictationDisposable = (ChatInputDictationModels.dictationActivity.get()
        |> deliverOnMainQueue).startStrict(next: { [weak self] isActive in
            self?.dictationChanged(isActive)
        })
        self.settingsDisposable = (LuminaSettingsCache.changes()
        |> deliverOnMainQueue).startStrict(next: { [weak self] settings in
            guard let self, !settings.sttAutoPipeline else {
                return
            }
            // "Auto-transcribe" is off: what it began isn't wanted any more.
            self.end(self.jobs.values.filter { $0.isAutomatic })
        })
        self.observers.append(NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main, using: { _ in
            LuminaSpeech.recognizer.releaseModels()
        }))
        self.observers.append(NotificationCenter.default.addObserver(forName: LuminaSpeechModelStore.didChange, object: nil, queue: .main, using: { [weak self] _ in
            // What was missing may be here now.
            self?.triedAutomatically.removeAll()
        }))
    }

    // MARK: - Asked for

    /// A tap on the message's button, or "Transcribe" in its menu.
    func transcribe(context: AccountContext, message: EngineMessage, file: TelegramMediaFile, controller: ViewController) {
        let key = Key(accountPeerId: context.account.peerId, message: message)
        if let job = self.jobs[key] {
            // It is on its way: how far, and the way to stop it.
            let wasAutomatic = job.isAutomatic
            job.isAutomatic = false
            job.controller = controller
            self.publish(job)
            self.showToast(job)
            if wasAutomatic, job.audio == nil {
                // It only waited for the message's file to come.
                self.fetch(job)
            }
            self.askNext()
            return
        }
        let job = Job(key: key, context: context, message: message, file: file, engine: LuminaSettingsCache.settings.voiceToTextEngine, isAutomatic: false, controller: controller)
        self.start(job)
        Queue.mainQueue().after(LuminaTranscriber.quickTime, { [weak self, weak job] in
            guard let self, let job, job.toast == nil, !job.isToastDismissed else {
                return
            }
            self.showToast(job)
        })
    }

    func transcribeAutomatically(context: AccountContext, message: EngineMessage, file: TelegramMediaFile) {
        let key = Key(accountPeerId: context.account.peerId, message: message)
        let engine = LuminaSettingsCache.settings.voiceToTextEngine
        guard self.jobs[key] == nil, self.triedAutomatically[key] != engine else {
            return
        }
        self.triedAutomatically[key] = engine
        self.start(Job(key: key, context: context, message: message, file: file, engine: engine, isAutomatic: true, controller: nil))
    }

    // MARK: - Before its turn

    private func start(_ job: Job) {
        if self.accountsDisposable == nil {
            self.accountsDisposable = (job.context.sharedContext.activeAccountContexts
            |> deliverOnMainQueue).startStrict(next: { [weak self] _, accounts, _ in
                self?.accountsChanged(Set(accounts.map { $0.1.account.peerId }))
            })
        }
        if let accountPeerIds = self.accountPeerIds, !accountPeerIds.contains(job.key.accountPeerId) {
            // It was logged out, and its chat is on the screen for a moment longer: nothing would end this one.
            self.triedAutomatically[job.key] = nil
            return
        }
        self.jobs[job.key] = job
        self.setStage(job, .fetching)
        guard job.duration <= LuminaSpeechRecognizer.maximumSeconds else {
            self.fail(job, .tooLong)
            return
        }
        self.fetch(job)
    }

    private func fetch(_ job: Job) {
        job.fetch.set((LuminaVoiceTranscription.audio(context: job.context, message: job.message._asMessage(), file: job.file, downloading: !job.isAutomatic)
        |> deliverOnMainQueue).start(next: { [weak self, weak job] audio in
            guard let self, let job, !job.isEnded else {
                return
            }
            job.audio = audio
            self.setStage(job, .writing(nil))
            self.prepare(job)
        }, error: { [weak self, weak job] failure in
            guard let self, let job else {
                return
            }
            if job.isAutomatic {
                // Another go when the message is on the screen again.
                self.triedAutomatically[job.key] = nil
            }
            self.fail(job, .audio(failure))
        }))
    }

    private func prepare(_ job: Job) {
        switch job.engine {
        case .tinyasr:
            let models = [LuminaSpeechManifest.languageIdentifier, LuminaSpeechManifest.voiceActivity]
            guard !job.isAutomatic else {
                LuminaSpeech.store.take(models, completion: { [weak self, weak job] areHere in
                    guard let self, let job, !job.isEnded else {
                        return
                    }
                    if areHere {
                        self.enqueue(job)
                    } else if job.isAutomatic {
                        self.end(job)
                    } else {
                        // Tapped in the meantime.
                        self.prepare(job)
                    }
                })
                return
            }
            if !models.allSatisfy({ LuminaSpeech.store.isDownloaded($0) }) {
                self.setStage(job, .preparing(0.0))
            }
            job.download = LuminaSpeech.store.ensure(models, progress: { [weak self, weak job] progress in
                guard let self, let job else {
                    return
                }
                self.setStage(job, .preparing(progress))
            }, completion: { [weak self, weak job] result in
                guard let self, let job else {
                    return
                }
                switch result {
                case .success:
                    self.enqueue(job)
                case let .failure(error):
                    self.fail(job, .download(error))
                }
            })
        case .apple:
            job.lookup.set((LuminaAppleSpeech.isPermitted(asking: !job.isAutomatic)
            |> deliverOnMainQueue).start(next: { [weak self, weak job] isPermitted in
                guard let self, let job, !job.isEnded else {
                    return
                }
                if isPermitted {
                    self.enqueue(job)
                } else {
                    self.fail(job, .appleSpeech(.notPermitted))
                }
            }))
        }
    }

    // MARK: - Its turn

    private func enqueue(_ job: Job) {
        // Once, whatever brings it here.
        guard !job.isEnded, self.running !== job, !self.queue.contains(where: { $0 === job }) else {
            return
        }
        self.queue.append(job)
        self.startNext()
        self.updateActivity()
        if self.queue.contains(where: { $0 === job }) {
            self.setStage(job, .waiting)
        }
    }

    /// A story's captions are written with the same models: as they do for the official transcription of messages, they
    /// wait until there is nothing to do here, and start over if there is.
    private func updateActivity() {
        ChatInputDictationModels.messageTranscriptionActivity.set(self.running != nil || !self.queue.isEmpty)
    }

    /// What the user asked for goes before what nobody did.
    private func startNext() {
        guard self.running == nil, !self.isDictationActive, let index = self.queue.firstIndex(where: { !$0.isAutomatic }) ?? self.queue.indices.first else {
            return
        }
        let job = self.queue.remove(at: index)
        self.running = job
        self.setStage(job, .writing(nil))
        let ticket = LuminaSpeechRecognizer.Ticket()
        job.ticket = ticket
        job.work.set(((job.audio.map { LuminaMessageAudio.samples(of: $0) } ?? .fail(.notDownloaded))
        |> timeout(LuminaTranscriber.stepTime + job.duration, queue: Queue.concurrentDefaultQueue(), alternate: .fail(.unreadable))
        |> deliverOnMainQueue).start(next: { [weak self, weak job] samples in
            guard let self, let job, !ticket.isCancelled else {
                return
            }
            switch job.engine {
            case .tinyasr:
                if let pack = job.pack {
                    self.write(job, samples, pack: pack, ticket: ticket)
                } else {
                    self.listen(job, samples, ticket: ticket)
                }
            case .apple:
                self.writeWithAppleSpeech(job, samples, ticket: ticket)
            }
        }, error: { [weak self, weak job] failure in
            guard let self, let job, !ticket.isCancelled else {
                return
            }
            self.fail(job, .audio(failure))
        }))
    }

    /// It isn't done, but waits for something other than its turn: the next one may go.
    private func stepAside(_ job: Job) {
        job.ticket.cancel()
        job.work.set(nil)
        job.lookup.set(nil)
        if self.running === job {
            self.running = nil
            self.startNext()
        }
        self.updateActivity()
    }

    /// A dictation comes first: both use every fast core. What is being written starts over when it ends.
    private func dictationChanged(_ isActive: Bool) {
        guard self.isDictationActive != isActive else {
            return
        }
        self.isDictationActive = isActive
        if isActive {
            if let job = self.running {
                // The first again when it ends; there is something to do here all the while.
                self.queue.insert(job, at: 0)
                self.stepAside(job)
                self.setStage(job, .waiting)
            }
        } else {
            self.startNext()
        }
    }

    // MARK: - TinyASR

    private func listen(_ job: Job, _ samples: [Float], ticket: LuminaSpeechRecognizer.Ticket) {
        LuminaSpeech.recognizer.listen(to: samples, ticket: ticket, completion: { [weak self, weak job] result in
            guard let self, let job else {
                return
            }
            switch result {
            case let .success(heard):
                guard heard.isSpeech else {
                    self.fail(job, .noSpeech)
                    return
                }
                job.heard = heard
                self.chooseLanguage(job, heard, ticket: ticket, completion: { [weak self, weak job] language in
                    guard let self, let job else {
                        return
                    }
                    if let language {
                        self.write(job, samples, language: language, ticket: ticket)
                    } else if LuminaSpeechLanguageChoice.isOtherLanguage(probabilities: heard.probabilities) {
                        self.writeUnnamed(job, samples, ticket: ticket)
                    } else {
                        self.fail(job, .unknownLanguage)
                    }
                })
            case let .failure(failure):
                self.recognizerFailed(job, failure)
            }
        })
    }

    /// The one that is heard. Only when that isn't clear does it matter what the author writes in, which language the app
    /// is in, and which ones are downloaded.
    private func chooseLanguage(_ job: Job, _ heard: LuminaSpeechRecognizer.Heard, ticket: LuminaSpeechRecognizer.Ticket, completion: @escaping (String?) -> Void) {
        let interfaceLanguage = LuminaSpeechManifest.heardLabel(forLanguageCode: LuminaVoiceTranscription.interfaceLanguage(context: job.context))
        let choose: (String?) -> LuminaSpeechLanguageChoice.Choice = { textLanguage in
            return LuminaSpeechLanguageChoice.choose(speechSeconds: heard.speechSeconds, probabilities: heard.probabilities, textLanguage: textLanguage, interfaceLanguage: interfaceLanguage, downloadedLanguages: LuminaSpeech.store.downloadedLanguages)
        }
        if LuminaSpeechLanguageChoice.isBeyondDoubt(probabilities: heard.probabilities) {
            completion(choose(nil).language)
            return
        }
        if let authorLanguage = job.authorLanguage {
            completion(choose(authorLanguage).language)
            return
        }
        job.lookup.set((LuminaVoiceTranscription.authorLanguage(context: job.context, message: job.message._asMessage())
        |> timeout(5.0, queue: Queue.mainQueue(), alternate: .single(nil))
        |> deliverOnMainQueue).start(next: { [weak job] language in
            guard let job, !ticket.isCancelled else {
                return
            }
            job.authorLanguage = .some(language)
            completion(choose(language).language)
        }))
    }

    private func writtenLanguage(_ job: Job) -> Signal<String?, NoError> {
        return LuminaVoiceTranscription.writtenLanguage(context: job.context, message: job.message._asMessage())
        |> timeout(5.0, queue: Queue.mainQueue(), alternate: .single(nil))
        |> deliverOnMainQueue
    }

    private func write(_ job: Job, _ samples: [Float], language: String, ticket: LuminaSpeechRecognizer.Ticket) {
        job.language = language
        guard let pack = LuminaSpeechManifest.pack(forHeard: language, traditionalChinese: LuminaL10n.isTraditionalChinese) else {
            self.writeWithoutPack(job, samples, language: language, ticket: ticket)
            return
        }
        job.pack = pack
        LuminaSpeech.store.take([pack.model], completion: { [weak self, weak job] isHere in
            guard let self, let job, !ticket.isCancelled else {
                return
            }
            if isHere {
                self.write(job, samples, pack: pack, ticket: ticket)
            } else if job.isAutomatic {
                self.end(job)
            } else {
                self.stepAside(job)
                if self.agreed.contains(pack.model) || LuminaSpeech.store.downloads[pack.model] != nil {
                    self.download(job, pack.model)
                } else {
                    self.setStage(job, .asking)
                    self.askNext()
                }
            }
        })
    }

    private func write(_ job: Job, _ samples: [Float], pack: LuminaSpeechPack, ticket: LuminaSpeechRecognizer.Ticket) {
        self.setStage(job, .writing(nil))
        LuminaSpeech.recognizer.write(samples, pack: pack, ticket: ticket, progress: { [weak self, weak job] progress in
            guard let self, let job else {
                return
            }
            self.setStage(job, .writing(progress))
        }, completion: { [weak self, weak job] result in
            guard let self, let job else {
                return
            }
            switch result {
            case let .success(words):
                let text = TinyASRWord.joinedText(words)
                if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    self.writeInNextLanguage(job, samples, ticket: ticket)
                } else {
                    self.deliver(job, engine: .tinyasr, text: text, words: words, language: job.language.map { LuminaSpeechManifest.languageCode(forHeard: $0) })
                }
            case let .failure(failure):
                if job.heard == nil {
                    // It was the second choice: what counts is that the first one found nothing.
                    self.fail(job, .noSpeech)
                } else {
                    self.recognizerFailed(job, failure)
                }
            }
        })
    }

    /// The pack found nothing to write. Nobody speaks, or it is the pack of the wrong language: the next one that is heard
    /// gets a go too, once, if its pack is here. For a guess like that nobody is asked to download anything.
    private func writeInNextLanguage(_ job: Job, _ samples: [Float], ticket: LuminaSpeechRecognizer.Ticket) {
        guard let triedPack = job.pack, let heard = job.language.flatMap({ job.heard?.without($0) }) else {
            self.fail(job, .noSpeech)
            return
        }
        self.chooseLanguage(job, heard, ticket: ticket, completion: { [weak self, weak job] language in
            guard let self, let job else {
                return
            }
            guard let language, let pack = LuminaSpeechManifest.pack(forHeard: language, traditionalChinese: LuminaL10n.isTraditionalChinese), pack.model != triedPack.model else {
                self.fail(job, .noSpeech)
                return
            }
            LuminaSpeech.store.take([pack.model], completion: { [weak self, weak job] isHere in
                guard let self, let job, !ticket.isCancelled else {
                    return
                }
                guard isHere else {
                    self.fail(job, .noSpeech)
                    return
                }
                job.heard = nil
                job.language = language
                job.pack = pack
                self.write(job, samples, pack: pack, ticket: ticket)
            })
        })
    }

    private func recognizerFailed(_ job: Job, _ failure: LuminaSpeechRecognizer.Failure) {
        switch failure {
        case .missingModel where !job.isRestarted:
            // One of its files was no longer what it was, and is gone: from the start, which gets it again.
            job.isRestarted = true
            job.pack = nil
            self.stepAside(job)
            self.prepare(job)
        case .missingModel, .refused:
            self.fail(job, .failed)
        }
    }

    // MARK: - Apple Speech

    /// In the language the author writes in, else the others on his side of the chat, else the app's: it can't hear
    /// which one is spoken.
    private func writeWithAppleSpeech(_ job: Job, _ samples: [Float], ticket: LuminaSpeechRecognizer.Ticket) {
        let interfaceLanguage = LuminaVoiceTranscription.interfaceLanguage(context: job.context)
        job.lookup.set(self.writtenLanguage(job).start(next: { [weak self, weak job] language in
            guard let self, let job, !ticket.isCancelled else {
                return
            }
            self.writeWithAppleSpeech(job, samples, language: language ?? interfaceLanguage, mustKnowLanguage: false, ticket: ticket, completion: { text in
                self.deliver(job, engine: .apple, text: text, words: [], language: nil)
            }, failed: { failure in
                self.fail(job, .appleSpeech(failure))
            })
        }))
    }

    /// TinyASR has no model for `language`: Apple Speech writes it if it can do so on the device as it is.
    private func writeWithoutPack(_ job: Job, _ samples: [Float], language: String, ticket: LuminaSpeechRecognizer.Ticket) {
        let code = LuminaSpeechManifest.languageCode(forHeard: language)
        guard LuminaAppleSpeech.knows(language: code) else {
            self.fail(job, .unsupportedLanguage(language))
            return
        }
        job.lookup.set((LuminaAppleSpeech.isPermitted(asking: !job.isAutomatic)
        |> deliverOnMainQueue).start(next: { [weak self, weak job] isPermitted in
            guard let self, let job, !ticket.isCancelled else {
                return
            }
            guard isPermitted else {
                self.fail(job, .unsupportedLanguage(language))
                return
            }
            self.writeWithAppleSpeech(job, samples, language: code, mustKnowLanguage: true, ticket: ticket, completion: { text in
                self.deliver(job, engine: .apple, text: text, words: [], language: code)
            }, failed: { failure in
                switch failure {
                case .notPermitted, .unavailable:
                    self.fail(job, .unsupportedLanguage(language))
                case .noSpeech, .failed:
                    self.fail(job, .appleSpeech(failure))
                }
            })
        }))
    }

    /// tinylid hears a language it has no name for, and the author's messages don't say which one: before the user is told
    /// so, Apple Speech has a go at it, as when it is the engine.
    private func writeUnnamed(_ job: Job, _ samples: [Float], ticket: LuminaSpeechRecognizer.Ticket) {
        let interfaceLanguage = LuminaVoiceTranscription.interfaceLanguage(context: job.context)
        // One lookup for both: the permission may answer while it is being started, and another one that is set from there
        // would be replaced by it.
        job.lookup.set((combineLatest(LuminaAppleSpeech.isPermitted(asking: !job.isAutomatic), self.writtenLanguage(job))
        |> deliverOnMainQueue).start(next: { [weak self, weak job] isPermitted, language in
            guard let self, let job, !ticket.isCancelled else {
                return
            }
            guard isPermitted else {
                self.fail(job, .unknownLanguage)
                return
            }
            self.writeWithAppleSpeech(job, samples, language: language ?? interfaceLanguage, mustKnowLanguage: false, ticket: ticket, completion: { text in
                self.deliver(job, engine: .apple, text: text, words: [], language: nil)
            }, failed: { failure in
                self.fail(job, failure == .noSpeech ? .noSpeech : .unknownLanguage)
            })
        }))
    }

    private func writeWithAppleSpeech(_ job: Job, _ samples: [Float], language: String, mustKnowLanguage: Bool, ticket: LuminaSpeechRecognizer.Ticket, completion: @escaping (String) -> Void, failed: @escaping (LuminaAppleSpeech.Failure) -> Void) {
        job.work.set((LuminaAppleSpeech.text(of: samples, language: language, mustKnowLanguage: mustKnowLanguage)
        |> timeout(LuminaTranscriber.stepTime + 2.0 * job.duration, queue: Queue.mainQueue(), alternate: .fail(.failed))
        |> deliverOnMainQueue).start(next: { text in
            if !ticket.isCancelled {
                completion(text)
            }
        }, error: { failure in
            if !ticket.isCancelled {
                failed(failure)
            }
        }))
    }

    // MARK: - A language's model

    /// One question at a time. All messages that wait for the same model get the same answer.
    private func askNext() {
        // One that went away with its window, without an answer, is asked again.
        guard self.question == nil || self.questionAlert == nil else {
            return
        }
        guard let job = self.jobs.values.first(where: { $0.stage == .asking }), let model = job.pack?.model, let language = job.language else {
            return
        }
        guard let controller = job.controller, LuminaTranscriber.isOnScreen(controller) else {
            // The user has left the chat: the question comes with the next tap.
            self.end(job)
            self.askNext()
            return
        }
        self.question = model

        var isAnswered = false
        let answer: (Bool) -> Void = { [weak self] isAgreed in
            guard let self, !isAnswered else {
                return
            }
            isAnswered = true
            self.question = nil
            if isAgreed {
                self.agreed.insert(model)
            }
            for job in self.jobs.values where job.stage == .asking && job.pack?.model == model {
                if isAgreed {
                    self.download(job, model)
                } else {
                    self.end(job)
                }
            }
            self.askNext()
        }

        let presentationData = job.context.sharedContext.currentPresentationData.with { $0 }
        let name = LuminaTranscriber.name(of: language)
        let size = dataSizeString(model.gzSize, formatting: DataSizeStringFormatting(presentationData: presentationData))
        let alert = textAlertController(
            context: job.context,
            title: String(format: LuminaL10n.tr("Download %@?"), name),
            text: String(format: LuminaL10n.tr("This message sounds like %1$@. Download the %1$@ language pack (%2$@) once, and voice-to-text works offline from then on."), name, size),
            actions: [
                TextAlertAction(type: .genericAction, title: presentationData.strings.Common_Cancel, action: {
                    answer(false)
                }),
                TextAlertAction(type: .defaultAction, title: LuminaL10n.tr("Download"), action: {
                    answer(true)
                })
            ]
        )
        // Closed without a button: no.
        (alert as? AlertScreen)?.dismissed = { _ in
            answer(false)
        }
        self.questionAlert = alert
        controller.present(alert, in: .window(.root))
    }

    private func download(_ job: Job, _ model: LuminaSpeechModel) {
        self.setStage(job, .downloading(0.0))
        job.download = LuminaSpeech.store.ensure([model], progress: { [weak self, weak job] progress in
            guard let self, let job else {
                return
            }
            self.setStage(job, .downloading(progress))
        }, completion: { [weak self, weak job] result in
            guard let self, let job else {
                return
            }
            switch result {
            case .success:
                self.agreed.remove(model)
                self.enqueue(job)
            case let .failure(error):
                if error == .stopped || error == .deleted {
                    // By the user, who may be asked again the next time.
                    self.agreed.remove(model)
                }
                self.fail(job, .download(error))
            }
        })
    }

    // MARK: - The end

    private func deliver(_ job: Job, engine: LuminaSttEngine, text: String, words: [TinyASRWord], language: String?) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            self.fail(job, .noSpeech)
            return
        }
        LuminaVoiceTranscription.deliver(context: job.context, message: job.message._asMessage(), engine: engine, text: text, words: words, language: language)
        self.end(job, isDelivered: true)
    }

    /// Stopped by the user.
    private func cancel(_ job: Job) {
        guard case .downloading = job.stage, let model = job.pack?.model else {
            self.end(job)
            return
        }
        // It is the download that is stopped, for all messages that wait for it.
        self.agreed.remove(model)
        for job in self.jobs.values where job.pack?.model == model {
            if case .downloading = job.stage {
                self.end(job)
            }
        }
    }

    /// A job holds its account: without this, one of an account that was logged out would go on downloading and writing,
    /// and have its text translated.
    private func accountsChanged(_ peerIds: Set<EnginePeer.Id>) {
        self.accountPeerIds = peerIds
        self.end(self.jobs.values.filter { !peerIds.contains($0.key.accountPeerId) })
        self.triedAutomatically = self.triedAutomatically.filter { peerIds.contains($0.key.accountPeerId) }
    }

    /// Before they are done, and without a word. An automatic one may have another go later.
    private func end(_ jobs: [Job]) {
        // All out of the queue first: none is to get its turn when the one before it ends.
        self.queue.removeAll(where: { job in jobs.contains(where: { $0 === job }) })
        for job in jobs {
            self.triedAutomatically[job.key] = nil
            self.end(job)
        }
    }

    private func end(_ job: Job, isDelivered: Bool = false) {
        guard !job.isEnded else {
            return
        }
        job.isEnded = true
        self.jobs[job.key] = nil
        self.queue.removeAll(where: { $0 === job })
        job.fetch.dispose()
        job.download?.cancel()
        job.download = nil
        job.toast?.dismiss()
        LuminaTranscriptionJobs.shared.set(isDelivered ? .delivered : nil, for: job.key)
        self.stepAside(job)
    }

    private func fail(_ job: Job, _ failure: Failure) {
        guard !job.isEnded else {
            return
        }
        self.end(job)
        guard !job.isAutomatic, let controller = job.controller, LuminaTranscriber.isOnScreen(controller) else {
            return
        }

        let context = job.context
        let message = job.message
        let file = job.file
        let tryAgain = (LuminaL10n.tr("Try Again"), { [weak controller] in
            if let controller {
                LuminaTranscriber.shared.transcribe(context: context, message: message, file: file, controller: controller)
            }
        })
        let openEngineSettings = (LuminaL10n.tr("Settings"), { [weak controller] in
            if let controller {
                controller.push(luminaVoiceMediaSettingsController(context: context))
            }
        })
        let openSystemSettings = (LuminaL10n.tr("Settings"), {
            context.sharedContext.applicationBindings.openSettings()
        })

        let text: String
        let button: (title: String, action: () -> Void)?
        switch failure {
        case .tooLong:
            text = String(format: LuminaL10n.tr("This message is too long. Voice-to-text works for up to %@ minutes."), "\(Int(LuminaSpeechRecognizer.maximumSeconds / 60.0))")
            button = nil
        case .audio(.notDownloaded):
            text = LuminaL10n.tr("Couldn't download this message. Check your connection and try again.")
            button = tryAgain
        case .audio(.unreadable):
            text = LuminaL10n.tr("Couldn't read this voice message.")
            button = nil
        case .download(.stopped), .download(.deleted):
            // By the user, in the settings.
            return
        case let .download(error):
            text = luminaSpeechDownloadErrorText(error)
            button = tryAgain
        case .noSpeech, .appleSpeech(.noSpeech):
            text = LuminaL10n.tr("No speech was recognized.")
            button = nil
        case .unknownLanguage:
            text = LuminaL10n.tr("Couldn't tell which language this message is in.")
            button = tryAgain
        case let .unsupportedLanguage(language):
            text = String(format: LuminaL10n.tr("Voice-to-text doesn't support %@ yet."), LuminaTranscriber.name(of: language))
            button = openEngineSettings
        case .appleSpeech(.notPermitted):
            text = LuminaL10n.tr("Speech recognition permission is required. Enable it in Settings.")
            button = openSystemSettings
        case .appleSpeech(.unavailable):
            text = LuminaL10n.tr("On-device transcription isn't available for this language.")
            button = openEngineSettings
        case .failed, .appleSpeech(.failed):
            text = LuminaL10n.tr("Transcription failed.")
            button = tryAgain
        }
        let _ = self.present(LuminaTranscriber.toastContent(text, button: button?.title, timeout: 6.0), context: context, in: controller, action: { action in
            if case .undo = action {
                button?.action()
            }
        })
    }

    // MARK: - What the user sees of it

    private func setStage(_ job: Job, _ stage: Stage) {
        guard !job.isEnded else {
            return
        }
        let wasDownloading = LuminaTranscriber.downloadProgress(job.stage) != nil
        job.stage = stage
        self.publish(job)
        if stage == .asking {
            job.toast?.dismiss()
        } else if let toast = job.toast {
            toast.content = LuminaTranscriber.toastContent(self.text(of: job), button: self.cancelTitle(job), timeout: nil)
        } else if LuminaTranscriber.downloadProgress(stage) != nil, !wasDownloading, !job.isToastDismissed {
            self.showToast(job)
        }
    }

    private func publish(_ job: Job) {
        let state: LuminaTranscriptionJobs.State?
        if job.isAutomatic, job.stage == .fetching || (job.engine == .tinyasr && job.pack == nil) {
            // Whether there will be a text isn't known yet: its button doesn't turn in vain.
            state = nil
        } else if let progress = LuminaTranscriber.downloadProgress(job.stage) {
            state = .downloading(progress)
        } else {
            state = .working
        }
        LuminaTranscriptionJobs.shared.set(state, for: job.key)
    }

    private static func downloadProgress(_ stage: Stage) -> Double? {
        switch stage {
        case let .preparing(progress), let .downloading(progress):
            return progress
        case .fetching, .waiting, .writing, .asking:
            return nil
        }
    }

    private func text(of job: Job) -> String {
        func percent(_ fraction: Double) -> String {
            return "\(Int((fraction * 100.0).rounded(.down)))%"
        }
        switch job.stage {
        case .fetching:
            return LuminaL10n.tr("Downloading this message…")
        case let .preparing(progress):
            return String(format: LuminaL10n.tr("Getting voice-to-text ready… %@"), percent(progress))
        case .waiting:
            return self.isDictationActive ? LuminaL10n.tr("Continues when dictation ends.") : LuminaL10n.tr("Waiting for another message to finish…")
        case let .writing(progress):
            return progress.map { String(format: LuminaL10n.tr("Transcribing… %@"), percent($0)) } ?? LuminaL10n.tr("Transcribing…")
        case .asking:
            return ""
        case let .downloading(progress):
            return String(format: LuminaL10n.tr("Downloading %1$@… %2$@"), LuminaTranscriber.name(of: job.language ?? ""), percent(progress))
        }
    }

    private func showToast(_ job: Job) {
        guard !job.isEnded, !job.isAutomatic, job.stage != .asking, let controller = job.controller, LuminaTranscriber.isOnScreen(controller) else {
            return
        }
        // As long as the job takes: it is closed when that ends.
        job.toast = self.present(LuminaTranscriber.toastContent(self.text(of: job), button: self.cancelTitle(job), timeout: 24.0 * 3600.0), context: job.context, in: controller, action: { [weak self, weak job] action in
            guard let self, let job else {
                return
            }
            switch action {
            case .undo:
                self.cancel(job)
            case .info:
                job.isToastDismissed = true
            case .commit:
                break
            }
        })
    }

    private func cancelTitle(_ job: Job) -> String {
        return job.context.sharedContext.currentPresentationData.with { $0 }.strings.Common_Cancel
    }

    private static func toastContent(_ text: String, button: String?, timeout: Double?) -> UndoOverlayContent {
        return .universal(animation: "Transcribe", scale: 0.06, colors: [:], title: nil, text: text, customUndoText: button, timeout: timeout)
    }

    /// In place of the toast that is there, as `ChatControllerInteraction.displayUndo`.
    private func present(_ content: UndoOverlayContent, context: AccountContext, in controller: ViewController, action: @escaping (UndoOverlayAction) -> Void) -> UndoOverlayController {
        controller.window?.forEachController({ controller in
            if let controller = controller as? UndoOverlayController {
                controller.dismiss()
            }
        })
        controller.forEachController({ controller in
            if let controller = controller as? UndoOverlayController {
                controller.dismiss()
            }
            return true
        })
        let toast = UndoOverlayController(presentationData: context.sharedContext.currentPresentationData.with { $0 }, content: content, elevatedLayout: false, position: .top, animateInAsReplacement: false, action: { value in
            action(value)
            return true
        })
        controller.present(toast, in: .current)
        return toast
    }

    /// Nothing is shown over another screen.
    private static func isOnScreen(_ controller: ViewController) -> Bool {
        return controller.viewIfLoaded?.window != nil
    }

    /// In the language of our own texts, which it stands in.
    private static func name(of language: String) -> String {
        return LuminaSpeechManifest.name(ofHeard: language, interfaceLanguage: LuminaL10n.textsLanguageCode)
    }
}
