import Foundation
import DGPluginModel

public struct DGPluginLocalChatRow: Equatable {
    public let handle: String
    public let title: String
    public let unread: Int
    public let pinned: Bool

    public init(handle: String, title: String, unread: Int, pinned: Bool) {
        self.handle = handle
        self.title = String(decoding: title.utf16.prefix(128), as: UTF16.self)
        self.unread = min(1000000, max(0, unread))
        self.pinned = pinned
    }

    public var json: DGPluginJSON {
        return .object(["handle": .string(self.handle), "title": .string(self.title), "unread": .number(Double(self.unread)), "pinned": .bool(self.pinned)])
    }
}

public enum DGPluginLocalChatProjection {
    public static func changes<Row: Equatable, ID: Hashable>(from old: [Row], to new: [Row], id: (Row) -> ID, allUpdated: Bool) -> ([Int], [(Int, Row, Int?)], [(Int, Row, Int)]) {
        let previous = old.map(id)
        let current = new.map(id)
        let difference = current.difference(from: previous)
        let positions = Dictionary(previous.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { first, _ in first })
        var removed: [Int] = []
        var inserted = Set<Int>()
        for change in difference {
            switch change {
            case let .remove(offset, _, _): removed.append(offset)
            case let .insert(offset, _, _): inserted.insert(offset)
            }
        }
        var inserts: [(Int, Row, Int?)] = []
        var updates: [(Int, Row, Int)] = []
        for (index, row) in new.enumerated() {
            let previousIndex = positions[current[index]]
            if inserted.contains(index) {
                inserts.append((index, row, previousIndex))
            } else if let previousIndex, allUpdated || old[previousIndex] != row {
                updates.append((index, row, previousIndex))
            }
        }
        return (removed.reversed(), inserts, updates)
    }

    public static func deferTransform(scrollRequested: Bool, previousList: AnyObject?, currentList: AnyObject) -> Bool {
        return scrollRequested && previousList !== currentList
    }

    public static func displayIndices(first: Int, last: Int, count: Int) -> Range<Int> {
        let start = max(0, first)
        guard start < count, start <= last else { return 0..<0 }
        return start..<(min(count - 1, last) + 1)
    }

    public static func nativeRange(loaded: Range<Int>, indices: [Int?], peers: ClosedRange<Int>, count: Int) -> ClosedRange<Int>? {
        var lower = count
        var upper = -1
        for position in loaded.clamped(to: indices.indices) {
            guard let index = indices[position] else { continue }
            lower = min(lower, index)
            upper = max(upper, index)
        }
        guard lower <= upper else { return nil }
        return paginationRange(loaded: loaded, peers: peers, native: lower...upper, count: count)
    }

    public static func paginationRange(loaded: Range<Int>, peers: ClosedRange<Int>, native: ClosedRange<Int>, count: Int) -> ClosedRange<Int> {
        guard count > 0, !loaded.isEmpty, loaded.overlaps(peers) else { return native }
        let first = loaded.lowerBound <= peers.lowerBound ? 0 : native.lowerBound
        let last = loaded.upperBound > peers.upperBound ? count - 1 : native.upperBound
        return first...last
    }

    public static func visibleIds<ID: Hashable>(first: Int, last: Int, count: Int, idAt: (Int) -> ID?) -> Set<ID> {
        let indices = displayIndices(first: first, last: last, count: count)
        return Set(indices.prefix(40).compactMap { idAt(count - 1 - $0) })
    }

    public static func window<ID: Hashable>(visible: Set<ID>, retained: Set<ID>) -> Set<ID> {
        guard !retained.isDisjoint(with: visible) else { return visible }
        let expanded = retained.union(visible)
        return expanded.count <= 40 ? expanded : visible
    }

    public static func groupedOrder(runs: [[Int]], displayOrder: [Int]) -> [[Int]] {
        var groups = Array(repeating: [Int](), count: runs.count)
        var groupByIndex: [Int: Int] = [:]
        for (group, run) in runs.enumerated() {
            for index in run { groupByIndex[index] = group }
        }
        for index in displayOrder.reversed() {
            if let group = groupByIndex[index] { groups[group].append(index) }
        }
        return groups
    }

    public static func input(_ rows: [DGPluginLocalChatRow]) -> DGPluginJSON { return .object(["items": .array(rows.map { $0.json })]) }

    public static func handles(rows: [DGPluginLocalChatRow], output: DGPluginJSON) -> [String]? {
        guard rows.count <= 40, Set(rows.map { $0.handle }).count == rows.count, case let .array(items)? = output.objectValue?["items"], items.count <= rows.count else { return nil }
        let source = Dictionary(uniqueKeysWithValues: rows.map { ($0.handle, $0.json) })
        var handles: [String] = []
        var found = Set<String>()
        for value in items {
            guard let handle = value.objectValue?["handle"]?.stringValue, source[handle] == value, found.insert(handle).inserted else { return nil }
            handles.append(handle)
        }
        let pinned = rows.filter { $0.pinned }.map { $0.handle }
        guard Array(handles.prefix(pinned.count)) == pinned else { return nil }
        if handles.count == pinned.count, let anchor = rows.first(where: { !$0.pinned }) { handles.append(anchor.handle) }
        return handles
    }
}

public enum DGPluginEmptyPaneProjection {
    public static func ids(source: [String], knownEmpty: Set<String>, requested: Set<String>) -> [String] {
        let result = source.filter { requested.contains($0) || !knownEmpty.contains($0) }
        return result.isEmpty ? source : result
    }
}
