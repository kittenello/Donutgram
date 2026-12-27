import Foundation
import TelegramCore
import LocalizedPeerData
import DGPluginModel
import DGPluginHost
import DGPluginViewAdapters

final class DGPluginChatListViewAdapter {
    private let manager: DGPluginManager
    private let lock = NSLock()
    private var enabled = false
    private var visible = Set<EnginePeer.Id>()
    private var window = Set<EnginePeer.Id>()
    private var hidden: [EnginePeer.Id: DGPluginLocalChatRow] = [:]
    private var handles: [EnginePeer.Id: String] = [:]
    private var observer: UUID?
    private var transformState: DGPluginViewTransformState?
    /// Asks the list to rebuild its entries. Called only when a chat-list transform appears, disappears, changes
    /// its cached results or answers asynchronously, never for unrelated plugin updates or plain scrolling.
    var didChange: (() -> Void)?

    init(accountKey: String) {
        self.manager = DGPluginManager.shared(accountKey: accountKey)
        self.observer = self.manager.observe { [weak self] in self?.managerDidUpdate() }
    }

    private func managerDidUpdate() {
        let state = self.manager.viewTransformState(slot: "chatList")
        self.lock.lock()
        let changed = state.requiresUpdate(from: self.transformState)
        if changed {
            self.window.removeAll()
            self.hidden.removeAll()
            if !state.active { self.visible.removeAll() }
        }
        self.transformState = state
        self.lock.unlock()
        if changed { self.requestUpdate() }
    }

    deinit { if let observer = self.observer { self.manager.removeObserver(observer) } }

    private func eligible(_ entry: ChatListNodeEntry) -> ChatListNodeEntry.PeerEntryData? {
        guard case let .PeerEntry(row) = entry, case .chatList = row.index, row.promoInfo == nil, !row.isSideListAllThreadsItem, row.threadInfo == nil,
              row.peer.peerId.namespace != Namespaces.Peer.SecretChat, let peer = row.peer.chatMainPeer, !peer.isService else { return nil }
        return row
    }

    private func isPinned(_ row: ChatListNodeEntry.PeerEntryData) -> Bool {
        if case let .chatList(index) = row.index { return index.pinningIndex != nil }
        return true
    }

    func setEnabled(_ enabled: Bool) {
        self.lock.lock()
        defer { self.lock.unlock() }
        guard self.enabled != enabled else { return }
        self.enabled = enabled
        if !enabled {
            self.visible.removeAll()
            self.window.removeAll()
            self.hidden.removeAll()
            self.handles.removeAll()
        }
    }

    private func requestUpdate() {
        self.lock.lock()
        let enabled = self.enabled
        self.lock.unlock()
        if enabled { self.didChange?() }
    }

    var hasTransform: Bool {
        return self.manager.viewTransformState(slot: "chatList").active
    }

    func updateVisible(_ entries: [ChatListNodeEntry], first: Int, last: Int, resumeAfterScroll: Bool = false) {
        guard self.hasTransform else { return }
        let ids = DGPluginLocalChatProjection.visibleIds(first: first, last: last, count: entries.count) {
            self.eligible(entries[$0])?.peer.peerId
        }
        self.lock.lock()
        guard self.enabled else { self.lock.unlock(); return }
        let changed = self.visible != ids
        self.visible = ids
        self.lock.unlock()
        // The visible window only matters to an active transform; without one, scrolling must not rebuild the list.
        if (changed || resumeAfterScroll) && self.manager.viewTransformState(slot: "chatList").active { self.didChange?() }
    }

    private func snapshot(_ row: ChatListNodeEntry.PeerEntryData, handle: String) -> DGPluginLocalChatRow {
        let unread = max(Int(row.readState?.count ?? 0), row.readState?.markedUnread == true ? 1 : 0)
        return DGPluginLocalChatRow(handle: handle, title: row.peer.chatMainPeer?.compactDisplayTitle ?? "", unread: unread, pinned: self.isPinned(row))
    }

