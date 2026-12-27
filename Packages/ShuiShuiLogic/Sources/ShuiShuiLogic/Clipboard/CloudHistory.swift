import CloudKit
import Foundation

@MainActor
final class CloudHistory {
  static var identifier: String? {
    guard let id = Bundle.main.object(forInfoDictionaryKey: "SSCloudContainer") as? String,
      id.hasPrefix("iCloud.")
    else { return nil }
    return id
  }
  private let container: CKContainer
  private var db: CKDatabase { container.privateCloudDatabase }
  private let zone = CKRecordZone(zoneName: "ShuiHistoryV1")
  private let store: ClipStore
  private var prepared = false
  private let accountKey = "clips.boundAccount"
  private var tokenKey: String { "clips.changeToken." + (Bundle.main.bundleIdentifier ?? "app") }

  init(identifier: String, store: ClipStore) {
    container = CKContainer(identifier: identifier)
    self.store = store
  }
  enum SyncError: Error { case differentAccount, incomplete, unavailable }
  private func checkAccount() async throws {
    let account = try await container.userRecordID().recordName
    try Task.checkCancellation()
    if let existing = store.defaults.string(forKey: accountKey), existing != account {
      throw SyncError.differentAccount
    }
    store.defaults.set(account, forKey: accountKey)
  }
  func sync(receive: (Clip, Data?, Bool) -> Void) async throws {
    try await checkAccount()
    if !prepared {
      _ = try await db.save(zone)
      if Bundle.main.bundleURL.pathExtension != "appex",
        !store.defaults.bool(forKey: "clips.subscribed")
      {
        let sub = CKRecordZoneSubscription(zoneID: zone.zoneID, subscriptionID: "ShuiHistory-v1")
        let info = CKSubscription.NotificationInfo()
        info.shouldSendContentAvailable = true
        sub.notificationInfo = info
        if (try? await db.save(sub)) != nil { store.defaults.set(true, forKey: "clips.subscribed") }
      }
      prepared = true
    }
    for item in store.pending() {
      try Task.checkCancellation()
      let record = CKRecord(
        recordType: "ShuiClip", recordID: .init(recordName: item.id.uuidString, zoneID: zone.zoneID)
      )
      record["body"] = try JSONEncoder().encode(item) as CKRecordValue
      if item.image {
        let url = store.url(item.id)
        guard FileManager.default.fileExists(atPath: url.path) else { continue }
        record["original"] = CKAsset(fileURL: url)
        if let preview = store.data(item.id, preview: true) {
          record["thumbnail"] = preview as CKRecordValue
        }
      }
      do {
        _ = try await db.save(record)
        store.markSent(item.id)
      } catch let e as CKError where e.code == .serverRecordChanged {
        // Each copy event is immutable. A duplicate may arrive from either transport.
        store.markSent(item.id)
      }
    }
    var token = store.defaults.data(forKey: tokenKey).flatMap {
      try? NSKeyedUnarchiver.unarchivedObject(ofClass: CKServerChangeToken.self, from: $0)
    }
    let initial = token == nil
    var more = true
    while more {
      try Task.checkCancellation()
      do {
        let page = try await db.recordZoneChanges(
          inZoneWith: zone.zoneID, since: token, desiredKeys: ["body", "thumbnail"],
          resultsLimit: 40)
        try Task.checkCancellation()
        let entries: [(Clip, Data?)] = try page.modificationResultsByID.values.compactMap {
          result in
          let record = try result.get().record
          guard let raw = record["body"] as? Data,
            let item = try? JSONDecoder().decode(Clip.self, from: raw),
            item.id.uuidString == record.recordID.recordName, item.valid
          else { return nil }
          return (item, record["thumbnail"] as? Data)
        }
        for (item, preview) in entries.sorted(by: { $0.0.date > $1.0.date }) {
          receive(item, preview, initial)
        }
        token = page.changeToken
        store.defaults.set(
          try NSKeyedArchiver.archivedData(
            withRootObject: page.changeToken, requiringSecureCoding: true), forKey: tokenKey)
        more = page.moreComing
      } catch let e as CKError {
        if e.code == .changeTokenExpired || e.code == .zoneNotFound {
          store.defaults.removeObject(forKey: tokenKey)
          prepared = false
        }
        throw e
      }
    }
  }
  func image(_ item: Clip) async throws -> Data {
    try await checkAccount()
    let id = CKRecord.ID(recordName: item.id.uuidString, zoneID: zone.zoneID)
    let result = try await db.records(for: [id], desiredKeys: ["original"])
    guard let record = try result[id]?.get(), let file = (record["original"] as? CKAsset)?.fileURL
    else { throw SyncError.incomplete }
    let data = try Data(contentsOf: file, options: .mappedIfSafe)
    guard item.matches(data) else { throw SyncError.incomplete }
    return data
  }
}
