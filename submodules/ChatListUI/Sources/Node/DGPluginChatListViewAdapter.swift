import Foundation
import TelegramCore
import LocalizedPeerData
import DGPluginModel
import DGPluginHost
import DGPluginViewAdapters

final class DGPluginChatListViewAdapter {
    private let manager: DGPluginManager
    private let lock = NSLock()
    private var visible = Set<EnginePeer.Id>()
    private var window = Set<EnginePeer.Id>()
    private var hasHiddenRows = false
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
            self.hasHiddenRows = false
        }
        self.transformState = state
        self.lock.unlock()
        if changed { self.didChange?() }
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

    func updateVisible(_ entries: [ChatListNodeEntry], first: Int, last: Int, resumeAfterScroll: Bool = false) {
        let ids = DGPluginLocalChatProjection.visibleIds(first: first, last: last, count: entries.count) {
            self.eligible(entries[$0])?.peer.peerId
        }
        self.lock.lock()
        let changed = self.visible != ids
        self.visible = ids
        self.lock.unlock()
        // The visible window only matters to an active transform; without one, scrolling must not rebuild the list.
        if (changed || resumeAfterScroll) && self.manager.viewTransformState(slot: "chatList").active { self.didChange?() }
    }

    func apply(_ entries: [ChatListNodeEntry]) -> [ChatListNodeEntry] {
        guard self.manager.viewTransformState(slot: "chatList").active else { return entries }
        self.lock.lock()
        let visible = self.visible
        let wanted = DGPluginLocalChatProjection.window(visible: visible, retained: self.window, hasHiddenRows: self.hasHiddenRows)
        self.lock.unlock()
        guard !visible.isEmpty else { return entries }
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
        guard let candidate = runs.max(by: { $0.count < $1.count }) else { return entries }
        let pinnedIndices = Array(pinned.reversed().prefix(12))
        let selected = Array(candidate.suffix(40 - pinnedIndices.count))
        guard let first = selected.first, let last = selected.last else { return entries }
        let indices = pinnedIndices + Array(selected.reversed())
        var rows: [DGPluginLocalChatRow] = []
        var original: [String: ChatListNodeEntry.PeerEntryData] = [:]
        self.lock.lock()
        let sourceIds = Set(entries.compactMap { self.eligible($0)?.peer.peerId })
        self.handles = self.handles.filter { sourceIds.contains($0.key) }
        if self.handles.count > 128 { self.handles = self.handles.filter { wanted.contains($0.key) || visible.contains($0.key) } }
        var retainedIds = Set<EnginePeer.Id>()
        for index in indices {
            guard let row = self.eligible(entries[index]), let peer = row.peer.chatMainPeer else { continue }
            let handle = self.handles[row.peer.peerId] ?? UUID().uuidString.lowercased()
            self.handles[row.peer.peerId] = handle
            retainedIds.insert(row.peer.peerId)
            let pinned = self.isPinned(row)
            let unread = max(Int(row.readState?.count ?? 0), row.readState?.markedUnread == true ? 1 : 0)
            rows.append(DGPluginLocalChatRow(handle: handle, title: peer.compactDisplayTitle, unread: unread, pinned: pinned))
            if !pinned { original[handle] = row }
        }
        if self.window != retainedIds { self.hasHiddenRows = false }
        self.window = retainedIds
        self.lock.unlock()
        let input = DGPluginLocalChatProjection.input(rows)
        guard let output = self.manager.resolvedViewModel(slot: "chatList", input: input, update: { [weak self] in self?.didChange?() }),
              let ordered = DGPluginLocalChatProjection.handles(rows: rows, output: output) else { return entries }
        self.lock.lock()
        let expand = self.hasHiddenRows && ordered.count == rows.count && !self.visible.isSubset(of: retainedIds)
        self.hasHiddenRows = ordered.count < rows.count
        self.lock.unlock()
        if expand { DispatchQueue.main.async { [weak self] in self?.didChange?() } }
        guard output != input else { return entries }
        let replacements = ordered.compactMap { original[$0] }.reversed()
        var result = entries
        let projected = replacements.map(ChatListNodeEntry.PeerEntry)
        result.replaceSubrange(first...last, with: projected)
        for index in first..<(first + projected.count) {
            if case var .PeerEntry(row) = result[index] { row.pluginLocalRank = index; result[index] = .PeerEntry(row) }
        }
        return result
    }
}
