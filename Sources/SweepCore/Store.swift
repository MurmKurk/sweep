import Foundation

/// Remembers a set of items from one start to the next: the ones you kept, or the ones you swept but did not move yet.
/// Only identifiers are stored: no names, no dates, nothing from the photos themselves.
public final class Store {
    public private(set) var ids: Set<String>
    private let url: URL
    private var dirty = false

    public init(url: URL) {
        self.url = url
        if let data = try? Data(contentsOf: url), let known = try? JSONDecoder().decode([String].self, from: data) {
            ids = Set(known)
        } else {
            ids = []
        }
    }

    public static var defaultURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Sweep/kept.json")
    }

    public func set(_ id: String, _ isIn: Bool) {
        let changed = isIn ? ids.insert(id).inserted : (ids.remove(id) != nil)
        if changed { dirty = true }
    }

    public func forgetAll() {
        guard !ids.isEmpty else { return }
        ids = []
        dirty = true
        flush()
    }

    /// Writes only when something changed. The file is replaced in one step, so a crash cannot leave half of it.
    public func flush() {
        guard dirty else { return }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(ids.sorted()).write(to: url, options: .atomic)
            dirty = false
        } catch {
            // Keep `dirty` set: the next flush tries again. Losing this file only means these items show up again.
        }
    }
}

/// File sizes seen before, so the next start does not have to ask the Photos service again.
/// Stored per item with its modification date: an edit changes the date, so the size is asked again.
public final class SizeCache {
    public struct Entry: Codable, Equatable, Sendable {
        public let modified: TimeInterval
        public let bytes: Int64
        public init(modified: TimeInterval, bytes: Int64) { self.modified = modified; self.bytes = bytes }
    }

    public private(set) var entries: [String: Entry]
    private let url: URL

    public init(url: URL) {
        self.url = url
        if let data = try? Data(contentsOf: url), let decoded = try? JSONDecoder().decode([String: Entry].self, from: data) {
            entries = decoded
        } else {
            entries = [:]
        }
    }

    public static var defaultURL: URL {
        Store.defaultURL.deletingLastPathComponent().appendingPathComponent("sizes.json")
    }

    /// Replaces everything, so items that are gone from the library drop out of the file too.
    public func replace(with new: [String: Entry]) {
        guard new != entries else { return }
        entries = new
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(new).write(to: url, options: .atomic)
        } catch {
            // Only costs a slower next start.
        }
    }
}
