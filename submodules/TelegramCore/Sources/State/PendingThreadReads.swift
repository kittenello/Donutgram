import Foundation
import Postbox
import SwiftSignalKit
internal import TelegramApi
import MtProtoKit
import DGSimpleSettings

// M6's decision 0, R-6: a read of a forum topic, a comment thread or a monoforum's saved dialog (`messages.readDiscussion`,
// `messages.readSavedHistory`) was sent once and forgotten, so a failure lost it. It is now kept, across launches, in
// `PreferencesKeys.pendingThreadReads` (one item per chat and thread, the highest mark kept), written in the transaction
// that moves the local mark, and `managedThreadReadPushes` (app only, `AccountTaskManager`, beside the read-state
// manager) pushes each until the server has it: a transient error is asked again with the account's backoff, a definite
// answer drops it, logged.
//
// A preferences entry, as `PreferencesKeys.pendingForumThreadInfos` (ForumThreadInfoRetry.swift), rather than an
// operation-log tag: the set is small (one item per thread read since the last push), coalescing is keep-highest per
// (peer, thread), which one dictionary-like list expresses directly, and the item carries its own mark, while Postbox's
// read-state table has one slot per peer and no thread.

/// The thread reads still to reach the server.
struct PendingThreadReads: Codable, Equatable {
    struct Item: Codable, Equatable {
        var peerId: Int64
        var threadId: Int64
        var maxId: Int32
        var isExplicit: Bool?

        init(peerId: Int64, threadId: Int64, maxId: Int32, isExplicit: Bool? = nil) {
            self.peerId = peerId
            self.threadId = threadId
            self.maxId = maxId
            self.isExplicit = isExplicit
        }
    }

    var items: [Item]
}

private func pendingThreadReadItems(_ entry: PreferencesEntry?) -> [PendingThreadReads.Item] {
    return entry?.get(PendingThreadReads.self)?.items ?? []
}

/// Queues a read of `peerId`'s thread `threadId` up to `maxId`, keeping the highest mark queued for the thread. Pushed
/// by `managedThreadReadPushes`: `messages.readSavedHistory` for a monoforum (the thread is the sub-peer),
/// `messages.readDiscussion` otherwise.
func addPendingThreadRead(transaction: Transaction, peerId: PeerId, threadId: Int64, maxId: Int32, isExplicit: Bool = false) {
    transaction.updatePreferencesEntry(key: PreferencesKeys.pendingThreadReads, { entry in
        var items = pendingThreadReadItems(entry)
        if let index = items.firstIndex(where: { $0.peerId == peerId.toInt64() && $0.threadId == threadId }) {
            if items[index].maxId >= maxId {
                if isExplicit && items[index].isExplicit != true {
                    items[index].isExplicit = true
                    return PreferencesEntry(PendingThreadReads(items: items))
                }
                return entry
            }
            items[index].maxId = maxId
            if isExplicit {
                items[index].isExplicit = true
            }
        } else {
            items.append(PendingThreadReads.Item(peerId: peerId.toInt64(), threadId: threadId, maxId: maxId, isExplicit: isExplicit ? true : nil))
        }
        return PreferencesEntry(PendingThreadReads(items: items))
    })
}

/// Completes once no read of `peerId`'s thread `threadId` is queued: the server has it, or definitely refused it.
func pendingThreadReadPushed(postbox: Postbox, peerId: PeerId, threadId: Int64) -> Signal<Never, NoError> {
    return postbox.preferencesView(keys: [PreferencesKeys.pendingThreadReads])
    |> map { view -> Bool in
        return pendingThreadReadItems(view.values[PreferencesKeys.pendingThreadReads]).contains(where: { $0.peerId == peerId.toInt64() && $0.threadId == threadId })
    }
    |> filter { queued in
        return !queued
    }
    |> take(1)
    |> ignoreValues
}

/// Drops the thread's queued read when it is at or below `maxId`, the mark the server has (or definitely refused); a
/// higher one queued since stays.
private func removePendingThreadRead(transaction: Transaction, item: PendingThreadReads.Item, ghostSuppressed: Bool = false) {
    transaction.updatePreferencesEntry(key: PreferencesKeys.pendingThreadReads, { entry in
        let items = pendingThreadReadItems(entry)
        let updated = items.filter { stored in
            guard stored.peerId == item.peerId && stored.threadId == item.threadId && stored.maxId <= item.maxId else {
                return true
            }
            if ghostSuppressed && stored.isExplicit == true {
                return true
            }
            return false
        }
        if updated == items {
            return entry
        }
        return PreferencesEntry(PendingThreadReads(items: updated))
    })
}

