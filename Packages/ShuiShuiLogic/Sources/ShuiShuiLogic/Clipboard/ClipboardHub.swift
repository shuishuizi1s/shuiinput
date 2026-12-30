import CloudKit
import Combine
import Foundation
import UniformTypeIdentifiers

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

@MainActor public final class ClipboardHub: ObservableObject {
  private static var didInitializeShared = false
  public static let shared: ClipboardHub = {
    didInitializeShared = true
    return ClipboardHub()
  }()
  public static func stopIfInitialized() {
    if didInitializeShared { shared.stop() }
  }
  private let store: ClipStore
  private let defaults: UserDefaults
  private let link: LocalLink
  #if os(macOS)
    private var board = NSPasteboard.general
  #endif
  private var cloud: CloudHistory?
  private var syncTask: Task<Void, Never>?
  private var imageTask: Task<Void, Never>?
  private var timer: Timer?
  private var nextCloud = Date.distantPast
  private var lastSummary = Date.distantPast
  private var active = false
  private var writable = true
  private var reading = false
  private var previousCount: Int?
  private var activeImage: (id: UUID, count: Int, manual: Bool)?
  private var activityID = UUID()
  private var incomingURL: URL?
  private var timeout: Task<Void, Never>?
  private var pageSize = 10
  private var isKeyboard: Bool { Bundle.main.bundleURL.pathExtension == "appex" }
  private static let remoteClipboardType = "com.apple.is-remote-clipboard"
  private var isRemotePasteboard: Bool {
    #if os(macOS)
      board.types?.contains(.init(Self.remoteClipboardType)) == true
    #else
      UIPasteboard.general.contains(pasteboardTypes: [Self.remoteClipboardType])
    #endif
  }
  @Published public private(set) var items = [Clip]()
  @Published public private(set) var localStatus = "尚未配对"
  @Published public private(set) var cloudStatus = "未开启"
  @Published public private(set) var message = ""
  @Published public private(set) var paired = false
  @Published public private(set) var enabled: Bool
  @Published public private(set) var cloudEnabled: Bool
  @Published public private(set) var capacity: Int
  public var hasCloud: Bool { CloudHistory.identifier != nil }
  public var more: Bool { items.count == pageSize && isKeyboard }

  #if os(macOS)
    convenience init(board: NSPasteboard, root: URL, prefs: UserDefaults, transport: LocalLink) {
      self.init(directory: root, preferences: prefs, transport: transport)
      self.board = board
    }
  #endif
  private init(
    directory: URL? = nil, preferences: UserDefaults? = nil, transport: LocalLink = LocalLink()
  ) {
    link = transport
    #if os(macOS)
      let base =
        directory
        ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("ShuiShuiInput")
      let prefs = preferences ?? UserDefaults.standard
    #else
      let base = ShuiShuiAppGroup.containerURL()
      let prefs = ShuiShuiAppGroup.sharedDefaults()
    #endif
    defaults = prefs
    store = ClipStore(root: base.appendingPathComponent("History"), defaults: prefs)
    enabled = prefs.bool(forKey: "clips.active")
    capacity = store.limit
    cloudEnabled = prefs.bool(forKey: "clips.cloud")
    if !isKeyboard { pageSize = Int.max }
    reload()
  }
  public func reload() {
    let list = store.history(pageSize)
    if list != items { items = list }
  }
  public func moreItems() {
    if more {
      pageSize += 10
      reload()
    }
  }
  public func setCapacity(_ n: Int) {
    guard [30, 100, 200, 500, 1000].contains(n) else { return }
    defaults.set(n, forKey: "clips.limit")
    capacity = n
    store.trim()
    reload()
  }
  public func remove(_ row: Clip) {
    store.remove(row.id)
    reload()
  }
  public func clear() {
    guard writable else { return }
    store.clear()
    reload()
  }
  public func togglePin(_ row: Clip) {
    store.pin(row)
    reload()
  }
  public func thumbnail(_ id: UUID) -> Data? { store.data(id, preview: true) }
  public func setActive(_ on: Bool) {
    defaults.set(on, forKey: "clips.active")
    enabled = on
    restart()
  }
  public func setCloud(_ on: Bool) {
    defaults.set(on, forKey: "clips.cloud")
    cloudEnabled = on
    restart()
  }
  public func newPair() -> String? {
    guard let data = PairingKey.make(), PairingKey.save(data) else {
      #if os(macOS)
        message = "无法保存配对密钥"
      #else
        message = "无法写入钥匙串"
      #endif
      return nil
    }
    defaults.set(Date().timeIntervalSince1970, forKey: "clips.pairStart")
    defaults.set(true, forKey: "clips.paired")
    restart()
    return PairingKey.format(data)
  }
  #if os(macOS)
    public func currentPairingCode() -> String? {
      PairingKey.get().map { PairingKey.format($0) }
    }
    public func pairingQRImage(for code: String) -> CGImage? {
      PairingKey.qrImage(code)
    }
    public func copyPairingCode(_ code: String) -> Bool {
      guard PairingKey.isFormattedCode(code) else { return false }
      let item = NSPasteboardItem()
      guard item.setString(code, forType: .string),
        item.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
      else { return false }
      board.prepareForNewContents(with: .currentHostOnly)
      guard board.writeObjects([item]) else { return false }
      remember(board.changeCount)
      return true
    }
  #endif

