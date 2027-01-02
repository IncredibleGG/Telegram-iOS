import Foundation
import Security
import TelegramCore
import SwiftSignalKit

// Single-chat lock / private folder - the iOS port of desktop's Lumina::ChatLock
// (lumina/lumina_chat_lock.{h,cpp}) and Android's LuminaChatLock.java. Behaviour is meant to
// match those two exactly, field names included, so a LuminaSettings export/backup carries
// across platforms.
//
// A locked conversation is taken out of the chat list (ChatListNodeEntries.swift) and out of
// chat-list search (ChatListSearchListPaneNode.swift) until the secret code is typed into the
// search field (ChatListSearchContainerNode.swift). Reveal then lasts for the lifetime of the
// process only - it is deliberately NOT persisted, so a restart re-hides everything, exactly
// like `revealed` on the other two platforms.
//
// *** THIS IS A DISPLAY-LAYER FILTER, AND ONLY THAT (ToS 1.4) ***
//
// A hidden conversation keeps receiving messages and keeps its unread state: nothing here
// calls any read/typing/online/last-seen API, and nothing here removes the chat from the
// Postbox chat list - it only removes the row from what ChatListNodeEntriesForView() renders.
// Unread counters, folder badges and the app badge are computed elsewhere, from the Postbox
// chat list summary, and are untouched by this filter.
//
// *** FAIL OPEN, LIKE BOTH OTHER PLATFORMS ***
//
// isHidden(_:) returns false (show it) for anything it is unsure about: revealed, no code
// configured, or the peer simply not in the locked set. Losing sight of a conversation is far
// worse than briefly showing one. The one thing that is not taken for "no code" is a phone that
// is locked right now - see hasSecretCode(_:).
//
// NO VAULT-CODE FALLBACK ON iOS. Desktop and Android fall back to the disguise vault's decoy
// unlock code when no dedicated chatLockCode is set; the disguise vault is explicitly
// out of scope for the iOS App-Store build (IOS-PORT-PLAN.md), so that fallback does not
// exist here. hasSecretCode() is therefore exactly "is LuminaKeychainKey.chatLockCode set",
// and the lock context-menu action (ChatContextMenus.swift) must refuse to lock a chat when
// it is false - locking with no code would be unrecoverable, matching desktop's
// HasSecretCode-gated window_peer_menu.cpp lock action.
public enum LuminaChatLock {
    private static var revealedFlag = false
    private static let changesPipe = ValuePipe<Void>()
    private static var settingsDisposable: Disposable?
    private static var subscribedToSettings = false
    // Set by isSecretCode(_:) when it finds that no code is stored, cleared by LuminaKeychain when
    // one is being stored.
    static var foundNoSecretCode = false

    // Process-global reveal, main thread only - mirrors desktop's Revealed()/Reveal().
    public static var revealed: Bool {
        return revealedFlag
    }

    // Membership test only, independent of the reveal flag - the context menu uses this to
    // choose between "Lock" and "Unlock".
    public static func isLocked(_ peerId: Int64) -> Bool {
        return LuminaSettingsCache.settings.lockedChats.contains(peerId)
    }

    // Whether a dedicated reveal code is configured. No vault fallback on iOS - see above.
    public static func hasSecretCode() -> Bool {
        return hasSecretCode(LuminaKeychain.getData(LuminaKeychainKey.chatLockCode))
    }

    // The code is stored so that it can be read only while the phone is unlocked, but the app goes
    // on running behind the lock screen (a call, a voice message, a push) and rebuilds its lists
    // there. An item that exists and may not be read right now (errSecInteractionNotAllowed) is
    // therefore a code, or the locked chats would be back in the list after every such moment.
    // Only that one answer: with any other failure the chats are shown, because in a side-loaded
    // install the Keychain can fail for good and nobody could ever reveal them again. Without a
    // code nothing changes, a missing item is "not found" on a locked phone as well.
    static func hasSecretCode(_ lookup: LuminaKeychain.DataLookup) -> Bool {
        switch lookup {
        case let .found(data):
            return !trimmedCode(String(data: data, encoding: .utf8)).isEmpty
        case .notFound:
            return false
        case let .unavailable(status):
            return status == errSecInteractionNotAllowed
        }
    }