    func apply(_ source: [ChatListNodeEntry]) -> [ChatListNodeEntry] {
        let state = self.manager.viewTransformState(slot: "chatList")
        guard state.active else { return source }
        self.lock.lock()
        let visible = self.visible
        let wanted = DGPluginLocalChatProjection.window(visible: visible, retained: self.window)
        let previous = self.transformState == state ? self.hidden : [:]
        self.lock.unlock()
        var hidden: [EnginePeer.Id: DGPluginLocalChatRow] = [:]
        if !previous.isEmpty {
            for entry in source {
                guard let row = self.eligible(entry), let old = previous[row.peer.peerId], self.snapshot(row, handle: old.handle) == old else { continue }
                hidden[row.peer.peerId] = old
            }
        }
        if !hidden.isEmpty {
            let peers = source.compactMap { self.eligible($0) }.filter { !self.isPinned($0) }
            if let anchor = peers.last, peers.allSatisfy({ hidden[$0.peer.peerId] != nil }) {
                hidden.removeValue(forKey: anchor.peer.peerId)
            }
        }
        let entries = hidden.isEmpty ? source : source.filter { entry in
            guard let row = self.eligible(entry) else { return true }
            return wanted.contains(row.peer.peerId) || hidden[row.peer.peerId] == nil
        }
        var runs: [[Int]] = []
        var run: [Int] = []
        var pinned: [Int] = []
        for (index, entry) in entries.enumerated() {
            guard let row = self.eligible(entry) else { if !run.isEmpty { runs.append(run); run = [] }; continue }
            if self.isPinned(row) {
                if !run.isEmpty { runs.append(run); run = [] }
                if visible.contains(row.peer.peerId) { pinned.append(index) }
            } else if wanted.contains(row.peer.peerId), run.count < 40 {
                run.append(index)
            } else if !run.isEmpty { runs.append(run); run = [] }
        }
        if !run.isEmpty { runs.append(run) }
        func retainingShown(_ entries: [ChatListNodeEntry]) -> [ChatListNodeEntry] {
            guard !hidden.isEmpty else { return entries }
            return entries.filter { entry in
                guard let row = self.eligible(entry) else { return true }
                return hidden[row.peer.peerId] == nil
            }
        }
        guard !runs.isEmpty else { return retainingShown(entries) }
        let pinnedIndices = Array(pinned.reversed().prefix(12))
        let indices = pinnedIndices + Array(runs.joined().reversed())
        var rows: [DGPluginLocalChatRow] = []
        var original: [String: Int] = [:]
        self.lock.lock()
        let sourceIds = Set(entries.compactMap { self.eligible($0)?.peer.peerId })
        self.handles = self.handles.filter { sourceIds.contains($0.key) }
        if self.handles.count > 128 { self.handles = self.handles.filter { wanted.contains($0.key) || visible.contains($0.key) } }
        var retainedIds = Set<EnginePeer.Id>()
        for index in indices {
            guard let row = self.eligible(entries[index]) else { continue }
            let handle = self.handles[row.peer.peerId] ?? UUID().uuidString.lowercased()
            self.handles[row.peer.peerId] = handle
            retainedIds.insert(row.peer.peerId)
            let snapshot = self.snapshot(row, handle: handle)
            rows.append(snapshot)
            if !snapshot.pinned { original[handle] = index }
        }
        self.window = retainedIds
        self.lock.unlock()
        let input = DGPluginLocalChatProjection.input(rows)
        guard let output = self.manager.resolvedViewModel(slot: "chatList", input: input, update: { [weak self] in self?.requestUpdate() }),
              let ordered = DGPluginLocalChatProjection.handles(rows: rows, output: output) else {
            return retainingShown(entries)
        }
        let shown = Set(ordered)
        for row in rows {
            guard let index = original[row.handle], let id = self.eligible(entries[index])?.peer.peerId else { continue }
            hidden[id] = shown.contains(row.handle) ? nil : row
        }
        self.lock.lock()
        if self.transformState == state { self.hidden = hidden }
        self.lock.unlock()
        guard output != input else { return retainingShown(entries) }
        let order = ordered.compactMap { original[$0] }
        let groups = DGPluginLocalChatProjection.groupedOrder(runs: runs, displayOrder: order)
        var result = entries
        for (run, group) in zip(runs, groups).reversed() {
            guard let first = run.first, let last = run.last else { continue }
            let projected = group.map { index -> ChatListNodeEntry in
                guard case var .PeerEntry(row) = entries[index] else { return entries[index] }
                row.isPluginProjected = true
                return .PeerEntry(row)
            }
            result.replaceSubrange(first...last, with: projected)
        }
        return retainingShown(result)
    }
}
