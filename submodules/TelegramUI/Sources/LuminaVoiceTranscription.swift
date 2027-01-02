import Foundation
import Display
import Postbox
import SwiftSignalKit
import TelegramCore
import TelegramUIPreferences
import TelegramPresentationData
import AccountContext
import TranslateUI
import NaturalLanguage
import ChatInputDictationEngine
import LuminaSpeechEngine
import ChatMessageLocalTranscription

// LuminaGram: voice-to-text. Writes what is said in a voice or round video message ENTIRELY ON THE DEVICE, and shows
// it through Telegram's OWN transcription UI (the AudioTranscriptionMessageAttribute that
// ChatMessageInteractiveFileNode / ChatMessageInteractiveInstantVideoNode already render), stored in the local Postbox
// the SAME way the official on-device transcription stores its own (storeLocallyTranscribedAudio). There is no
// `messages.transcribeAudio` RPC, so this never touches Telegram's premium trial or quota, and the sound never leaves
// the device, whichever engine is chosen (`LuminaSettings.sttEngine`):
//  - TinyASR, the default: the library the official client ships for its on-device speech to text, with the same models
//    from our own mirror (LuminaSpeechEngine), so it works without the server's list of models, the `speech_to_text`
//    app config and its killswitch. It hears by itself which language is spoken.
//  - Apple Speech, as before (LuminaAppleSpeech).
// The way from the tap to the text is in LuminaTranscriber. Here is what goes with it: which messages, what their
// author writes in, how the text is stored, and its translation.
public enum LuminaVoiceTranscription {
    /// "Auto-transcribe" leaves longer messages to a tap.
    private static let longestAutomatic = 600.0

    /// True when `message` carries a voice note or round video that this feature can act on. One that is there to be
    /// played once too, as always: it has no button, and "Transcribe" is in its menu.
    public static func isApplicable(to message: Message) -> Bool {
        return voiceFile(in: message) != nil
    }

    /// Entry point of the button on the message and of its context menu, through
    /// `ChatControllerInteraction.requestLocalVoiceTranscription`. `controller`: the chat, where what has to be asked or
    /// said about it is shown.
    public static func transcribe(context: AccountContext, message: Message, controller: ViewController) {
        guard let file = voiceFile(in: message) else {
            return
        }
        LuminaTranscriber.shared.transcribe(context: context, message: EngineMessage(message), file: file, controller: controller)
    }

    /// "Auto-transcribe in translated chats": `message` is on the screen of a chat that has translation on. Nothing is
    /// asked, downloaded or said for it: where a speech model is missing, it waits for a tap.
    public static func transcribeAutomatically(context: AccountContext, message: Message) {
        guard let file = voiceFile(in: message), file.isVoice else {
            return
        }
        // Not one that is there to be played once: nobody asked for a text of it that stays.
        guard message.minAutoremoveOrClearTimeout != viewOnceTimeout else {
            return
        }
        guard message.id.namespace == Namespaces.Message.Cloud, message.effectivelyIncoming(context.account.peerId) else {
            return
        }
        guard !message.attributes.contains(where: { $0 is AudioTranscriptionMessageAttribute }) else {
            return
        }
        guard (LuminaMessageAudio.duration(of: file) ?? 0.0) <= longestAutomatic else {
            return
        }
        LuminaTranscriber.shared.transcribeAutomatically(context: context, message: EngineMessage(message), file: file)
    }

    private static func voiceFile(in message: Message) -> TelegramMediaFile? {
        for media in message.media {
            if let file = media as? TelegramMediaFile, file.isVoice || file.isInstantVideo {
                return file
            }
        }
        return nil
    }

    // MARK: - A message on its way

    // A message that is being sent has its button too, and a job may take longer than the sending: then the message has
    // got another id and its sound file another place when the job wants them.

    /// The message's sound file for a job to keep, whatever becomes of the message in the meantime. `message` may be from
    /// some time ago ("Try Again"). `downloading`: see `LuminaMessageAudio.file`.
    static func audio(context: AccountContext, message: Message, file: TelegramMediaFile, downloading: Bool) -> Signal<LuminaMessageAudio.File, LuminaMessageAudio.Failure> {
        return audio(context: context, message: message, file: file, downloading: downloading, attemptsLeft: 2)
    }

