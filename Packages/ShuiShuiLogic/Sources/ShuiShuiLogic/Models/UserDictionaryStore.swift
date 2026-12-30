import Foundation
import SQLite3

/// Persistent SQLite3 user dictionary store for desktop (macOS) `StandaloneChineseEngine`.
///
/// - Default macOS path: `~/Library/Application Support/ShuiShuiInput/UserDict/userdict.sqlite`
///   (overridden to `<SS_TEST_ROOT>/UserDict/userdict.sqlite` when `SS_TEST_ROOT` is set).
/// - Holds tens of thousands of user entries with time-decayed effective frequency scoring
///   and maintains an in-memory hot map so keystroke decoding has zero SQLite I/O latency.
public final class UserDictionaryStore: @unchecked Sendable {
    public struct Entry: Equatable, Sendable {
        public let code: String
        public let text: String
        public let count: Int
        public let lastUsed: TimeInterval
        public let effectiveScore: Int
    }

    private static let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    public static let defaultMaxEntries = 50_000
    public static let defaultHalfLifeDays = 30.0

    public let databaseURL: URL
    public let maxEntries: Int
    public let halfLifeDays: Double

    private let lock = NSLock()
    private var db: OpaquePointer?
    private var cache: [String: [String: Entry]] = [:]
    private var loaded = false

    public static func defaultMacDatabaseURL(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        fileManager: FileManager = .default
    ) -> URL {
        if let testRoot = environment["SS_TEST_ROOT"], !testRoot.isEmpty {
            return URL(fileURLWithPath: testRoot, isDirectory: true)
                .appendingPathComponent("UserDict", isDirectory: true)
                .appendingPathComponent("userdict.sqlite")
        }
        let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport
            .appendingPathComponent("ShuiShuiInput", isDirectory: true)
            .appendingPathComponent("UserDict", isDirectory: true)
            .appendingPathComponent("userdict.sqlite")
    }

    public init(
        databaseURL: URL = UserDictionaryStore.defaultMacDatabaseURL(),
        maxEntries: Int = UserDictionaryStore.defaultMaxEntries,
        halfLifeDays: Double = UserDictionaryStore.defaultHalfLifeDays
    ) {
        self.databaseURL = databaseURL
        self.maxEntries = max(100, maxEntries)
        self.halfLifeDays = max(1.0, halfLifeDays)
    }

    deinit {
        lock.lock()
        if let db {
            sqlite3_close_v2(db)
            self.db = nil
        }
        lock.unlock()
    }

    /// Loads all entries from SQLite into the in-memory hot cache if not already loaded.
    public func loadIfNeeded(now: Date = Date()) {
        lock.lock()
        defer { lock.unlock() }
        guard !loaded else { return }
        loaded = true
        guard openDatabaseLocked() else { return }
        loadAllRowsLocked(nowTimestamp: now.timeIntervalSince1970)
    }

    /// Records a committed word or synthesized phrase `(code, text)` and persists it to SQLite.
    public func record(code: String, text: String, now: Date = Date()) {
        let normalizedCode = code.lowercased().replacingOccurrences(of: "'", with: "")
        guard !normalizedCode.isEmpty, !text.isEmpty, text.count <= 12 else { return }

        lock.lock()
        defer { lock.unlock() }
        if !loaded {
            loaded = true
            _ = openDatabaseLocked()
            loadAllRowsLocked(nowTimestamp: now.timeIntervalSince1970)
        }
        let ts = now.timeIntervalSince1970
        let newCount = (cache[normalizedCode]?[text]?.count ?? 0) + 1
        let score = computeEffectiveScore(count: newCount, lastUsed: ts, now: ts)
        let entry = Entry(code: normalizedCode, text: text, count: newCount, lastUsed: ts, effectiveScore: score)
        cache[normalizedCode, default: [:]][text] = entry

        upsertRowLocked(entry)
        pruneIfNeededLocked(nowTimestamp: ts)
    }

