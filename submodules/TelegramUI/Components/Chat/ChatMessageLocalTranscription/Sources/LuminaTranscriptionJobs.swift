import Foundation
import SwiftSignalKit
import TelegramCore

/// LuminaGram: what our own voice-to-text is doing for a message. The work itself is TelegramUI's
/// (`LuminaVoiceTranscription`), which the message nodes can't reach. They draw their button from what is here and from
/// nothing else, so it turns for as long as a job runs, also in a node made while it does, and never longer, however the
/// job ends.
///
/// Main queue.
public final class LuminaTranscriptionJobs {
    public enum State: Equatable {
        /// Waiting for its turn, listening or writing.
        case working
        /// 0...1: a speech model is downloading for it.
        case downloading(Double)
        /// The text is stored, and on its way to the message.
        case delivered
    }

    public static let shared = LuminaTranscriptionJobs()

    private struct Key: Hashable {
        let accountPeerId: EnginePeer.Id
        let messageId: EngineMessage.Id
    }

    /// A stored text shows up at once; if it never does (the message was deleted), nothing waits for it after this.
    private static let deliveryTime = 3.0

    private var states: [Key: State] = [:]
    private let value = ValuePromise<[Key: State]>([:], ignoreRepeated: true)

    private init() {
    }

    /// Nil: no job.
    public func state(accountPeerId: EnginePeer.Id, messageId: EngineMessage.Id) -> Signal<State?, NoError> {
        let key = Key(accountPeerId: accountPeerId, messageId: messageId)
        return self.value.get()
        |> map { states -> State? in
            return states[key]
        }
        |> distinctUntilChanged
    }

    public func set(_ state: State?, accountPeerId: EnginePeer.Id, messageId: EngineMessage.Id) {
        let key = Key(accountPeerId: accountPeerId, messageId: messageId)
        self.states[key] = state
        self.value.set(self.states)

        if state == .delivered {
            Queue.mainQueue().after(LuminaTranscriptionJobs.deliveryTime, { [weak self] in
                guard let self, self.states[key] == .delivered else {
                    return
                }
                self.states[key] = nil
                self.value.set(self.states)
            })
        }
    }
}
