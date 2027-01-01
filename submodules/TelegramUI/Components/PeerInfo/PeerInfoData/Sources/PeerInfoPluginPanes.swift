import Foundation
import AccountContext
import TelegramCore
import PeerInfoPaneNode
import DGPluginModel
import DGPluginHost

/// Keeps both profile screens in sync with the account's profile-pane transforms.
public final class PeerInfoPluginPanes {
    private static let slot = "profile"
    private let manager: DGPluginManager
    private let initialPaneKey: PeerInfoPaneKey?
    private var transformState: DGPluginViewTransformState
    private var observer: UUID?
    public var updated: (() -> Void)?

    public init(context: AccountContext, initialPaneKey: PeerInfoPaneKey? = nil) {
        self.initialPaneKey = initialPaneKey
        let manager = DGPluginManager.shared(accountKey: String(context.account.id.int64))
        self.manager = manager
        self.transformState = manager.viewTransformState(slot: Self.slot)
        self.observer = manager.observe { [weak self] in
            guard let self else {
                return
            }
            let state = self.manager.viewTransformState(slot: Self.slot)
            let changed = state.requiresUpdate(from: self.transformState)
            self.transformState = state
            if changed {
                self.updated?()
            }
        }
    }

    deinit {
        if let observer = self.observer {
            self.manager.removeObserver(observer)
        }
    }

    public func apply(to data: PeerInfoScreenData) {
        guard data.peer?.isService != true,
              data.chatPeer?.id.namespace != Namespaces.Peer.SecretChat,
              !data.nativeAvailablePanes.isEmpty,
              self.manager.viewTransformState(slot: Self.slot).active else {
            data.applyPluginAvailablePanes(requested: nil)
            return
        }
        let items = data.nativeAvailablePanes.map { pane in
            DGPluginJSON.object(["id": .string(String(describing: pane)), "empty": .bool(data.pluginKnownEmptyPanes.contains(pane))])
        }
        let output = self.manager.transformedViewModel(slot: Self.slot, input: .object(["panes": .array(items)])) { [weak self] in
            self?.updated?()
        }
        guard case let .array(panes)? = output.objectValue?["panes"] else {
            data.applyPluginAvailablePanes(requested: nil)
            return
        }
        var ids = Set(panes.compactMap { $0.objectValue?["id"]?.stringValue })
        if let initialPaneKey { ids.insert(String(describing: initialPaneKey)) }
        data.applyPluginAvailablePanes(requested: ids)
    }
}
