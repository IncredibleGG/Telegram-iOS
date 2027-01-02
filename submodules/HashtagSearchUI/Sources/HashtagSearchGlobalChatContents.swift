import Foundation
import UIKit
import SwiftSignalKit
import TelegramCore
import TelegramUIPreferences
import AccountContext

final class HashtagSearchGlobalChatContents: ChatCustomContentsProtocol {
    private final class Impl {
        let queue: Queue
        let context: AccountContext
        
        fileprivate var query: String {
            didSet {
                if self.query != oldValue {
                    self.updateHistoryViewRequest(reload: true)
                }
            }
        }
        private let publicPosts: Bool
        private var currentSearchState: SearchMessagesState?
        
        // LuminaGram: chat-lock / private folder (LuminaChatLock.swift). What is found in a chat that is hidden right now
        // is left out of what is shown, not of sourceHistoryView: the next page is counted from all that was found.
        fileprivate var luminaHiddenPeerIds: Set<Int64>? {
            didSet {
                if self.luminaHiddenPeerIds != oldValue {
                    self.updateHistoryViewRequest(reload: true)
                }
            }
        }
        
        private(set) var mergedHistoryView: EngineRawMessageHistoryView?
        private var sourceHistoryView: EngineRawMessageHistoryView?

        private var historyViewDisposable: Disposable?
        let historyViewStream = ValuePipe<(EngineRawMessageHistoryView, EngineViewUpdateType)>()
        private var nextUpdateIsHoleFill: Bool = false
        
        var hashtagSearchResultsUpdate: ((SearchMessagesResult, SearchMessagesState)) -> Void = { _ in }
        
        let isSearchingPromise = ValuePromise<Bool>(true)
        
        init(queue: Queue, context: AccountContext, query: String, publicPosts: Bool, luminaHiddenPeerIds: Set<Int64>?) {
            self.queue = queue
            self.context = context
            self.query = query
            self.publicPosts = publicPosts
            self.luminaHiddenPeerIds = luminaHiddenPeerIds
            
            self.updateHistoryViewRequest(reload: false)
        }
        
        deinit {
            self.historyViewDisposable?.dispose()
        }
        
        private func search(state: SearchMessagesState?, knownMessages: [EngineMessage]) -> Signal<(SearchMessagesResult, SearchMessagesState), NoError> {
            let engine = self.context.engine
            let query = self.query
            let publicPosts = self.publicPosts
            return luminaSearchMessages(state: state, hiddenPeerIds: self.luminaHiddenPeerIds, knownMessages: knownMessages, loadPage: { state in
                if publicPosts {
                    return engine.messages.searchHashtagPosts(hashtag: query, state: state)
                } else {
                    return engine.messages.searchMessages(location: .general(scope: .everywhere, groupId: nil, tags: nil, minDate: nil, maxDate: nil, folderId: nil, communityId: nil), query: query, state: state)
                }
            })
        }
        
        private func updateHistoryViewRequest(reload: Bool) {
            guard self.historyViewDisposable == nil || reload else {
                return
            }
            self.historyViewDisposable?.dispose()
            
            let search = self.search(state: nil, knownMessages: [])
            
            self.isSearchingPromise.set(true)
            self.historyViewDisposable = (search
            |> deliverOn(self.queue)).start(next: { [weak self] result in
                guard let self else {
                    return
                }
                
                let updateType: EngineViewUpdateType = .Initial

                let historyView = EngineRawMessageHistoryView(tag: nil, namespaces: .just(Set([Namespaces.Message.Cloud])), entries: result.0.messages.reversed().map { EngineRawMessageHistoryEntry(message: $0, isRead: false, location: nil, monthLocation: nil, attributes: EngineRawMutableMessageHistoryEntryAttributes(authorIsContact: false)) }, holeEarlier: !result.0.completed, holeLater: false, isLoading: false)
                self.sourceHistoryView = historyView
                self.updateHistoryView(updateType: updateType)
                                
                let visibleResult = luminaVisibleResult(result.0, hiddenPeerIds: self.luminaHiddenPeerIds)
                Queue.mainQueue().async {
                    self.currentSearchState = result.1
                    
                    self.hashtagSearchResultsUpdate((visibleResult, result.1))
                }
                
                self.historyViewDisposable?.dispose()
                self.historyViewDisposable = nil
                
                self.isSearchingPromise.set(false)
            })
        }
        
        private func updateHistoryView(updateType: EngineViewUpdateType) {
            var entries = (self.sourceHistoryView?.entries ?? []).filter { !luminaIsHidden(EngineMessage($0.message), hiddenPeerIds: self.luminaHiddenPeerIds) }
            entries.sort(by: { $0.message.index < $1.message.index })

            let mergedHistoryView = EngineRawMessageHistoryView(tag: nil, namespaces: .just(Set([Namespaces.Message.Cloud])), entries: entries, holeEarlier: self.sourceHistoryView?.holeEarlier ?? false, holeLater: false, isLoading: false)
            self.mergedHistoryView = mergedHistoryView
            
            self.historyViewStream.putNext((mergedHistoryView, updateType))
        }
        
