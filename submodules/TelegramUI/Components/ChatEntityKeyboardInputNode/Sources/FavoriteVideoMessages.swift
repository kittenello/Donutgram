import Foundation
import Postbox
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData

public enum FavoriteVideoMessages {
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

    public static func contains(_ postbox: Postbox, id: MessageId) -> Signal<Bool, NoError> {
        return self.ids(postbox)
        |> take(1)
        |> map { $0.contains(id) }
    }

    public static func messages(_ postbox: Postbox) -> Signal<[Message], NoError> {
        return self.ids(postbox)
        |> mapToSignal { ids -> Signal<[Message], NoError> in
            if ids.isEmpty {
                return .single([])
            }
            let key = PostboxViewKey.messages(Set(ids))
            let peerKeys = Set(ids.map { PostboxViewKey.cachedPeerData(peerId: $0.peerId) })
            return postbox.combinedView(keys: [key] + Array(peerKeys))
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

    public static func availableMessage(_ transaction: Transaction, id: MessageId) -> Message? {
        guard let message = transaction.getMessage(id), self.file(in: message) != nil else { return nil }
        if let cached = transaction.getPeerCachedData(peerId: id.peerId) as? CachedUserData,
           !cached.flags.intersection([.copyProtectionEnabled, .myCopyProtectionEnabled]).isEmpty {
            return nil
        }
        return message
    }

    public static func set(_ postbox: Postbox, id: MessageId, saved: Bool) -> Signal<Bool, NoError> {
        return postbox.transaction { transaction in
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

public enum FavoriteVideoMessageText {
    public static func localized(_ strings: PresentationStrings, _ russian: String, _ english: String) -> String {
        return strings.primaryComponent.languageCode.hasPrefix("ru") ? russian : english
    }
}
