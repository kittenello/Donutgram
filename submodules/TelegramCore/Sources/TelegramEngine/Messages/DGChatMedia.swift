import Foundation
import Postbox
import SwiftSignalKit

public enum DGFavoriteVideoMessages {
    private static let collectionId = Namespaces.OrderedItemList.LocalFavoriteVideoMessages

    public static func file(in message: Message) -> TelegramMediaFile? {
        guard message.id.namespace == Namespaces.Message.Cloud,
              message.id.peerId.namespace != Namespaces.Peer.SecretChat,
              !message.localTags.contains(.donutgramDeleted),
              !message.isCopyProtected(),
              message.minAutoremoveOrClearTimeout == nil,
              message.adAttribute == nil,
              message.pendingProcessingAttribute == nil else {
            return nil
        }
        return message.media.compactMap { $0 as? TelegramMediaFile }.first(where: { $0.isInstantVideo })
    }

    private static func key(_ id: MessageId) -> MemoryBuffer {
        let buffer = WriteBuffer()
        id.encodeToBuffer(buffer)
        return MemoryBuffer(data: buffer.makeData())
    }

    private static func ids(_ postbox: Postbox) -> Signal<[MessageId], NoError> {
        let key = PostboxViewKey.orderedItemList(id: self.collectionId)
        return postbox.combinedView(keys: [key])
        |> map { view in
            (view.views[key] as? OrderedItemListView)?.items.compactMap { $0.contents.get(MessageId.self) } ?? []
        }
        |> distinctUntilChanged
    }

    public static func contains(_ engine: TelegramEngine.Messages, id: MessageId) -> Signal<Bool, NoError> {
        return self.ids(engine.account.postbox)
        |> take(1)
        |> map { $0.contains(id) }
    }

    public static func messages(_ engine: TelegramEngine.Messages) -> Signal<[Message], NoError> {
        return self.ids(engine.account.postbox)
        |> mapToSignal { ids -> Signal<[Message], NoError> in
            if ids.isEmpty {
                return .single([])
            }
            let key = PostboxViewKey.messages(Set(ids))
            let peerKeys = Set(ids.map { PostboxViewKey.cachedPeerData(peerId: $0.peerId) })
            return engine.account.postbox.combinedView(keys: [key] + Array(peerKeys))
            |> map { view in
                let messages = (view.views[key] as? MessagesView)?.messages ?? [:]
                return ids.compactMap { id in
                    guard let message = messages[id], self.file(in: message) != nil else { return nil }
                    if let view = view.views[.cachedPeerData(peerId: id.peerId)] as? CachedPeerDataView,
                       let cached = view.cachedPeerData as? CachedUserData,
                       !cached.flags.intersection([.copyProtectionEnabled, .myCopyProtectionEnabled]).isEmpty {
                        return nil
                    }
                    return message
                }
            }
        }
    }

    public static func availableMessage(_ engine: TelegramEngine.Messages, id: EngineMessage.Id) -> Signal<EngineRawMessage?, NoError> {
        return engine.account.postbox.transaction { self.availableMessage($0, id: id) }
    }

    private static func availableMessage(_ transaction: Transaction, id: MessageId) -> Message? {
        guard let message = transaction.getMessage(id), self.file(in: message) != nil else { return nil }
        if let cached = transaction.getPeerCachedData(peerId: id.peerId) as? CachedUserData,
           !cached.flags.intersection([.copyProtectionEnabled, .myCopyProtectionEnabled]).isEmpty {
            return nil
        }
        return message
    }

    public static func set(_ engine: TelegramEngine.Messages, id: MessageId, saved: Bool) -> Signal<Bool, NoError> {
        return engine.account.postbox.transaction { transaction in
            let key = self.key(id)
            if saved {
                guard self.availableMessage(transaction, id: id) != nil,
                      let entry = CodableEntry(id) else { return false }
                transaction.addOrMoveToFirstPositionOrderedItemListItem(collectionId: self.collectionId, item: OrderedItemListEntry(id: key, contents: entry), removeTailIfCountExceeds: nil)
            } else {
                transaction.removeOrderedItemListItem(collectionId: self.collectionId, itemId: key)
            }
            return true
        }
    }
}

public struct DGUnreadChat {
    public let peer: EnginePeer
    public let unreadCount: Int
    public let isMuted: Bool
    public let message: EngineRawMessage?
    public let thumbnailPath: String?
}

public extension TelegramEngine.Messages {
    func unreadChatPreviews(excluding currentPeerId: EnginePeer.Id, preferredId: EnginePeer.Id?, filter: ChatListFilterPredicate?) -> Signal<[DGUnreadChat], NoError> {
        let postbox = self.account.postbox
        return postbox.transaction { transaction in
            let peerIds = transaction.getUnreadChatListPeerIds(groupId: .root, filterPredicate: filter, additionalFilter: nil, stopOnFirstMatch: false)
            var result: [(DGUnreadChat, ChatListIndex)] = []
            for peerId in peerIds where peerId != currentPeerId {
                guard let peer = transaction.getPeer(peerId), let readState = transaction.getCombinedPeerReadState(peerId), readState.count > 0, let (_, index) = transaction.getPeerChatListIndex(peerId) else {
                    continue
                }
                var isMuted = false
                if let settings = transaction.getPeerNotificationSettings(id: peerId) as? TelegramPeerNotificationSettings, case .muted = settings.muteState {
                    isMuted = true
                }
                let message = transaction.getTopPeerMessageIndex(peerId: peerId).flatMap { transaction.getMessage($0.id) }
                var thumbnailPath: String?
                for media in message?.media ?? [] {
                    if let image = media as? TelegramMediaImage, let representation = image.representations.first(where: { $0.dimensions.width >= 60 }) ?? image.representations.last {
                        thumbnailPath = postbox.mediaBox.completedResourcePath(representation.resource)
                    }
                }
                let candidate = DGUnreadChat(peer: EnginePeer(peer), unreadCount: Int(readState.count), isMuted: isMuted, message: message, thumbnailPath: thumbnailPath)
                result.append((candidate, index))
            }
            result.sort(by: { lhs, rhs in
                if lhs.0.isMuted != rhs.0.isMuted {
                    return !lhs.0.isMuted
                }
                return lhs.1 > rhs.1
            })
            var candidates = result.map { $0.0 }
            if let preferredId, let index = candidates.firstIndex(where: { $0.peer.id == preferredId && !$0.isMuted }) {
                candidates.insert(candidates.remove(at: index), at: 0)
            }
            return Array(candidates.prefix(30))
        }
    }
}