    private static func audio(context: AccountContext, message: Message, file: TelegramMediaFile, downloading: Bool, attemptsLeft: Int) -> Signal<LuminaMessageAudio.File, LuminaMessageAudio.Failure> {
        return context.account.postbox.transaction { transaction -> (message: Message, file: TelegramMediaFile, audio: LuminaMessageAudio.File?) in
            let current = currentId(of: message, transaction: transaction).flatMap { transaction.getMessage($0) } ?? message
            let file = voiceFile(in: current) ?? file
            // If it is here: it is moved only after the message has changed, which is after this.
            let audio = context.account.postbox.mediaBox.completedResourcePath(file.resource).flatMap { LuminaMessageAudio.File(media: file, path: $0) }
            return (current, file, audio)
        }
        |> castError(LuminaMessageAudio.Failure.self)
        |> mapToSignal { current, file, audio -> Signal<LuminaMessageAudio.File, LuminaMessageAudio.Failure> in
            if let audio {
                return .single(audio)
            }
            return LuminaMessageAudio.file(context: context, message: EngineMessage(current), media: file, downloading: downloading)
        }
        |> `catch` { failure -> Signal<LuminaMessageAudio.File, LuminaMessageAudio.Failure> in
            // It was here and was moved at that very moment: the message says where it is now.
            guard failure == .unreadable, attemptsLeft > 0 else {
                return .fail(failure)
            }
            return audio(context: context, message: message, file: file, downloading: downloading, attemptsLeft: attemptsLeft - 1)
        }
    }

    /// Nil: the message is gone.
    private static func currentId(of message: Message, transaction: Transaction) -> MessageId? {
        if transaction.getMessage(message.id) != nil {
            return message.id
        }
        let sentNamespace: MessageId.Namespace
        switch message.id.namespace {
        case Namespaces.Message.Local:
            sentNamespace = Namespaces.Message.Cloud
        case Namespaces.Message.ScheduledLocal:
            sentNamespace = Namespaces.Message.ScheduledCloud
        case Namespaces.Message.QuickReplyLocal:
            sentNamespace = Namespaces.Message.QuickReplyCloud
        case Namespaces.Message.WelcomeMessageLocal:
            sentNamespace = Namespaces.Message.WelcomeMessageCloud
        default:
            return nil
        }
        if let globallyUniqueId = message.globallyUniqueId, let id = transaction.messageIdForGloballyUniqueMessageId(peerId: message.id.peerId, id: globallyUniqueId) {
            return id
        }
        // Several that were sent at once keep only this. It was sent just now, so it is one of the last ones.
        var result: MessageId?
        transaction.scanTopMessages(peerId: message.id.peerId, namespace: sentNamespace, limit: 200, { sent in
            if sent.stableId == message.stableId {
                result = sent.id
                return false
            }
            return true
        })
        return result
    }

    // MARK: - Languages

    /// The app's own language, as a code: "zh-hant", "en".
    static func interfaceLanguage(context: AccountContext) -> String {
        let code = context.sharedContext.currentPresentationData.with { $0 }.strings.baseLanguageCode
        return code.hasSuffix("-raw") ? String(code.dropLast(4)) : code
    }

    // LuminaGram: the language the voice's author WRITES in, a hint at the one he speaks - read from his own recent
    // messages in this chat and recognised with NLLanguageRecognizer (the same detector chat translation uses); nil when
    // that isn't clear. Never the device's locale (which was the bug: an English device transcribed a Chinese note as
    // English garbage).

    /// For Apple Speech, which has to be told a language. When his own messages don't say, those of the others on the same
    /// side of the chat.
    static func writtenLanguage(context: AccountContext, message: Message) -> Signal<String?, NoError> {
        let detect: (String) -> String? = { text in
            guard let best = detectedLanguages(of: text).max(by: { $0.value < $1.value }), best.value >= 0.65 else { // LuminaGram: confidence floor; low-confidence guesses defer to the UI language
                return nil
            }
            return best.key.isEmpty || best.key == "und" ? nil : best.key
        }
        return self.recentTexts(context: context, message: message)
        |> map { texts in
            return detect(texts(true)) ?? detect(texts(false))
        }
    }

