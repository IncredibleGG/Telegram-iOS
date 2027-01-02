import Foundation

// LuminaGram: chat-lock / private folder. Which chats are hidden is decided above this module (LuminaChatLock.swift in
// TelegramUIPreferences), the queries here are given their ids. What they do with them is kept free of database types.

/// The first position after `start` that does not belong to a hidden chat. `next` gives the position that follows one
/// (from nil: the first of all), nil at the end. A hidden chat does not end the search, it goes on behind it.
func luminaFirstVisiblePosition<Position>(after start: Position?, next: (Position?) -> Position?, isHidden: (Position) -> Bool) -> Position? {
    var current = start
    while let position = next(current) {
        if !isHidden(position) {
            return position
        }
        current = position
    }
    return nil
}

/// The newest of the chats' last messages (`lastItems`), not counting hidden chats. nil when no other chat has one.
func luminaNewestVisibleItem<Id: Hashable, Item>(of ids: [Id], lastItems: [Id: Item], isHidden: (Id) -> Bool, isOlder: (Item, Item) -> Bool) -> Item? {
    return ids.compactMap { id -> Item? in
        return isHidden(id) ? nil : lastItems[id]
    }.max(by: isOlder)
}
