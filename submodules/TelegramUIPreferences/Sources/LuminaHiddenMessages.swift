import Foundation
import SwiftSignalKit
import TelegramCore

// LuminaGram: chat-lock / private folder (LuminaChatLock.swift). Whether a found message belongs to a chat
// that is hidden right now. Messages from before a group became a supergroup are listed under the supergroup.
public func luminaIsHidden(_ message: EngineMessage, hiddenPeerIds: Set<Int64>?) -> Bool {
    guard let hiddenPeerIds else {
        return false
    }
    var peerId = message.id.peerId
    if let group = message.peers[peerId] as? TelegramGroup, let migrationReference = group.migrationReference {
        peerId = migrationReference.peerId
    }
    return hiddenPeerIds.contains(peerId.toInt64())
}

// LuminaGram: chat-lock / private folder. The server does not know about hidden chats, so a whole page of
// results can belong to them - and a list that stays empty never asks for its next page. In that case the next
// page is requested right away, as scrolling would do, until there is something to show, nothing is left or ten
// pages were looked through. With nothing hidden this is exactly one call of loadPage.
public func luminaSearchMessages(state: SearchMessagesState?, hiddenPeerIds: Set<Int64>?, knownMessages: [EngineMessage], remainingPages: Int = 10, loadPage: @escaping (SearchMessagesState?) -> Signal<(SearchMessagesResult, SearchMessagesState), NoError>) -> Signal<(SearchMessagesResult, SearchMessagesState), NoError> {
    if hiddenPeerIds == nil {
        return loadPage(state)
    }
    return loadPage(state)
    |> mapToSignal { result, updatedState -> Signal<(SearchMessagesResult, SearchMessagesState), NoError> in
        // Each page comes with all the messages before it.
        let messages = result.messages.map { EngineMessage($0) }
        let visibleCount = messages.filter({ !luminaIsHidden($0, hiddenPeerIds: hiddenPeerIds) }).count
        let knownVisibleCount = knownMessages.filter({ !luminaIsHidden($0, hiddenPeerIds: hiddenPeerIds) }).count
        if result.completed || remainingPages <= 1 || messages.count <= knownMessages.count || visibleCount > knownVisibleCount {
            return .single((result, updatedState))
        }
        return luminaSearchMessages(state: updatedState, hiddenPeerIds: hiddenPeerIds, knownMessages: messages, remainingPages: remainingPages - 1, loadPage: loadPage)
    }
}

/// A found page without the messages of hidden chats.
public func luminaVisibleResult(_ result: SearchMessagesResult, hiddenPeerIds: Set<Int64>?) -> SearchMessagesResult {
    if hiddenPeerIds == nil {
        return result
    }
    let messages = result.messages.filter { !luminaIsHidden(EngineMessage($0), hiddenPeerIds: hiddenPeerIds) }
    return SearchMessagesResult(messages: messages, readStates: result.readStates, threadInfo: result.threadInfo, totalCount: max(0, result.totalCount - Int32(result.messages.count - messages.count)), completed: result.completed)
}