private func sendThreadRead<Result>(_ request: Signal<Result, MTRpcError>, item: PendingThreadReads.Item, accountPeerId: PeerId?, describe: @escaping () -> String) -> Signal<Bool, NoError> {
    let attempt = deferred { () -> Signal<Bool, MTRpcError> in
        if item.isExplicit != true && donutgramGhostModeBlocksContentReads() {
            return .single(true)
        }
        return request
        |> map { _ -> Bool in
            if let accountPeerId {
                donutgramRequestGhostOfflineAfterAction(accountPeerId: accountPeerId)
            }
            return false
        }
    }
    let sent = readStateRequestRetryingTransientErrors(attempt, describe: describe)
    |> map { $0 == true }
    if item.isExplicit == true {
        return sent
    }
    return Signal<Bool, NoError> { subscriber in
        let observer = NotificationCenter.default.addObserver(forName: DGSimpleSettings.didChangeNotification, object: DGSimpleSettings.shared, queue: nil) { _ in
            subscriber.putNext(donutgramGhostModeBlocksContentReads())
        }
        subscriber.putNext(donutgramGhostModeBlocksContentReads())
        return ActionDisposable {
            NotificationCenter.default.removeObserver(observer)
        }
    }
    |> distinctUntilChanged
    |> mapToSignal { isBlocked in
        return isBlocked ? .single(true) : sent
    }
    |> take(1)
}

private enum ThreadReadRequest {
    case discussion(Api.InputPeer)
    case savedHistory(Api.InputPeer, Api.InputPeer)
}

/// One queued read, pushed until the server has it (a transient error asked again with the backoff), then dropped; a
/// definite answer, or a chat or sub-peer that is not stored or cannot be named, drops it, logged.
private func pushThreadRead(postbox: Postbox, network: Network, accountPeerId: PeerId?, item: PendingThreadReads.Item) -> Signal<Never, NoError> {
    if donutgramGhostModeBlocksContentReads() && item.isExplicit != true {
        return postbox.transaction { transaction -> Void in
            removePendingThreadRead(transaction: transaction, item: item, ghostSuppressed: true)
        }
        |> ignoreValues
    }
    let peerId = PeerId(item.peerId)
    return postbox.transaction { transaction -> ThreadReadRequest? in
        guard let peer = transaction.getPeer(peerId), let inputPeer = apiInputPeer(peer) else {
            return nil
        }
        if peer.isMonoForum {
            guard let subPeer = transaction.getPeer(PeerId(item.threadId)).flatMap(apiInputPeer) else {
                return nil
            }
            return .savedHistory(inputPeer, subPeer)
        }
        return .discussion(inputPeer)
    }
    |> mapToSignal { request -> Signal<Never, NoError> in
        let sent: Signal<Bool, NoError>
        switch request {
        case nil:
            Logger.shared.log("SynchronizePeerReadStates", "\(peerId) thread \(item.threadId): read to \(item.maxId) cannot be sent (the chat is not stored or cannot be named); dropped")
            sent = .single(false)
        case let .discussion(inputPeer)?:
            sent = sendThreadRead(network.request(Api.functions.messages.readDiscussion(peer: inputPeer, msgId: Int32(clamping: item.threadId), readMaxId: item.maxId)), item: item, accountPeerId: accountPeerId, describe: { "\(peerId) thread \(item.threadId): messages.readDiscussion(\(item.maxId))" })
        case let .savedHistory(inputPeer, subPeer)?:
            sent = sendThreadRead(network.request(Api.functions.messages.readSavedHistory(parentPeer: inputPeer, peer: subPeer, maxId: item.maxId)), item: item, accountPeerId: accountPeerId, describe: { "\(peerId) thread \(item.threadId): messages.readSavedHistory(\(item.maxId))" })
        }
        return sent
        |> mapToSignal { ghostSuppressed -> Signal<Never, NoError> in
            return postbox.transaction { transaction -> Void in
                removePendingThreadRead(transaction: transaction, item: item, ghostSuppressed: ghostSuppressed)
            }
            |> ignoreValues
        }
    }
}

