import CryptoKit
import Foundation
import ImageIO
import SQLite3
import UniformTypeIdentifiers

public struct Clip: Codable, Identifiable, Equatable, Sendable {
  public let id: UUID
  let source: UUID
  public let date: Date
  public let text: String?
  let digest: Data
  let size: Int
  public var pinned = false
  public var image: Bool { text == nil }
  public var isLink: Bool {
    guard let value = text, let url = URL(string: value), let scheme = url.scheme?.lowercased()
    else { return false }
    return (scheme == "https" || scheme == "http") && url.host != nil
  }
  public var label: String {
    text ?? "图片 · " + ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
  }
  static let imageLimit = 32 * 1024 * 1024
  static let textLimit = 256 * 1024
  init(source: UUID, text: String?, bytes: Data, date: Date = Date()) {
    id = UUID()
    self.source = source
    self.date = date
    self.text = text
    size = bytes.count
    digest = Data(SHA256.hash(data: bytes))
  }
  var valid: Bool {
    guard date.timeIntervalSinceNow < 300, size > 0, digest.count == 32 else { return false }
    if let text {
      return size <= Self.textLimit && text.utf8.count == size
        && Data(SHA256.hash(data: Data(text.utf8))) == digest
    }
    return size <= Self.imageLimit
  }
  func matches(_ bytes: Data) -> Bool {
    bytes.count == size && Data(SHA256.hash(data: bytes)) == digest
  }
}

enum ClipImage {
  static func type(_ data: Data) -> String? {
    guard let src = CGImageSourceCreateWithData(data as CFData, nil),
      let t = CGImageSourceGetType(src) as? String, UTType(t)?.conforms(to: .image) == true,
      CGImageSourceGetCount(src) > 0
    else { return nil }
    return t
  }
  static func preview(_ data: Data) -> Data? {
    guard let src = CGImageSourceCreateWithData(data as CFData, nil),
      let cg = CGImageSourceCreateThumbnailAtIndex(
        src, 0,
        [
          kCGImageSourceCreateThumbnailFromImageAlways: true,
          kCGImageSourceThumbnailMaxPixelSize: 240,
          kCGImageSourceCreateThumbnailWithTransform: true,
        ] as CFDictionary)
    else { return nil }
    let output = NSMutableData()
    guard
      let target = CGImageDestinationCreateWithData(
        output, UTType.jpeg.identifier as CFString, 1, nil)
    else { return nil }
    CGImageDestinationAddImage(
      target, cg, [kCGImageDestinationLossyCompressionQuality: 0.72] as CFDictionary)
    return CGImageDestinationFinalize(target) ? output as Data : nil
  }
}

