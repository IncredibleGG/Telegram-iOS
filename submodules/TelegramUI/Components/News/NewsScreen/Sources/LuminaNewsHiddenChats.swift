import Foundation
import SwiftSignalKit
import AccountContext
import TelegramCore
import TelegramUIPreferences

// LuminaGram: chat-lock / private folder (LuminaChatLock.swift). News shows no post of a channel that is hidden right
// now. The posts are taken out of a feed's state before its binding sees it, so everything the binding derives from the
// state agrees: the messages it loads, the rows, the unread posts and what a pull to refresh brought.

func luminaVisibleFeedEntries(_ entries: [EngineFeedEntry], hiddenPeerIds: Set<Int64>?) -> [EngineFeedEntry] {
    guard let hiddenPeerIds else {
        return entries
    }
    return entries.filter { !hiddenPeerIds.contains($0.peerId.toInt64()) }
}

func luminaVisibleFeedItems(_ items: [EngineForYouItem], hiddenPeerIds: Set<Int64>?) -> [EngineForYouItem] {
    guard let hiddenPeerIds else {
        return items
    }
    return items.filter { item in
        if case let .post(entry) = item {
            return !hiddenPeerIds.contains(entry.peerId.toInt64())
        }
        return true
    }
}

/// A feed's state without the posts of hidden channels, and how many were left out. Follows the folder as it is revealed
/// or changed.
func luminaVisibleFeedState(_ state: Signal<AddedFeedContext.State, NoError>, context: AccountContext) -> Signal<(AddedFeedContext.State, Int), NoError> {
    return combineLatest(state, LuminaChatLock.hiddenPeerIds(accountManager: context.sharedContext.accountManager))
    |> map { state, hiddenPeerIds -> (AddedFeedContext.State, Int) in
        var visibleState = state
        visibleState.entries = luminaVisibleFeedEntries(state.entries, hiddenPeerIds: hiddenPeerIds)
        return (visibleState, state.entries.count - visibleState.entries.count)
    }
}

func luminaVisibleFeedState(_ state: Signal<ForYouFeedContext.State, NoError>, context: AccountContext) -> Signal<(ForYouFeedContext.State, Int), NoError> {
    return combineLatest(state, LuminaChatLock.hiddenPeerIds(accountManager: context.sharedContext.accountManager))
    |> map { state, hiddenPeerIds -> (ForYouFeedContext.State, Int) in
        var visibleState = state
        visibleState.items = luminaVisibleFeedItems(state.items, hiddenPeerIds: hiddenPeerIds)
        return (visibleState, state.items.count - visibleState.items.count)
    }
}

/// What the left out posts add to a list's row count when the News screen asks whether a page made the list grow. A page
/// of nothing but hidden posts has to count, or a list resting at its edge would stop loading there. Only up to a limit,
/// so that a feed of hidden channels alone is not loaded to its end.
func luminaLeftOutRowCount(_ leftOutCount: Int) -> Int {
    return min(leftOutCount, 300)
}
