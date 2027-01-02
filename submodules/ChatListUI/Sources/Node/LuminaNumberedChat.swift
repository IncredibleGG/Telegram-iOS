import Foundation

/// LuminaGram: the chat a ⌘⌥1–9 shortcut opens, `index` being 0 for the top row. `items` come as the chat list loads
/// them, the top row last. Hidden chats (LuminaChatLock.swift) have no row and are not counted; nil when the list has
/// fewer rows than asked for.
func luminaNumberedChat<Item>(in items: [Item], index: Int, isHidden: (Item) -> Bool) -> Item? {
    let visibleItems = items.filter { !isHidden($0) }
    guard index >= 0 && index < visibleItems.count else {
        return nil
    }
    return visibleItems[visibleItems.count - 1 - index]
}