// SQLite serializes app/extension updates. No open transaction crosses a suspension point.
final class ClipStore {
  let root: URL
  let defaults: UserDefaults
  let device: UUID
  private var db: OpaquePointer?
  private let dbPath: String
  private var schemaReady = false
  private var inTransaction = false
  private let closeWhenIdle = Bundle.main.bundleURL.pathExtension == "appex"
  private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
  init(root: URL, defaults: UserDefaults) {
    self.root = root
    self.defaults = defaults
    self.dbPath = root.appendingPathComponent("clips.sqlite").path
    let id = defaults.string(forKey: "clips.device").flatMap(UUID.init(uuidString:)) ?? UUID()
    device = id
    defaults.set(id.uuidString, forKey: "clips.device")
    try? FileManager.default.createDirectory(
      at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    var folder = root
    var flags = URLResourceValues()
    flags.isExcludedFromBackup = true
    try? folder.setResourceValues(flags)
    guard openIfNeeded() != nil else { return }
    if let old = defaults.stringArray(forKey: "ss.local.clipboard"), !old.isEmpty {
      var complete = true
      for (i, s) in old.enumerated().reversed() where !s.isEmpty {
        let item = Clip(
          source: id, text: s, bytes: Data(s.utf8),
          date: Date(timeIntervalSince1970: 1_000_000_000 - Double(i)))
        if !insert(item, share: false) && !hasDigest(item.digest) { complete = false }
      }
      if complete { defaults.removeObject(forKey: "ss.local.clipboard") }
    }
    closeIfIdle()
  }
  deinit { close() }
  func close() {
    inTransaction = false
    guard let handle = db else { return }
    sqlite3_close(handle)
    db = nil
  }
  private func closeIfIdle() {
    if closeWhenIdle && !inTransaction {
      close()
    }
  }
  @discardableResult
  private func openIfNeeded() -> OpaquePointer? {
    if let handle = db { return handle }
    var handle: OpaquePointer?
    guard sqlite3_open(dbPath, &handle) == SQLITE_OK, let handle else {
      if let handle { sqlite3_close(handle) }
      return nil
    }
    db = handle
    sqlite3_busy_timeout(handle, 250)
    // Use DELETE journal mode (never WAL) in the App Group shared container so no
    // persistent `-shm` POSIX lock is held across suspension (avoids iOS 0xdead10cc).
    let setupSQL = schemaReady
      ? """
        PRAGMA journal_mode=DELETE;
        PRAGMA secure_delete=ON;
        """
      : """
        PRAGMA journal_mode=DELETE;
        PRAGMA secure_delete=ON;
        CREATE TABLE IF NOT EXISTS clips(id TEXT PRIMARY KEY, stamp REAL, digest BLOB, body BLOB, pin INTEGER, pending INTEGER, shared INTEGER);
        CREATE INDEX IF NOT EXISTS recent ON clips(stamp DESC);
        CREATE TABLE IF NOT EXISTS removed(id TEXT PRIMARY KEY);
        """
    sqlite3_exec(handle, setupSQL, nil, nil, nil)
    schemaReady = true
    return handle
  }
  var limit: Int {
    let n = defaults.integer(forKey: "clips.limit")
    return [30, 100, 200, 500, 1000].contains(n) ? n : 200
  }
  private func statement(_ sql: String, _ args: [Any]) -> OpaquePointer? {
    guard let db = openIfNeeded() else { return nil }
    var s: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &s, nil) == SQLITE_OK, let s else { return nil }
    for (i, arg) in args.enumerated() {
      let n = Int32(i + 1)
      switch arg {
      case let v as Data:
        _ = v.withUnsafeBytes { sqlite3_bind_blob(s, n, $0.baseAddress, Int32(v.count), transient) }
      case let v as Double: sqlite3_bind_double(s, n, v)
      case let v as Int: sqlite3_bind_int64(s, n, Int64(v))
      case let v as UUID: sqlite3_bind_text(s, n, v.uuidString, -1, transient)
      default:
        sqlite3_finalize(s)
        return nil
      }
    }
    return s
  }
  @discardableResult private func run(_ sql: String, _ args: Any...) -> Bool {
    guard let s = statement(sql, args) else { return false }
    defer {
      sqlite3_finalize(s)
      closeIfIdle()
    }
    return sqlite3_step(s) == SQLITE_DONE
  }
  private func rows(_ filter: String, _ args: Any...) -> [Clip] {
    guard let s = statement("SELECT body,pin FROM clips " + filter, args) else { return [] }
    defer {
      sqlite3_finalize(s)
      closeIfIdle()
    }
    var result = [Clip]()
    while sqlite3_step(s) == SQLITE_ROW {
      guard let bytes = sqlite3_column_blob(s, 0),
        var row = try? JSONDecoder().decode(
          Clip.self, from: Data(bytes: bytes, count: Int(sqlite3_column_bytes(s, 0))))
      else { continue }
      row.pinned = sqlite3_column_int(s, 1) != 0
      result.append(row)
    }
    return result
  }
  func history(_ count: Int = 100000) -> [Clip] {
    rows("ORDER BY pin DESC,stamp DESC LIMIT ?", count)
  }
  func recent() -> Clip? { rows("ORDER BY stamp DESC LIMIT 1").first }
  func pending() -> [Clip] { rows("WHERE pending=1 AND shared=1 ORDER BY stamp DESC LIMIT 20") }
  func markSent(_ id: UUID) { run("UPDATE clips SET pending=0 WHERE id=?", id) }
  func shared(_ id: UUID) -> Clip? { rows("WHERE id=? AND shared=1", id).first }
  func record(_ id: UUID) -> Clip? { rows("WHERE id=?", id).first }
  func ids() -> [UUID] {
    guard
      let s = statement("SELECT id FROM clips WHERE shared=1 ORDER BY stamp DESC LIMIT 1200", [])
    else { return [] }
    defer {
      sqlite3_finalize(s)
      closeIfIdle()
    }
    var ids = [UUID]()
    while sqlite3_step(s) == SQLITE_ROW {
      if let p = sqlite3_column_text(s, 0), let id = UUID(uuidString: String(cString: p)) {
        ids.append(id)
      }
    }
    return ids
  }
  func known(_ id: UUID) -> Bool {
    guard
      let s = statement(
        "SELECT 1 FROM clips WHERE id=? UNION ALL SELECT 1 FROM removed WHERE id=? LIMIT 1",
        [id, id])
    else { return true }
    defer {
      sqlite3_finalize(s)
      closeIfIdle()
    }
    return sqlite3_step(s) == SQLITE_ROW
  }
  private func hasDigest(_ d: Data) -> Bool { !rows("WHERE digest=? LIMIT 1", d).isEmpty }
  func url(_ id: UUID, preview: Bool = false) -> URL {
    root.appendingPathComponent(id.uuidString + (preview ? ".jpg" : ".original"))
  }
  func data(_ id: UUID, preview: Bool = false) -> Data? {
    try? Data(contentsOf: url(id, preview: preview), options: .mappedIfSafe)
  }
  func writeImage(_ row: Clip, data: Data) -> Bool {
    guard row.image, row.matches(data), ClipImage.type(data) != nil,
      let thumb = ClipImage.preview(data)
    else { return false }
    do {
      try data.write(to: url(row.id), options: .atomic)
      try thumb.write(to: url(row.id, preview: true), options: .atomic)
      return true
    } catch { return false }
  }
  @discardableResult func insert(
    _ row: Clip, share: Bool, uploaded: Bool = false, preview: Data? = nil
  ) -> Bool {
    guard row.valid, let body = try? JSONEncoder().encode(row) else {
      return false
    }
    inTransaction = true
    guard run("BEGIN IMMEDIATE") else {
      inTransaction = false
      closeIfIdle()
      return false
    }
    var done = false
    defer {
      if !done { run("ROLLBACK") }
      inTransaction = false
      closeIfIdle()
    }
    guard !known(row.id) else { return false }
    let old = rows("WHERE digest=?", row.digest)
    if old.contains(where: { $0.date >= row.date }) {
      run("INSERT OR IGNORE INTO removed VALUES (?)", row.id)
      done = run("COMMIT")
      return false
    }
    let pin = row.pinned || old.contains(where: \.pinned)
    guard
      run(
        "INSERT INTO clips VALUES (?,?,?,?,?,?,?)", row.id, row.date.timeIntervalSince1970,
        row.digest, body, pin ? 1 : 0, share && !uploaded ? 1 : 0, share ? 1 : 0)
    else { return false }

    // Remove duplicates first to avoid dropping an extra entry at capacity.
    for item in old { guard erase(item.id) else { return false } }
    let discarded = rows("WHERE pin=0 ORDER BY stamp DESC LIMIT -1 OFFSET ?", limit)
    for item in discarded { guard erase(item.id) else { return false } }
    done = run("COMMIT")
    guard done else { return false }
    for item in old + discarded { unlinkImage(item.id) }
    guard !discarded.contains(where: { $0.id == row.id }) else { return false }
    if row.image, let preview, preview.count <= 128 * 1024,
      let thumbnail = ClipImage.preview(preview)
    {
      try? thumbnail.write(to: url(row.id, preview: true), options: .atomic)
    }
    return true
  }