private final class ManagedThreadReadPushesContext {
    private struct Key: Hashable {
        var peerId: Int64
        var threadId: Int64
    }

    private final class Push {
        let id: Int
        let maxId: Int32
        let isExplicit: Bool
        let disposable: Disposable

        init(id: Int, maxId: Int32, isExplicit: Bool, disposable: Disposable) {
            self.id = id
            self.maxId = maxId
            self.isExplicit = isExplicit
            self.disposable = disposable
        }

        deinit {
            self.disposable.dispose()
        }
    }

    private let queue: Queue
    private let postbox: Postbox
    private let network: Network
    private let accountPeerId: PeerId?
    private var pushes: [Key: Push] = [:]
    private var nextId = 0

    init(queue: Queue, postbox: Postbox, network: Network, accountPeerId: PeerId?) {
        self.queue = queue
        self.postbox = postbox
        self.network = network
        self.accountPeerId = accountPeerId
    }

    /// One push per thread: a running one goes on while its item is unchanged, and is replaced when the mark moves.
    func update(items: [PendingThreadReads.Item]) {
        var seen = Set<Key>()
        for item in items {
            let key = Key(peerId: item.peerId, threadId: item.threadId)
            seen.insert(key)
            let itemIsExplicit = item.isExplicit == true
            if let current = self.pushes[key], current.maxId == item.maxId && current.isExplicit == itemIsExplicit {
                continue
            }
            let id = self.nextId
            self.nextId += 1
            let disposable = MetaDisposable()
            self.pushes[key] = Push(id: id, maxId: item.maxId, isExplicit: itemIsExplicit, disposable: disposable)
            disposable.set((pushThreadRead(postbox: self.postbox, network: self.network, accountPeerId: self.accountPeerId, item: item)
            |> deliverOn(self.queue)).start(completed: { [weak self] in
                guard let self else {
                    return
                }
                if let current = self.pushes[key], current.id == id {
                    self.pushes.removeValue(forKey: key)
                }
            }))
        }
        for key in Array(self.pushes.keys) where !seen.contains(key) {
            self.pushes.removeValue(forKey: key)
        }
    }
}

/// Pushes every queued thread read (`addPendingThreadRead`) until the server has it; runs while the account does in the
/// app (`AccountTaskManager`). On the core path (`stateManager` with the Lean sync core on) the queued reads go to the
/// read state's machine as thread slots, which pushes them (M6a).
func managedThreadReadPushes(postbox: Postbox, network: Network, stateManager: AccountStateManager? = nil) -> Signal<Void, NoError> {
    if let stateManager, stateManager.usesLeanSyncCore {
        return postbox.preferencesView(keys: [PreferencesKeys.pendingThreadReads])
        |> map { view -> [PendingThreadReads.Item] in
            return pendingThreadReadItems(view.values[PreferencesKeys.pendingThreadReads])
        }
        |> distinctUntilChanged
        |> map { items -> Void in
            var stored: [SyncCoreReadStateSlot: SyncCoreReadStateStored] = [:]
            for item in items {
                stored[SyncCoreReadStateSlot(peerId: PeerId(item.peerId), threadId: item.threadId)] = SyncCoreReadStateStored(mark: syncCoreReadMark(item.maxId), push: true)
            }
            stateManager.showReadStates(stored, threads: true)
        }
    }
    let accountPeerId = stateManager?.accountPeerId
    return Signal { _ in
        let queue = Queue()
        let context = QueueLocalObject(queue: queue, generate: {
            return ManagedThreadReadPushesContext(queue: queue, postbox: postbox, network: network, accountPeerId: accountPeerId)
        })
        let disposable = (postbox.preferencesView(keys: [PreferencesKeys.pendingThreadReads])
        |> map { view -> [PendingThreadReads.Item] in
            return pendingThreadReadItems(view.values[PreferencesKeys.pendingThreadReads])
        }
        |> distinctUntilChanged
        |> deliverOn(queue)).start(next: { items in
            context.with { context in
                context.update(items: items)
            }
        })
        return ActionDisposable {
            disposable.dispose()
        }
    }
}
