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

    /// A message for as long as it is the same one in the chat (`stableId`). Its id won't do: a message that is being sent
    /// gets another one when it arrives, and a job that runs then is still its job.
    public struct Key: Hashable {
        private let accountPeerId: EnginePeer.Id
        private let peerId: EnginePeer.Id
        private let stableId: UInt32
        /// For a message that isn't stored: it has no stable id, and its own doesn't change.
        private let messageId: EngineMessage.Id?

        public init(accountPeerId: EnginePeer.Id, message: EngineMessage) {
            self.accountPeerId = accountPeerId
            self.peerId = message.id.peerId
            self.stableId = message.stableId
            self.messageId = message.stableId == 0 ? message.id : nil
        }
    }

    public static let shared = LuminaTranscriptionJobs()

    /// A stored text shows up at once; if it never does (the message was deleted), nothing waits for it after this.
    private static let deliveryTime = 3.0

    private var states: [Key: State] = [:]
    private let value = ValuePromise<[Key: State]>([:], ignoreRepeated: true)

    private init() {
    }

    /// Nil: no job.
    public func state(_ key: Key) -> Signal<State?, NoError> {
        return self.value.get()
        |> map { states -> State? in
            return states[key]
        }
        |> distinctUntilChanged
    }

    public func set(_ state: State?, for key: Key) {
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