        func loadMore() {
            guard self.historyViewDisposable == nil, let currentSearchState = self.currentSearchState, let sourceHistoryView = self.sourceHistoryView, sourceHistoryView.holeEarlier else {
                return
            }
            
            let search = self.search(state: currentSearchState, knownMessages: sourceHistoryView.entries.map { EngineMessage($0.message) })
            
            self.historyViewDisposable?.dispose()
            self.historyViewDisposable = (search
            |> deliverOn(self.queue)).startStrict(next: { [weak self] result in
                guard let self else {
                    return
                }
                
                let updateType: EngineViewUpdateType = .FillHole

                let historyView = EngineRawMessageHistoryView(tag: nil, namespaces: .just(Set([Namespaces.Message.Cloud])), entries: result.0.messages.reversed().map { EngineRawMessageHistoryEntry(message: $0, isRead: false, location: nil, monthLocation: nil, attributes: EngineRawMutableMessageHistoryEntryAttributes(authorIsContact: false)) }, holeEarlier: !result.0.completed, holeLater: false, isLoading: false)
                self.sourceHistoryView = historyView
                                                     
                self.updateHistoryView(updateType: updateType)
                
                let visibleResult = luminaVisibleResult(result.0, hiddenPeerIds: self.luminaHiddenPeerIds)
                Queue.mainQueue().async {
                    self.currentSearchState = result.1
                    
                    self.hashtagSearchResultsUpdate((visibleResult, result.1))
                }
                
                self.historyViewDisposable?.dispose()
                self.historyViewDisposable = nil
            })
        }
        
        func enqueueMessages(messages: [EnqueueMessage]) {
        }

        func deleteMessages(ids: [EngineMessage.Id]) {
            
        }
        
        func editMessage(id: EngineMessage.Id, text: String, media: RequestEditMessageMedia, entities: TextEntitiesMessageAttribute?, webpagePreviewAttribute: WebpagePreviewMessageAttribute?, disableUrlPreview: Bool) {
        }
    }
    
    var kind: ChatCustomContentsKind

    var historyView: Signal<(EngineRawMessageHistoryView, EngineViewUpdateType), NoError> {
        return self.impl.signalWith({ impl, subscriber in
            if let mergedHistoryView = impl.mergedHistoryView {
                subscriber.putNext((mergedHistoryView, .Initial))
            }
            return impl.historyViewStream.signal().start(next: subscriber.putNext)
        })
    }
    
    var searching: Signal<Bool, NoError> {
        return self.impl.signalWith({ impl, subscriber in
            return impl.isSearchingPromise.get().start(next: subscriber.putNext)
        })
    }
    
    var messageLimit: Int? {
        return nil
    }
    
    private let queue: Queue
    private let impl: QueueLocalObject<Impl>
    private var luminaHiddenPeerIdsDisposable: Disposable?
    
    init(context: AccountContext, query: String, publicPosts: Bool) {
        self.kind = .hashTagSearch(publicPosts: publicPosts)
        
        let queue = Queue()
        self.queue = queue
        let luminaHiddenPeerIds = LuminaChatLock.hiddenPeerIdsSnapshot()
        self.impl = QueueLocalObject(queue: queue, generate: {
            return Impl(queue: queue, context: context, query: query, publicPosts: publicPosts, luminaHiddenPeerIds: luminaHiddenPeerIds)
        })
        
        self.luminaHiddenPeerIdsDisposable = LuminaChatLock.hiddenPeerIds(accountManager: context.sharedContext.accountManager).startStrict(next: { [weak self] hiddenPeerIds in
            self?.impl.with { impl in
                impl.luminaHiddenPeerIds = hiddenPeerIds
            }
        })
    }
    
    deinit {
        self.luminaHiddenPeerIdsDisposable?.dispose()
    }
    
    func enqueueMessages(messages: [EnqueueMessage]) {
        
    }

    func deleteMessages(ids: [EngineMessage.Id]) {

    }
    
    func editMessage(id: EngineMessage.Id, text: String, media: RequestEditMessageMedia, entities: TextEntitiesMessageAttribute?, webpagePreviewAttribute: WebpagePreviewMessageAttribute?, disableUrlPreview: Bool) {

    }
    
    func quickReplyUpdateShortcut(value: String) {
        
    }
    
    func businessLinkUpdate(message: String, entities: [TelegramCore.MessageTextEntity], title: String?) {
        
    }
    
    func loadMore() {
        self.impl.with { impl in
            impl.loadMore()
        }
    }
    
    var hashtagSearchResultsUpdate: ((SearchMessagesResult, SearchMessagesState)) -> Void = { _ in } {
        didSet {
            self.impl.with { impl in
                impl.hashtagSearchResultsUpdate = self.hashtagSearchResultsUpdate
            }
        }
    }
    
    func hashtagSearchUpdate(query: String) {
        self.impl.with { impl in
            impl.query = query
        }
    }
}