    private static func trimmedCode(_ text: String?) -> String {
        return (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // Should this conversation be hidden from the list and search right now? Fail-open:
    // revealed, or no code configured, or not locked all show the chat. Fine for a single
    // peer at a time (a context-menu action, say); a caller iterating many peers in one pass
    // should use hiddenPeerIdsSnapshot() instead - see its comment for why.
    public static func isHidden(_ peerId: Int64) -> Bool {
        if revealedFlag {
            return false
        }
        if !hasSecretCode() {
            return false
        }
        return isLocked(peerId)
    }

    // Precomputed once per pass, for callers that check many peers in a single pass -
    // chatListNodeEntriesForView() runs this over every row in the chat list on every
    // recompute, and hasSecretCode() reads the Keychain (a real IPC round trip to securityd,
    // unlike desktop/Android's equivalent, which is an in-memory flat_set/HashSet lookup
    // already loaded from the local prefs file). Doing that Keychain read once per recompute
    // instead of once per row is the difference between "unnoticeable" and "a real chat-list
    // scroll/redraw cost" on an account with many chats. nil means "nothing is hidden right
    // now" (revealed, no code, or nothing locked) - callers should treat nil exactly like an
    // empty set, just without allocating one.
    public static func hiddenPeerIdsSnapshot() -> Set<Int64>? {
        if revealedFlag {
            return nil
        }
        let locked = LuminaSettingsCache.settings.lockedChats
        if locked.isEmpty {
            return nil
        }
        if !hasSecretCode() {
            return nil
        }
        return Set(locked)
    }

    // hiddenPeerIdsSnapshot() for a screen that stays open while the folder is revealed or
    // changed: the current value at once (synchronously, when subscribed to on the main queue),
    // then a new one whenever it differs. ChatListSearchContainerNode.swift takes one of these
    // for the whole search screen, so the Keychain is read once per search and not once per pane
    // or query.
    public static func hiddenPeerIds(accountManager: AccountManager<TelegramAccountManagerTypes>) -> Signal<Set<Int64>?, NoError> {
        return nowAndChanges(accountManager: accountManager)
        |> map { _ -> Set<Int64>? in
            return hiddenPeerIdsSnapshot()
        }
        |> distinctUntilChanged
    }

    // For what the app itself hands to iOS: Spotlight contacts and Siri suggestions. Those stay
    // visible outside the app after the folder is hidden again, so every locked chat is left out
    // of them for as long as a secret code exists, revealed or not. nil means "nothing to leave
    // out". Leaving a chat out there strands nobody, so this one does not fail open: a code that
    // cannot be read counts as existing - the phone is locked right now, or this runs in the
    // share extension, which cannot see the app's Keychain items.
    public static func peerIdsKeptFromSystem(settings: LuminaSettings, isMainApp: Bool) -> Set<Int64>? {
        if settings.lockedChats.isEmpty {
            return nil
        }
        if isMainApp, case .notFound = LuminaKeychain.getData(LuminaKeychainKey.chatLockCode) {
            return nil
        }
        return Set(settings.lockedChats)
    }

    // The same for the app, followed: the current value, then a new one whenever it differs. The
    // secret code is in the Keychain, not in LuminaSettings: changes() tells when one is set or
    // cleared.
    public static func peerIdsKeptFromSystem(queue: Queue, accountManager: AccountManager<TelegramAccountManagerTypes>) -> Signal<Set<Int64>?, NoError> {
        return combineLatest(queue: queue, accountManager.sharedData(keys: [ApplicationSpecificSharedDataKeys.luminaSettings]), nowAndChanges(accountManager: accountManager))
        |> map { sharedData, _ -> Set<Int64>? in
            let settings = sharedData.entries[ApplicationSpecificSharedDataKeys.luminaSettings]?.get(LuminaSettings.self) ?? LuminaSettings.defaultSettings
            return peerIdsKeptFromSystem(settings: settings, isMainApp: true)
        }
        |> distinctUntilChanged
    }

    // Called by LuminaKeychain when a secret code was set for the first time or cleared (not when
    // it was replaced): locked chats are hidden only while there is one, so whatever listens to
    // changes() has to look again.
    static func secretCodeSetOrCleared() {
        Queue.mainQueue().async {
            changesPipe.putNext(())
        }
    }

    // Re-arms the folder for a fresh process. Never called automatically - `revealedFlag`
    // simply starts false on every launch, which is the re-arm.
    public static func reveal() {
        if !revealedFlag {
            revealedFlag = true
            changesPipe.putNext(())
        }
    }

    // Search-field helper: only attempts a reveal when it could actually do something (still
    // hidden, something is locked, a code exists), so a normal query is never mistaken for a
    // reveal attempt. Mirrors desktop's MaybeRevealFromQuery / Android's tryRevealFromSearch
    // exactly, including the trimmed comparison.
    @discardableResult
    public static func maybeReveal(fromQuery text: String) -> Bool {
        if revealedFlag {
            return false
        }
        if LuminaSettingsCache.settings.lockedChats.isEmpty {
            return false
        }
        if !isSecretCode(text) {
            return false
        }
        reveal()
        return true
    }

    // Whether `text` is the code and nothing else, whatever state the folder is in. A search
    // field must not search for it: the query would go to Telegram, and with the chats revealed
    // already (or none locked) maybeReveal(fromQuery:) has nothing to do and lets it pass. Always
    // false without a code. A longer text that begins with the code is an ordinary search.
    //
    // The fields ask with every character that is typed, and with a code the Keychain is read each
    // time. That there is no code is remembered, so that whoever has none pays for one read only.
    // Main thread only, as are the fields and the setting that stores the code.
    public static func isSecretCode(_ text: String) -> Bool {
        let text = trimmedCode(text)
        if text.isEmpty || foundNoSecretCode {
            return false
        }
        switch LuminaKeychain.getData(LuminaKeychainKey.chatLockCode) {
        case let .found(data):
            return text == trimmedCode(String(data: data, encoding: .utf8))
        case .notFound:
            foundNoSecretCode = true
            return false
        case .unavailable:
            return false
        }
    }

    // Adds peerId to the locked set. Callers MUST check hasSecretCode() first (see the
    // context-menu action in ChatContextMenus.swift) - this function itself does not refuse,
    // to keep it a plain, side-effect-only setter like its desktop/Android counterparts.
    public static func lock(peerId: Int64, accountManager: AccountManager<TelegramAccountManagerTypes>) {
        let _ = updateLuminaSettingsInteractively(accountManager: accountManager, { settings in
            var settings = settings
            if !settings.lockedChats.contains(peerId) {
                settings.lockedChats.append(peerId)
            }
            return settings
        }).start()
    }

    public static func unlock(peerId: Int64, accountManager: AccountManager<TelegramAccountManagerTypes>) {
        let _ = updateLuminaSettingsInteractively(accountManager: accountManager, { settings in
            var settings = settings
            settings.lockedChats.removeAll(where: { $0 == peerId })
            return settings
        }).start()
    }

    // Fires when the locked set changes (lock/unlock, from any device state restore) OR the
    // reveal flag changes OR a secret code is set or cleared. ChatListNode.swift subscribes to
    // this once to know when to recompute chatListNodeEntriesForView(); everything else (the
    // predicate above) is read fresh on every call, so this signal only needs to say "something
    // changed", never what.
    //
    // ensureSubscribed(accountManager:) is called lazily here too (mirroring
    // LuminaSettingsCache's own contract) so that a caller who only ever calls changes() -
    // never lock()/unlock(), which also touch the account manager - still gets notified when
    // lockedChats changes through some other path (e.g. a settings restore).
    public static func changes(accountManager: AccountManager<TelegramAccountManagerTypes>) -> Signal<Void, NoError> {
        ensureSubscribedToSettings(accountManager: accountManager)
        return changesPipe.signal()
    }

    // Fires at once and then whenever changes() does. It is followed on the main queue, which the
    // reveal flag and changes() belong to, also where it is part of a signal that runs elsewhere:
    // otherwise a change could fall between the first value and the subscription, and be missed.
    private static func nowAndChanges(accountManager: AccountManager<TelegramAccountManagerTypes>) -> Signal<Void, NoError> {
        return deferred { () -> Signal<Void, NoError> in
            return .single(Void())
            |> then(changes(accountManager: accountManager))
        }
        |> runOn(Queue.mainQueue())
    }

    private static func ensureSubscribedToSettings(accountManager: AccountManager<TelegramAccountManagerTypes>) {
        LuminaSettingsCache.ensureSubscribed(accountManager: accountManager)
        if subscribedToSettings {
            return
        }
        subscribedToSettings = true
        var previousLockedChats = LuminaSettingsCache.settings.lockedChats
        settingsDisposable = (LuminaSettingsCache.changes()
        |> deliverOnMainQueue).start(next: { settings in
            if settings.lockedChats != previousLockedChats {
                previousLockedChats = settings.lockedChats
                changesPipe.putNext(())
            }
        })
    }
}