    /// Returns a snapshot `[code: [text: effectiveScore]]` suitable for `Pinyin26Decoder`.
    public func frequencyMapSnapshot(now: Date = Date()) -> [String: [String: Int]] {
        lock.lock()
        defer { lock.unlock() }
        if !loaded {
            loaded = true
            if openDatabaseLocked() {
                loadAllRowsLocked(nowTimestamp: now.timeIntervalSince1970)
            }
        }
        let nowTs = now.timeIntervalSince1970
        var out: [String: [String: Int]] = [:]
        out.reserveCapacity(cache.count)
        for (code, words) in cache {
            var inner: [String: Int] = [:]
            inner.reserveCapacity(words.count)
            for (text, entry) in words {
                inner[text] = computeEffectiveScore(count: entry.count, lastUsed: entry.lastUsed, now: nowTs)
            }
            if !inner.isEmpty {
                out[code] = inner
            }
        }
        return out
    }

    /// Looks up ranked entries for an exact `code`, sorted by time-decayed effective score descending.
    public func entries(for code: String, now: Date = Date()) -> [Entry] {
        let normalizedCode = code.lowercased().replacingOccurrences(of: "'", with: "")
        lock.lock()
        defer { lock.unlock() }
        if !loaded {
            loaded = true
            if openDatabaseLocked() {
                loadAllRowsLocked(nowTimestamp: now.timeIntervalSince1970)
            }
        }
        guard let words = cache[normalizedCode] else { return [] }
        let nowTs = now.timeIntervalSince1970
        return words.values.map { entry in
            Entry(
                code: entry.code,
                text: entry.text,
                count: entry.count,
                lastUsed: entry.lastUsed,
                effectiveScore: computeEffectiveScore(count: entry.count, lastUsed: entry.lastUsed, now: nowTs)
            )
        }.sorted { lhs, rhs in
            if lhs.effectiveScore != rhs.effectiveScore {
                return lhs.effectiveScore > rhs.effectiveScore
            }
            return lhs.lastUsed > rhs.lastUsed
        }
    }

    /// Total number of distinct `(code, text)` entries currently stored.
    public var totalEntryCount: Int {
        lock.lock()
        defer { lock.unlock() }
        if !loaded {
            loaded = true
            if openDatabaseLocked() {
                loadAllRowsLocked(nowTimestamp: Date().timeIntervalSince1970)
            }
        }
        return cache.values.reduce(0) { $0 + $1.count }
    }

    /// Clears all persisted user dictionary entries from SQLite and memory.
    public func reset() {
        lock.lock()
        defer { lock.unlock() }
        cache.removeAll()
        loaded = true
        if openDatabaseLocked(), let db {
            sqlite3_exec(db, "DELETE FROM entries;", nil, nil, nil)
        }
    }

    /// Forces a WAL checkpoint so all writes are flushed cleanly to the main database file.
    public func flush() {
        lock.lock()
        defer { lock.unlock() }
        if let db {
            sqlite3_wal_checkpoint_v2(db, nil, SQLITE_CHECKPOINT_PASSIVE, nil, nil)
        }
    }

    // MARK: - Scoring & SQLite Internals

    private func computeEffectiveScore(count: Int, lastUsed: TimeInterval, now: TimeInterval) -> Int {
        let ageDays = max(0.0, (now - lastUsed) / 86_400.0)
        let decay = pow(0.5, ageDays / halfLifeDays)
        // Base weight scales smoothly with count and recency, keeping scores >= 1 for recent hits.
        let weighted = (Double(count) * 100.0) * decay
        return max(1, Int(weighted.rounded()))
    }

    @discardableResult
    private func openDatabaseLocked() -> Bool {
        if db != nil { return true }
        let dir = databaseURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(databaseURL.path, &handle, flags, nil) == SQLITE_OK, let handle else {
            if let handle { sqlite3_close_v2(handle) }
            return false
        }
        sqlite3_busy_timeout(handle, 1000)
        let schemaSQL = """
        PRAGMA journal_mode=WAL;
        PRAGMA synchronous=NORMAL;
        CREATE TABLE IF NOT EXISTS entries (
            code TEXT NOT NULL,
            text TEXT NOT NULL,
            count INTEGER NOT NULL,
            last_used REAL NOT NULL,
            PRIMARY KEY (code, text)
        );
        CREATE INDEX IF NOT EXISTS idx_entries_code ON entries(code);
        CREATE INDEX IF NOT EXISTS idx_entries_last_used ON entries(last_used);
        """
        guard sqlite3_exec(handle, schemaSQL, nil, nil, nil) == SQLITE_OK else {
            sqlite3_close_v2(handle)
            return false
        }
        self.db = handle
        return true
    }