    /// For the engine that hears which language is spoken, as it calls it: only what he himself has written, and only when
    /// that is sure. See `LuminaSpeechLanguageChoice`.
    static func authorLanguage(context: AccountContext, message: Message) -> Signal<String?, NoError> {
        return self.recentTexts(context: context, message: message)
        |> map { texts in
            return LuminaSpeechLanguageChoice.textLanguage(of: texts(true), probabilities: detectedLanguages(of:))
        }
    }

    private static func detectedLanguages(of text: String) -> [String: Double] {
        guard !text.isEmpty else {
            return [:]
        }
        return Dictionary(uniqueKeysWithValues: luminaDetectLanguageHypotheses(text, maximum: 4).map { ($0.key.rawValue, $0.value) })
    }

    /// Links, mentions, hashtags and commands: English to the detector, whoever writes them.
    private static let noLanguage = "(?:https?://|www\\.|[@#/])\\S+"

    /// Who speaks in `message` or has written it, which is not who has forwarded it here. Nil: he doesn't want to be known.
    private static func originalAuthorId(of message: Message) -> PeerId? {
        if let forwardInfo = message.forwardInfo {
            return forwardInfo.author?.id
        }
        return message.author?.id
    }

    /// What was written in the chat lately, the newest first: by who speaks in `message` alone (`true`, nothing if he isn't
    /// known), or by everybody on the same side of the chat.
    private static func recentTexts(context: AccountContext, message: Message) -> Signal<(Bool) -> String, NoError> {
        let accountPeerId = context.account.peerId
        let voiceAuthorId = originalAuthorId(of: message)
        let voiceIncoming = message.effectivelyIncoming(accountPeerId)
        return context.account.viewTracker.aroundMessageHistoryViewForLocation(
            .peer(peerId: message.id.peerId, threadId: nil),
            index: .upperBound,
            anchorIndex: .upperBound,
            count: 40,
            fixedCombinedReadStates: nil)
        |> take(1)
        |> deliverOnMainQueue
        |> map { view, _, _ -> (Bool) -> String in
            let messages = view.entries.map(\.message)
            // authorOnly: the voice author's own recent messages - the strongest signal.
            // Otherwise others on the SAME side of the chat only (never the opposite side), so a
            // peer's voice is never hinted with the local user's own writing, and vice versa.
            return { authorOnly in
                var buffer = ""
                for m in messages.reversed() {
                    if m.id == message.id {
                        continue
                    }
                    let mIncoming = m.effectivelyIncoming(accountPeerId)
                    if authorOnly {
                        guard let voiceAuthorId, originalAuthorId(of: m) == voiceAuthorId else {
                            continue
                        }
                    } else if mIncoming != voiceIncoming {
                        continue
                    }
                    // What was translated before it was sent is in the language of the reader: what was typed counts.
                    let typed = luminaOriginalText(for: m) ?? m.text
                    let text = typed.replacingOccurrences(of: noLanguage, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
                    if text.count < 2 {
                        continue
                    }
                    buffer += text + " "
                    if buffer.count > 4000 {
                        break
                    }
                }
                return buffer
            }
        }
    }

    // MARK: - Delivery (local-only, no server RPC)

    /// Stores what was written for `message`, and then its translation where the settings ask for one. `words`: with
    /// their times, if the engine says them. `language`: the code of the one it is in, if that is known.
    static func deliver(context: AccountContext, message: Message, engine: LuminaSttEngine, text: String, words: [TinyASRWord], language: String?) {
        let _ = (store(context: context, message: message, transcript: LuminaTranscript(engine: engine.rawValue, hasTranslation: false), text: text, words: words, inPlaceOf: nil)
        |> deliverOnMainQueue).start(next: { isStored in
            // Not for a message that was deleted while its text was being made: the text is shown nowhere, so it isn't
            // sent to a translation service either.
            if isStored {
                translate(context: context, message: message, engine: engine, text: text, language: language)
            }
        })
    }

    private static func translate(context: AccountContext, message: Message, engine: LuminaSttEngine, text: String, language: String?) {
        // LuminaGram: what is said in a secret chat is never sent anywhere by itself.
        guard message.id.peerId.namespace != Namespaces.Peer.SecretChat else {
            return
        }

        // LuminaGram: the transcript's auto-translate is an automatic flow - never send a
        // transcript from Saved Messages, 777000 / verification codes or an official Telegram
        // account to the translation provider (chat, author and forward source are all checked;
        // the chat peer is resolved so the support flag counts even for my own voice notes there).
        // The on-device transcript itself is kept either way.
        let _ = (combineLatest(
            luminaSettings(context: context) |> take(1),
            luminaAutoTranslateExcludedChat(context: context, peerId: message.id.peerId)
        )
        |> deliverOnMainQueue).start(next: { settings, chatExcluded in
            guard settings.autoTranslateTranscript else {
                return
            }
            guard !chatExcluded, !luminaIsAutoTranslateExcludedMessage(accountPeerId: context.account.peerId, message: message) else {
                return
            }
            resolveReadingLanguage(context: context, peerId: message.id.peerId, settings: settings, completion: { targetLang in
                guard let targetLang, !targetLang.isEmpty else {
                    return
                }
                // LuminaGram: it was heard in the language it would be translated to.
                if let language, normalizeTranslationLanguage(language) == targetLang {
                    return
                }
                // LuminaGram: translate the transcript through the FREE engine registry
                // (default google_web, keyless) — the stock context.engine.messages.translate hits
                // the premium messages.translateText RPC and returns .premiumRequired for free users,
                // so the transcript was never translated. Same path chat translation uses.
                // LuminaGram: the keyless google_web (GTX) endpoint fails transiently (network
                // blips, HTTP 429, an occasional empty/echoed body). Chat translation hides this by
                // being re-driven by chatTranslationState and retried on the next emission; this
                // fires once, so without a retry a single blip is a permanent, visible miss for that
                // transcript. Retry a few times with backoff, treating an empty body as retryable.
                let _ = (translateTranscriptWithRetry(text: text, of: message, toLang: targetLang, context: context, attemptsLeft: 3)
                |> deliverOnMainQueue).start(next: { translated in
                    guard let translated else {
                        return
                    }
                    let translatedTrimmed = translated.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !translatedTrimmed.isEmpty, translatedTrimmed.caseInsensitiveCompare(text) != .orderedSame else {
                        return
                    }
                    // Same two-segment-in-one-string shape as the Android port (LuminaVoiceToText):
                    // the transcription slot is a plain String, so a styled sub-line can't survive
                    // persistence - a blank line separates transcript from translation instead.
                    let _ = store(context: context, message: message, transcript: LuminaTranscript(engine: engine.rawValue, hasTranslation: true), text: text + "\n\n" + translatedTrimmed, words: nil, inPlaceOf: text).start()
                })
            })
        })
    }

    // LuminaGram: retry the free google_web (GTX) translation on transient failure, mirroring the
    // recovery that chat translation gets for free via its re-driven subscription.
    private static func translateTranscriptWithRetry(text: String, of message: Message, toLang: String, context: AccountContext, attemptsLeft: Int) -> Signal<String?, NoError> {
        let attempt: Signal<String?, LuminaTranslateError> = LuminaTranslatorRegistry.current(context: context)
        |> castError(LuminaTranslateError.self)
        |> mapToSignal { engine -> Signal<LuminaTranslationResult, LuminaTranslateError> in
            return engine.translate(text: text, toLang: toLang, peerId: message.id.peerId, context: context)
        }
        |> mapToSignal { result -> Signal<String?, LuminaTranslateError> in
            let trimmedResult = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmedResult.isEmpty ? .fail(.network("empty")) : .single(result.text)
        }
        // Before every attempt: a message that was deleted in the meantime, or has got another text, sends nothing more.
        return context.account.postbox.transaction { transaction -> Bool in
            guard let messageId = currentId(of: message, transaction: transaction), let current = transaction.getMessage(messageId) else {
                return false
            }
            return transcriptText(of: current) == text
        }
        |> castError(LuminaTranslateError.self)
        |> mapToSignal { isStillThere -> Signal<String?, LuminaTranslateError> in
            return isStillThere ? attempt : .single(nil)
        }
        |> `catch` { error -> Signal<String?, NoError> in
            guard attemptsLeft > 0 else {
                return .single(nil)
            }
            let backoff: Double
            switch error {
            case .noKey, .keyRejected, .modelNotFound:
                // Configuration problems: retrying cannot help.
                return .single(nil)
            case .rateLimited:
                backoff = 1.5
            case .network, .serverError, .httpStatus, .badResponse:
                backoff = 0.6
            }
            return Signal<String?, NoError>.complete()
            |> delay(backoff, queue: Queue.concurrentDefaultQueue())
            |> then(translateTranscriptWithRetry(text: text, of: message, toLang: toLang, context: context, attemptsLeft: attemptsLeft - 1))
        }
    }

    private static func transcriptText(of message: Message) -> String? {
        return (message.attributes.first(where: { $0 is AudioTranscriptionMessageAttribute }) as? AudioTranscriptionMessageAttribute)?.text
    }

    /// Everything at once, so the message is laid out once. The transcription's id is 0, which says that no server knows
    /// it (`storeLocallyTranscribedAudio`): there is nothing to rate. `inPlaceOf`: only if that is still the message's
    /// text, which may have been made anew in the meantime. `words`: see `LuminaTranscript.stored`. It says whether the
    /// message has got it: it may be gone.
    private static func store(context: AccountContext, message: Message, transcript: LuminaTranscript, text: String, words: [TinyASRWord]?, inPlaceOf previousText: String?) -> Signal<Bool, NoError> {
        return context.account.postbox.transaction { transaction -> Bool in
            guard let messageId = currentId(of: message, transaction: transaction) else {
                return false
            }
            var isStored = false
            transaction.updateMessage(messageId, update: { currentMessage in
                if let previousText, transcriptText(of: currentMessage) != previousText {
                    return .skip
                }
                let storeForwardInfo = currentMessage.forwardInfo.flatMap(StoreMessageForwardInfo.init)
                var attributes = currentMessage.attributes.filter { !($0 is AudioTranscriptionMessageAttribute) && !($0 is DerivedDataMessageAttribute) }
                if previousText == nil, transcriptText(of: currentMessage) != text {
                    // The chat's translation is of the text before, and the bubble would go on showing it in place of
                    // this one. That of a caption alone stays.
                    attributes.removeAll(where: { attribute in
                        guard let translation = attribute as? TranslationMessageAttribute else {
                            return false
                        }
                        return currentMessage.text.isEmpty || !translation.additional.isEmpty
                    })
                }
                attributes.append(AudioTranscriptionMessageAttribute(id: 0, text: text, isPending: false, didRate: false, error: nil))
                attributes.append(DerivedDataMessageAttribute(data: transcript.stored(in: currentMessage.derivedDataAttribute?.data ?? [:], words: words)))
                isStored = true
                return .update(StoreMessage(id: currentMessage.id, customStableId: nil, globallyUniqueId: currentMessage.globallyUniqueId, groupingKey: currentMessage.groupingKey, threadId: currentMessage.threadId, timestamp: currentMessage.timestamp, flags: StoreMessageFlags(currentMessage.flags), tags: currentMessage.tags, globalTags: currentMessage.globalTags, localTags: currentMessage.localTags, forwardInfo: storeForwardInfo, authorId: currentMessage.author?.id, text: currentMessage.text, attributes: attributes, media: currentMessage.media))
            })
            return isStored
        }
    }

    // MARK: - Reading-language resolution (mirrors Android LuminaVoiceToText.readLanguage order:
    // explicit Lumina read-language setting, then the dialog's own live translation target, then
    // the device's language as a last resort)

    private static func resolveReadingLanguage(context: AccountContext, peerId: EnginePeer.Id, settings: LuminaSettings, completion: @escaping (String?) -> Void) {
        if !settings.trReadLang.isEmpty {
            completion(normalizeTranslationLanguage(settings.trReadLang))
            return
        }
        let _ = (chatTranslationState(context: context, peerId: peerId, threadId: nil)
        |> take(1)
        |> deliverOnMainQueue).start(next: { state in
            if let state, state.isEnabled, let toLang = state.toLang, !toLang.isEmpty {
                completion(normalizeTranslationLanguage(toLang))
            } else if let code = Locale.current.languageCode, !code.isEmpty {
                completion(normalizeTranslationLanguage(code))
            } else {
                completion(nil)
            }
        })
    }

    private static func luminaSettings(context: AccountContext) -> Signal<LuminaSettings, NoError> {
        return context.sharedContext.accountManager.sharedData(keys: [ApplicationSpecificSharedDataKeys.luminaSettings])
        |> map { sharedData -> LuminaSettings in
            return sharedData.entries[ApplicationSpecificSharedDataKeys.luminaSettings]?.get(LuminaSettings.self) ?? .defaultSettings
        }
    }
}