  private func erase(_ id: UUID) -> Bool {
    run("INSERT OR IGNORE INTO removed VALUES (?)", id) && run("DELETE FROM clips WHERE id=?", id)
  }
  func unlinkImage(_ id: UUID) {
    for preview in [false, true] {
      try? FileManager.default.removeItem(at: url(id, preview: preview))
    }
  }
  func remove(_ id: UUID) {
    inTransaction = true
    defer {
      inTransaction = false
      closeIfIdle()
    }
    guard run("BEGIN IMMEDIATE") else { return }
    guard erase(id), run("COMMIT") else {
      run("ROLLBACK")
      return
    }
    unlinkImage(id)
  }
  func pin(_ row: Clip) {
    run("UPDATE clips SET pin=? WHERE id=?", row.pinned ? 0 : 1, row.id)
    trim()
  }
  func trim() {
    for row in rows("WHERE pin=0 ORDER BY stamp DESC LIMIT -1 OFFSET ?", limit) { remove(row.id) }
  }
  func clear() { for row in rows("WHERE pin=0") { remove(row.id) } }
}

enum MirrorRule {
  static func allows(_ row: Clip, previous: Clip?, captured: Int, current: Int, now: Date = Date())
    -> Bool
  {
    // A fresh copy is eligible. Backfill and uncertain ordering are history-only.
    guard captured == current, (-2...60).contains(now.timeIntervalSince(row.date)) else {
      return false
    }
    guard let previous else { return true }
    return previous.date < row.date && previous.digest != row.digest
  }
}