    private func loadAllRowsLocked(nowTimestamp: TimeInterval) {
        guard let db else { return }
        cache.removeAll(keepingCapacity: true)
        var stmt: OpaquePointer?
        let sql = "SELECT code, text, count, last_used FROM entries;"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
        defer { sqlite3_finalize(stmt) }

        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let cCode = sqlite3_column_text(stmt, 0),
                  let cText = sqlite3_column_text(stmt, 1)
            else { continue }
            let code = String(cString: cCode)
            let text = String(cString: cText)
            let count = Int(sqlite3_column_int64(stmt, 2))
            let lastUsed = sqlite3_column_double(stmt, 3)
            let score = computeEffectiveScore(count: count, lastUsed: lastUsed, now: nowTimestamp)
            cache[code, default: [:]][text] = Entry(
                code: code,
                text: text,
                count: count,
                lastUsed: lastUsed,
                effectiveScore: score
            )
        }
    }

    private func upsertRowLocked(_ entry: Entry) {
        guard let db else { return }
        var stmt: OpaquePointer?
        let sql = """
        INSERT INTO entries (code, text, count, last_used)
        VALUES (?1, ?2, ?3, ?4)
        ON CONFLICT(code, text) DO UPDATE SET
            count = excluded.count,
            last_used = excluded.last_used;
        """
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_text(stmt, 1, entry.code, -1, Self.sqliteTransient)
        sqlite3_bind_text(stmt, 2, entry.text, -1, Self.sqliteTransient)
        sqlite3_bind_int64(stmt, 3, Int64(entry.count))
        sqlite3_bind_double(stmt, 4, entry.lastUsed)
        _ = sqlite3_step(stmt)
    }

    private func pruneIfNeededLocked(nowTimestamp: TimeInterval) {
        let total = cache.values.reduce(0) { $0 + $1.count }
        guard total > maxEntries else { return }
        let targetKeep = Int(Double(maxEntries) * 0.9)
        var all: [Entry] = []
        all.reserveCapacity(total)
        for words in cache.values {
            for e in words.values {
                all.append(Entry(
                    code: e.code,
                    text: e.text,
                    count: e.count,
                    lastUsed: e.lastUsed,
                    effectiveScore: computeEffectiveScore(count: e.count, lastUsed: e.lastUsed, now: nowTimestamp)
                ))
            }
        }
        all.sort { a, b in
            if a.effectiveScore != b.effectiveScore { return a.effectiveScore > b.effectiveScore }
            return a.lastUsed > b.lastUsed
        }
        let toDelete = all.dropFirst(targetKeep)
        guard !toDelete.isEmpty else { return }

        for item in toDelete {
            cache[item.code]?.removeValue(forKey: item.text)
            if cache[item.code]?.isEmpty == true {
                cache.removeValue(forKey: item.code)
            }
        }

        if let db {
            sqlite3_exec(db, "BEGIN IMMEDIATE TRANSACTION;", nil, nil, nil)
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "DELETE FROM entries WHERE code = ?1 AND text = ?2;", -1, &stmt, nil) == SQLITE_OK, let stmt {
                for item in toDelete {
                    sqlite3_reset(stmt)
                    sqlite3_bind_text(stmt, 1, item.code, -1, Self.sqliteTransient)
                    sqlite3_bind_text(stmt, 2, item.text, -1, Self.sqliteTransient)
                    _ = sqlite3_step(stmt)
                }
                sqlite3_finalize(stmt)
            }
            sqlite3_exec(db, "COMMIT;", nil, nil, nil)
        }
    }
}