  public func pairScannedCode(_ payload: String) -> Bool {
    guard !paired, let code = PairingKey.scannedCode(payload) else { return false }
    return pair(code)
  }

  public func pair(_ input: String) -> Bool {
    guard let key = PairingKey.parse(input), PairingKey.save(key) else {
      message = "请检查配对码或钥匙串权限"
      return false
    }
    defaults.set(Date().timeIntervalSince1970, forKey: "clips.pairStart")
    defaults.set(true, forKey: "clips.paired")
    restart()
    message = enabled ? "已保存配对，正在连接 Mac" : "已保存配对，开启自动收录后连接"
    return true
  }
  public func forget() {
    guard PairingKey.save(nil) else {
      message = "无法移除配对"
      return
    }
    message = ""
    defaults.set(false, forKey: "clips.paired")
    restart()
  }
  public func receiveCloudNotice() async {
    guard enabled, cloudEnabled, let identifier = CloudHistory.identifier else { return }
    if active {
      sync()
      await syncTask?.value
      return
    }
    // A background notification may update history, never the pasteboard.
    let sync = CloudHistory(identifier: identifier, store: store)
    try? await sync.sync { [weak self] item, preview, _ in
      guard let self, self.enabled, self.cloudEnabled, item.source != self.store.device else {
        return
      }
      self.store.insert(item, share: true, uploaded: true, preview: preview)
    }
    reload()
  }
  private func restart() {
    if active {
      stop()
      start(fullAccess: writable)
    }
  }
  public func start(fullAccess: Bool = true) {
    if active { stop() }
    active = true
    writable = fullAccess
    enabled = defaults.bool(forKey: "clips.active")
    cloudEnabled = defaults.bool(forKey: "clips.cloud")
    capacity = store.limit
    if isKeyboard { pageSize = 10 }
    reload()
    guard writable else {
      message = "允许完全访问后可同步"
      return
    }
    // Keep keyboard extension lightweight: local SQLite read/manual capture only.
    // Network (LocalLink), CloudKit sync, and background polling live exclusively in the host app.
    if isKeyboard {
      return
    }
    paired = defaults.bool(forKey: "clips.paired") && PairingKey.get() != nil
    localStatus = paired ? "等待配对设备上线" : "尚未配对"
    cloudStatus = hasCloud ? "未开启" : "当前签名未启用 iCloud"
    guard enabled else { return }
    if let id = CloudHistory.identifier, cloudEnabled {
      cloud = CloudHistory(identifier: id, store: store)
    }
    link.onPacket = { [weak self] in self?.handle($0) }
    link.status = { [weak self] in self?.localStatus = $0 }
    link.onConnect = { [weak self] in
      guard let self, self.active, self.enabled else { return }
      // A foreground capture can precede Bonjour discovery. Send it before backfill.
      if let recent = self.store.recent(), recent.source == self.store.device,
        recent.date.timeIntervalSinceNow >= -60,
        recent.date.timeIntervalSince1970 > self.defaults.double(forKey: "clips.pairStart"),
        self.store.shared(recent.id) != nil, self.boardCount == self.previousCount
      {
        self.offer(recent)
      }
      self.announce()
    }
    let remembered = defaults.object(forKey: "clips.counter") as? Int
    previousCount = remembered
    nextCloud = .distantPast
    #if os(macOS)
      tick()
      let interval = 0.45
    #else
      // Defer initial pasteboard / Bonjour tick off the immediate foreground activation frame.
      let interval = 0.8
      let session = activityID
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
        guard let self, self.active, self.activityID == session else { return }
        self.tick()
      }
    #endif
    timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.tick() }
    }
  }
  public func stop() {
    active = false
    timer?.invalidate()
    timer = nil
    syncTask?.cancel()
    syncTask = nil
    finishTransfer()
    link.stop()
    store.close()
    cloud = nil
    activityID = UUID()
    reading = false
  }
  private func tick() {
    guard active, writable, enabled else { return }
    if !defaults.bool(forKey: "clips.active") {
      enabled = false
      stop()
      return
    }
    if paired && !link.running, let key = PairingKey.get() { link.start(key) }
    capture()
    if Date().timeIntervalSince(lastSummary) > 12 {
      reload()
      announce()
    }
    if nextCloud <= Date() { sync() }
  }
  public func sync() {
    guard active, enabled, cloudEnabled, let cloud, syncTask == nil else { return }
    nextCloud = Date().addingTimeInterval(20)
    cloudStatus = "正在同步"
    let count = boardCount
    syncTask = Task { [weak self] in
      guard let self else { return }
      defer { if !Task.isCancelled { syncTask = nil } }
      do {
        try await cloud.sync { [weak self] item, preview, initial in
          self?.accept(item, preview: preview, fromCloud: true, count: count, historyOnly: initial)
        }
        guard !Task.isCancelled else { return }
        cloudStatus = "已同步 " + Date().formatted(date: .omitted, time: .shortened)
      } catch {
        guard !Task.isCancelled else { return }
        if case CloudHistory.SyncError.differentAccount = error {
          cloudStatus = "iCloud 账户已改变，已暂停云同步"
        } else {
          let retry = (error as? CKError)?.retryAfterSeconds ?? 30
          nextCloud = Date().addingTimeInterval(max(20, retry))
          cloudStatus = "云同步暂不可用，将重试（\((error as NSError).code)）"
        }
      }
    }
  }
  private var boardCount: Int {
    #if os(macOS)
      board.changeCount
    #else
      UIPasteboard.general.changeCount
    #endif
  }
  private func remember(_ count: Int) {
    previousCount = count
    defaults.set(count, forKey: "clips.counter")
  }
  public func captureOnDrawerOpen() {
    guard defaults.object(forKey: "clips.counter") as? Int != boardCount else { return }
    capture(manual: true)
  }
  public func capture(manual: Bool = false) {
    guard active, writable, manual || enabled, !reading else { return }
    let n = boardCount
    guard manual || n != previousCount
    else { return }
    if defaults.object(forKey: "clips.counter") as? Int == n && !manual {
      previousCount = n
      return
    }
    previousCount = n
    #if os(macOS)
      readMac(n, retry: 0, manual: manual)
    #else
      let board = UIPasteboard.general
      if !manual && board.contains(pasteboardTypes: [Self.remoteClipboardType]) {
        remember(n)
        return
      }
      guard board.hasImages || board.hasURLs || board.hasStrings else {
        remember(n)
        return
      }
      reading = true
      let providers = board.itemProviders
      let types = [
        UTType.png, .jpeg, .heic, .webP, .tiff, .gif, .image, .utf8PlainText, .plainText, .url,
      ]
      for type in types {
        guard
          let provider = providers.first(where: {
            $0.hasItemConformingToTypeIdentifier(type.identifier)
          })
        else { continue }
        let session = activityID
        let receive: @Sendable (Data?, Error?) -> Void = { [weak self] data, _ in
          Task { @MainActor in
            guard let self, self.active, self.writable, self.activityID == session else { return }
            self.reading = false
            guard self.boardCount == n else { return }
            guard let data else {
              self.message = "无法读取，点按收录重试"
              return
            }
            if type.conforms(to: .image) {
              self.record(nil, data: data, count: n)
            } else if let s = String(data: data, encoding: .utf8) {
              self.record(s, data: data, count: n)
            }
          }
        }
        if type.conforms(to: .image) {
          let limit = isKeyboard ? 6 * 1024 * 1024 : Clip.imageLimit
          provider.loadFileRepresentation(forTypeIdentifier: type.identifier) {
            [weak self] url, _ in
            guard let url else {
              provider.loadDataRepresentation(
                forTypeIdentifier: type.identifier, completionHandler: receive)
              return
            }
            guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size <= limit
            else {
              Task { @MainActor in
                guard let self, self.activityID == session else { return }
                self.reading = false
                self.message = self.isKeyboard ? "图片较大，请在睡睡主应用收录" : "图片过大，已跳过"
              }
              return
            }
            receive(try? Data(contentsOf: url, options: .mappedIfSafe), nil)
          }
        } else {
          provider.loadDataRepresentation(
            forTypeIdentifier: type.identifier, completionHandler: receive)
        }
        return
      }
      reading = false
    #endif
  }
  #if os(macOS)
    private func readMac(_ count: Int, retry: Int, manual: Bool) {
      let pb = board
      guard active, manual || enabled, pb.changeCount == count else { return }
      let excluded = [
        "org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType",
        "org.nspasteboard.AutoGeneratedType", "com.agilebits.onepassword",
        "com.1password.1password",
      ]
      let sources = [
        "com.apple.Passwords", "com.1password.1password", "com.agilebits.onepassword7",
        "com.bitwarden.desktop", "org.keepassxc.keepassxc", "com.dashlane.dashlanephonefinal",
      ]
      guard
        pb.name != .general
          || !sources.contains(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""),
        pb.types?.contains(where: { excluded.contains($0.rawValue) }) != true,
        manual || pb.types?.contains(.init(Self.remoteClipboardType)) != true
      else {
        remember(count)
        return
      }
      if let type = pb.availableType(from: [
        .png, .init("public.jpeg"), .init("public.heic"), .tiff,
      ]),
        let data = pb.data(forType: type)
      {
        record(nil, data: data, count: count)
      } else if let s = pb.string(forType: .string) ?? pb.string(forType: .URL) {
        record(s, data: Data(s.utf8), count: count)
      } else if retry < 2 {
        DispatchQueue.main.asyncAfter(deadline: .now() + (retry == 0 ? 0.35 : 0.9)) { [weak self] in
          self?.readMac(count, retry: retry + 1, manual: manual)
        }
      }
    }
  #endif
  private func record(_ text: String?, data: Data, count: Int) {
    guard active, writable, count == boardCount, !data.isEmpty else { return }
    remember(count)
    if isKeyboard && data.count > 6 * 1024 * 1024 {
      defaults.removeObject(forKey: "clips.counter")
      message = "图片较大，请在睡睡主应用收录"
      return
    }
    guard data.count <= (text == nil ? Clip.imageLimit : Clip.textLimit) else {
      message = "内容过大，已跳过"
      return
    }
    // Universal Clipboard may forward plain text without the Mac concealment marker.
    if let text, PairingKey.isFormattedCode(text) || PairingKey.scannedCode(text) != nil { return }
    let item = Clip(source: store.device, text: text, bytes: data)
    guard store.recent()?.digest != item.digest else { return }
    if item.image && !store.writeImage(item, data: data) {
      message = "图片读取失败"
      return
    }
    guard store.insert(item, share: enabled) else {
      store.unlinkImage(item.id)
      return
    }
    reload()
    if enabled {
      offer(item)
      nextCloud = .distantPast
      sync()
    }
  }
  private func announce() {
    lastSummary = Date()
    if link.connected { link.send(.inventory(store.ids())) }
  }
  private func offer(_ row: Clip, backfill: Bool = false) {
    let thumbnail = row.image ? thumbnail(row.id) : nil
    link.send(backfill ? .history(row, thumbnail) : .entry(row, thumbnail))
  }
  private func accept(
    _ row: Clip, preview: Data?, fromCloud: Bool, count: Int, historyOnly: Bool = false
  ) {
    guard enabled, active, row.valid, row.source != store.device else { return }
    if store.known(row.id) {
      if fromCloud { store.markSent(row.id) }
      return
    }
    let prior = store.recent()
    // Each device uploads its own captures only. Remote thumbnails never block the upload queue.
    guard store.insert(row, share: true, uploaded: true, preview: preview) else { return }
    reload()
    guard !historyOnly, !reading, count == previousCount || isRemotePasteboard,
      MirrorRule.allows(row, previous: prior, captured: count, current: boardCount)
    else { return }
    if row.image { fetch(row, manual: false) } else { write(row, data: nil) }
  }
  public func copy(_ item: Clip) {
    guard writable else {
      message = "请允许完全访问"
      return
    }
    if item.image { fetch(item, manual: true) } else { write(item, data: nil) }
  }
  private func write(_ row: Clip, data: Data?, preview: Bool = false) {
    guard writable, active else { return }
    #if os(macOS)
      let pb = board
      if let data, let type = ClipImage.type(data) {
        pb.prepareForNewContents(with: .currentHostOnly)
        pb.setData(data, forType: .init(type))
      } else if let text = row.text {
        pb.prepareForNewContents(with: .currentHostOnly)
        pb.setString(text, forType: .string)
      } else {
        return
      }
    #else
      let pb = UIPasteboard.general
      if let data, let type = ClipImage.type(data) {
        pb.setItems([[type: data]], options: [.localOnly: true])
      } else if let text = row.text {
        pb.setItems([[UTType.utf8PlainText.identifier: text]], options: [.localOnly: true])
      } else {
        return
      }
    #endif
    remember(boardCount)
    message = preview ? "已复制预览图" : (row.image ? "已复制原图，请粘贴" : "已复制")
  }
  public func copyPreview(_ row: Clip) {
    if let preview = thumbnail(row.id) { write(row, data: preview, preview: true) }
  }
}

