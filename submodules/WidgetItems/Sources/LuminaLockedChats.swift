import Foundation

// LuminaGram: chat-lock / private folder (LuminaChatLock.swift). The widgets show chats, the intents extension offers
// chats for them and reads unread messages out, all of it outside the app, where a locked chat must not turn up. They
// cannot tell by themselves which ones are locked: that is in the app's settings, and whether there is a secret code at
// all is in the app's Keychain, which extensions don't see. So the app leaves the list beside the other files it writes
// for its extensions. Ids of chats (PeerId.toInt64()) and nothing else: never the code. Without the file nothing is left
// out.

public func luminaLockedChatsPath(rootPath: String) -> String {
    return rootPath + "/luminaLockedChats.json"
}

public func luminaLockedChats(rootPath: String) -> Set<Int64> {
    guard let data = try? Data(contentsOf: URL(fileURLWithPath: luminaLockedChatsPath(rootPath: rootPath))), let peerIds = try? JSONDecoder().decode(Set<Int64>.self, from: data) else {
        return Set()
    }
    return peerIds
}

/// nil: there is nothing to leave out.
public func storeLuminaLockedChats(_ peerIds: Set<Int64>?, rootPath: String) {
    let path = luminaLockedChatsPath(rootPath: rootPath)
    if let peerIds, let data = try? JSONEncoder().encode(peerIds) {
        let _ = try? data.write(to: URL(fileURLWithPath: path), options: [.atomic])
    } else {
        let _ = try? FileManager.default.removeItem(atPath: path)
    }
}
