import Foundation
import Postbox
import DGSimpleSettings
import SwiftSignalKit

private struct DonutgramExplicitPeerRead: Codable {
    let mark: UInt64
}

private func donutgramExplicitPeerReadKey(_ peerId: PeerId) -> ValueBoxKey {
    // Donutgram's preference keys start at 500. The peer-specific suffix keeps the
    // permission in the same account and transaction as the queued read.
    let key = ValueBoxKey(length: 12)
    key.setInt32(0, value: 501)
    key.setInt64(4, value: peerId.toInt64())
    return key
}

func donutgramAuthorizePeerRead(transaction: Transaction, peerId: PeerId, through mark: UInt64) {
    guard case .Push? = transaction.getIncomingReadStateSynchronizationOperation(peerId) else {
        return
    }
    let key = donutgramExplicitPeerReadKey(peerId)
    if let current = transaction.getPreferencesEntry(key: key)?.get(DonutgramExplicitPeerRead.self), current.mark >= mark {
        return
    }
    transaction.setPreferencesEntry(key: key, value: PreferencesEntry(DonutgramExplicitPeerRead(mark: mark)))
}

func donutgramClearPeerReadAuthorization(transaction: Transaction, peerId: PeerId, through mark: UInt64) {
    let key = donutgramExplicitPeerReadKey(peerId)
    if let current = transaction.getPreferencesEntry(key: key)?.get(DonutgramExplicitPeerRead.self), current.mark <= mark {
        transaction.setPreferencesEntry(key: key, value: nil)
    }
}

func donutgramPeerReadMark(_ index: MessageIndex) -> UInt64 {
    return syncCoreReadMark(index.id.namespace == Namespaces.Message.SecretIncoming ? index.timestamp : index.id.id)
}

func donutgramGhostReadBlocking() -> Signal<Bool, NoError> {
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
}

/// Cancels an automatic attempt, including its retry, while Ghost is hiding receipts.
/// The unsent pre-Ghost read stays queued and can sync when receipts are permitted again.
func donutgramPeerReadRespectingGhostMode<Value, Failure>(_ request: Signal<Value, Failure>, postbox: Postbox, peerId: PeerId, readState: PeerReadState) -> Signal<Value, Failure> {
    let key = donutgramExplicitPeerReadKey(peerId)
    let mark = syncCoreReadMark(readState)
    let isAuthorized = postbox.preferencesView(keys: [key])
    |> map { view -> Bool in
        return view.values[key]?.get(DonutgramExplicitPeerRead.self).map { $0.mark >= mark } ?? false
    }
    |> distinctUntilChanged
    return combineLatest(queue: Queue(), donutgramGhostReadBlocking(), isAuthorized)
    |> map { isBlocked, isAuthorized in
        return isAuthorized || (!isBlocked && !donutgramGhostModeBlocksContentReads())
    }
    |> distinctUntilChanged
    |> castError(Failure.self)
    |> mapToSignal { allowed in
        return allowed ? request : .never()
    }
    |> take(1)
}