// Only one original is in flight per UI. Pulling the next chunk applies back pressure.
extension ClipboardHub {
  private func handle(_ packet: ClipPacket) {
    guard enabled, active, writable else { return }
    switch packet {
    case .inventory(let ids):
      let missing = ids.prefix(1200).filter { !store.known($0) }
      if !missing.isEmpty { link.send(.request(Array(missing.prefix(20)))) }
    case .request(let ids):
      for id in ids.prefix(20) { if let row = store.shared(id) { offer(row, backfill: true) } }
    case .entry(let row, let preview):
      guard (preview?.count ?? 0) <= 128 * 1024 else { return }
      accept(row, preview: preview, fromCloud: false, count: boardCount)
    case .history(let row, let preview):
      guard (preview?.count ?? 0) <= 128 * 1024 else { return }
      accept(row, preview: preview, fromCloud: false, count: boardCount, historyOnly: true)
    case .read(let id, let offset):
      guard offset >= 0, let item = store.shared(id), item.image, offset < item.size,
        let file = try? FileHandle(forReadingFrom: store.url(id))
      else { return }
      defer { try? file.close() }
      do {
        try file.seek(toOffset: UInt64(offset))
        if let bytes = try file.read(upToCount: 128 * 1024) { link.send(.chunk(id, offset, bytes)) }
      } catch { return }
    case .chunk(let id, let offset, let bytes):
      guard let transfer = activeImage, transfer.id == id, let url = incomingURL,
        let row = store.record(id), offset >= 0, offset < row.size, !bytes.isEmpty,
        bytes.count <= min(128 * 1024, row.size - offset),
        let file = try? FileHandle(forWritingTo: url)
      else { return }
      do {
        guard try file.seekToEnd() == UInt64(offset) else {
          try file.close()
          return
        }
        try file.write(contentsOf: bytes)
        try file.close()
        let end = offset + bytes.count
        if end == row.size {
          complete(row, data: try Data(contentsOf: url, options: .mappedIfSafe))
        } else {
          link.send(.read(id, end))
        }
      } catch {
        try? file.close()
        cloudImage(row)
      }
    }
  }
  private func finishTransfer() {
    if let url = incomingURL { try? FileManager.default.removeItem(at: url) }
    timeout?.cancel()
    timeout = nil
    imageTask?.cancel()
    imageTask = nil
    activeImage = nil
    incomingURL = nil
  }
  private func fetch(_ row: Clip, manual: Bool) {
    if isKeyboard && row.size > 6 * 1024 * 1024 {
      message = "请在主应用复制大图"
      return
    }
    if let data = store.data(row.id), row.matches(data) {
      write(row, data: data)
      return
    }
    finishTransfer()
    activeImage = (row.id, boardCount, manual)
    message = "正在取回原图…"
    guard link.connected else {
      cloudImage(row)
      return
    }
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
      cloudImage(row)
      return
    }
    incomingURL = url
    link.send(.read(row.id, 0))
    timeout = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(20)) } catch { return }
      self?.cloudImage(row)
    }
  }
  private func cloudImage(_ row: Clip) {
    guard let cloud, imageTask == nil else {
      message = "原图不可用，请稍后重试或选择预览图"
      finishTransfer()
      return
    }
    imageTask = Task { [weak self] in
      do {
        let data = try await cloud.image(row)
        if !Task.isCancelled { self?.complete(row, data: data) }
      } catch {
        if !Task.isCancelled {
          self?.message = "原图不可用，可另选预览图"
          self?.finishTransfer()
        }
      }
    }
  }
  private func complete(_ row: Clip, data: Data) {
    guard let request = activeImage, request.id == row.id else { return }
    defer { finishTransfer() }
    guard store.record(row.id) != nil, store.writeImage(row, data: data) else {
      message = "原图校验失败"
      return
    }
    guard request.count == boardCount, request.manual || (store.recent()?.id == row.id && !reading)
    else {
      message = "原图已缓存，保留新复制的内容"
      return
    }
    write(row, data: data)
  }
}
