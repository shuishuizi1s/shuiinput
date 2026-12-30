import CryptoKit
import Foundation
import Network
import OSLog
import Security

// Out-of-band pairing: a random 128-bit secret displayed on the Mac, never a short numeric PIN.
enum PairingKey {
  static func make() -> Data? {
    var bytes = [UInt8](repeating: 0, count: 16)
    guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
      return nil
    }
    return Data(bytes)
  }
  static func format(_ key: Data) -> String {
    key.enumerated().map {
      ($0.offset > 0 && $0.offset % 2 == 0 ? "-" : "") + String(format: "%02X", $0.element)
    }.joined()
  }
  static func parse(_ text: String) -> Data? {
    let s = text.filter { !$0.isWhitespace && $0 != "-" }
    guard s.utf8.count == 32, s.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }
    return Data(
      stride(from: 0, to: 32, by: 2).compactMap { UInt8(s.dropFirst($0).prefix(2), radix: 16) })
  }
  #if os(macOS)
    static var defaultFileURL: URL {
      FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("ShuiShuiInput", isDirectory: true)
        .appendingPathComponent("pairing.key")
    }
    static func get(from url: URL = defaultFileURL) -> Data? {
      guard let data = try? Data(contentsOf: url), data.count == 16 else { return nil }
      return data
    }
    static func save(_ key: Data?, to url: URL = defaultFileURL) -> Bool {
      let fm = FileManager.default
      guard let key else {
        guard fm.fileExists(atPath: url.path) else { return true }
        return (try? fm.removeItem(at: url)) != nil
      }
      guard key.count == 16 else { return false }
      let dir = url.deletingLastPathComponent()
      do {
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
      } catch {
        return false
      }
      let tempURL = dir.appendingPathComponent(".pairing.\(UUID().uuidString).tmp")
      guard fm.createFile(
        atPath: tempURL.path, contents: key,
        attributes: [.posixPermissions: NSNumber(value: Int16(0o600))]
      ) else { return false }
      do {
        if fm.fileExists(atPath: url.path) {
          _ = try fm.replaceItemAt(url, withItemAt: tempURL)
        } else {
          try fm.moveItem(at: tempURL, to: url)
        }
        try fm.setAttributes([.posixPermissions: NSNumber(value: Int16(0o600))], ofItemAtPath: url.path)
        return true
      } catch {
        try? fm.removeItem(at: tempURL)
        return false
      }
    }
  #else
    private static var query: [String: Any] {
      [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "com.shuishui.input.direct.v1",
        kSecAttrAccount as String: "mac",
        kSecAttrAccessGroup as String: ShuiShuiAppGroup.suiteName,
      ]
    }
    static func get() -> Data? {
      var q = query
      q[kSecReturnData as String] = true
      var value: CFTypeRef?
      guard SecItemCopyMatching(q as CFDictionary, &value) == errSecSuccess else { return nil }
      return value as? Data
    }
    static func save(_ key: Data?) -> Bool {
      let status = SecItemDelete(query as CFDictionary)
      guard status == errSecSuccess || status == errSecItemNotFound else { return false }
      guard let key else { return true }
      var q = query
      q[kSecValueData as String] = key
      q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
      return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }
  #endif
}

enum ClipPacket: Codable {
  case inventory([UUID])
  case request([UUID])
  case entry(Clip, Data?)
  case history(Clip, Data?)
  case read(UUID, Int)
  case chunk(UUID, Int, Data)
}

// All NW objects deliver callbacks to the main queue.
final class LocalLink {
  private static let log = Logger(subsystem: "com.shuishui.input.clipboard", category: "LocalLink")
  private static func diag(_ msg: String) {
    log.notice("\(msg, privacy: .public)")
  }
  private static func permissionMessage(for path: NWPath?) -> String? {
    guard let path, path.status == .unsatisfied else { return nil }
    switch path.unsatisfiedReason {
    case .wifiDenied: return "请允许使用无线局域网"
    case .localNetworkDenied: return "请检查本地网络权限"
    default: return nil
    }
  }
  private static let policyDeniedCode: Int32 = -65570
  private let service = "_shuisync._tcp"
  private var listener: NWListener?
  private var browser: NWBrowser?
  private var peers = [ObjectIdentifier: NWConnection]()
  private var ready = Set<ObjectIdentifier>()
  var connected: Bool { !ready.isEmpty }
  var onPacket: ((ClipPacket) -> Void)?
  var onConnect: (() -> Void)?
  var status: ((String) -> Void)?
  private(set) var running = false
  private var secret = Data()
  private var instance: String {
    "Shui-" + SHA256.hash(data: secret).prefix(8).map { String(format: "%02x", $0) }.joined()
  }
  private static func isLocalNetworkDenied(_ error: NWError) -> Bool {
    switch error {
    case .dns(let code): return code == policyDeniedCode
    case .posix(.EPERM), .posix(.EACCES): return true
    default: return false
    }
  }
  static func parameters(key: Data) -> NWParameters {
    let tls = NWProtocolTLS.Options()
    let opts = tls.securityProtocolOptions
    let identity = Data("ShuiShui-1".utf8)
    sec_protocol_options_add_pre_shared_key(
      opts, key.withUnsafeBytes { DispatchData(bytes: $0) } as dispatch_data_t,
      identity.withUnsafeBytes { DispatchData(bytes: $0) } as dispatch_data_t)
    sec_protocol_options_set_min_tls_protocol_version(opts, .TLSv12)
    sec_protocol_options_set_max_tls_protocol_version(opts, .TLSv12)
    sec_protocol_options_append_tls_ciphersuite(
      opts, tls_ciphersuite_t(rawValue: UInt16(TLS_PSK_WITH_AES_128_GCM_SHA256))!)
    // Reject certificate-based fallback. Only the paired PSK authenticates a peer.
    sec_protocol_options_set_verify_block(opts, { _, _, finish in finish(false) }, .main)
    let params = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
    params.includePeerToPeer = true
    return params
  }
  func start(_ key: Data) {
    guard !running, key.count == 16 else { return }
    secret = key
    running = true
    let expected = instance
    #if os(macOS)
      do {
        let serviceListener = try NWListener(using: Self.parameters(key: key))
        listener = serviceListener
        serviceListener.service = .init(name: expected, type: service)
        serviceListener.newConnectionHandler = { [weak self] connection in
          guard let self, self.running, self.peers.count < 4 else {
            connection.cancel()
            return
          }
          Self.diag("Incoming peer connection: \(String(describing: connection.endpoint))")
          self.open(connection)
        }
        serviceListener.stateUpdateHandler = { [weak self, weak serviceListener] state in
          guard let self, self.listener === serviceListener else { return }
          switch state {
          case .ready:
            let port = serviceListener?.port?.rawValue ?? 0
            Self.diag("Listener ready name=\(expected) port=\(port)")
          case .waiting(let error):
            Self.diag("Listener waiting: \(String(describing: error))")
            if Self.isLocalNetworkDenied(error) {
              self.status?("请检查本地网络权限")
            }
          case .failed(let error):
            Self.diag("Listener failed: \(String(describing: error))")
            self.stop()
            self.status?(Self.isLocalNetworkDenied(error) ? "请检查本地网络权限" : "局域网服务不可用")
          default: break
          }
        }
        serviceListener.start(queue: .main)
      } catch {
        Self.diag("Listener init failed: \(String(describing: error))")
        stop()
        status?("无法启动直连")
      }
    #else
      let browseParams = NWParameters.tcp
      browseParams.includePeerToPeer = true
      let scanner = NWBrowser(for: .bonjour(type: service, domain: nil), using: browseParams)
      browser = scanner
      scanner.browseResultsChangedHandler = { [weak self] results, _ in
        let names = results.map { String(describing: $0.endpoint) }.joined(separator: ", ")
        Self.diag("Browse results count=\(results.count) expecting=\(expected) endpoints=[\(names)]")
        self?.connect(results)
      }
      scanner.stateUpdateHandler = { [weak self, weak scanner] state in
        guard let self, self.browser === scanner else { return }
        switch state {
        case .ready:
          Self.diag("Browser ready expecting=\(expected)")
          if !self.connected && self.peers.isEmpty {
            self.status?("等待配对设备上线")
          }
        case .waiting(let error):
          Self.diag("Browser waiting: \(String(describing: error))")
          if Self.isLocalNetworkDenied(error) {
            self.status?("请检查本地网络权限")
          }
        case .failed(let error):
          Self.diag("Browser failed: \(String(describing: error))")
          self.stop()
          self.status?("请检查本地网络权限")
        default: break
        }
      }
      scanner.start(queue: .main)
    #endif
  }
  private func connect(_ results: Set<NWBrowser.Result>) {
    guard running, peers.isEmpty else { return }
    for result in results {
      if case .service(let name, _, _, _) = result.endpoint, name == instance {
        Self.diag("Matched peer service \(name), opening TLS-PSK connection")
        if !connected { status?("正在连接配对设备…") }
        open(NWConnection(to: result.endpoint, using: Self.parameters(key: secret)))
        return
      }
    }
  }
  func stop() {
    running = false
    secret = Data()
    browser?.cancel()
    browser = nil
    listener?.cancel()
    listener = nil
    for c in peers.values { c.cancel() }
    peers.removeAll()
    ready.removeAll()
  }
  func open(_ c: NWConnection) {
    let id = ObjectIdentifier(c)
    peers[id] = c
    c.pathUpdateHandler = { [weak self] path in
      Self.diag("Peer path status=\(String(describing: path.status)) reason=\(String(describing: path.unsatisfiedReason)) iface=\(path.availableInterfaces.map(\.name).joined(separator: ","))")
      if let self, !self.connected, let hint = Self.permissionMessage(for: path) {
        self.status?(hint)
      }
    }
    c.stateUpdateHandler = { [weak self, weak c] state in
      guard let self, let c, self.peers[id] != nil else { return }
      switch state {
      case .ready:
        Self.diag("Peer connection ready")
        self.ready.insert(id)
        self.status?("已加密直连")
        self.receive(c)
        self.onConnect?()
      case .waiting(let error):
        Self.diag("Peer connection waiting: \(String(describing: error))")
        if !self.connected {
          if let hint = Self.permissionMessage(for: c.currentPath) {
            self.status?(hint)
          } else if Self.isLocalNetworkDenied(error) {
            self.status?("请检查本地网络权限")
          }
        }
      case .failed(let error):
        Self.diag("Peer connection failed: \(String(describing: error))")
        let hint = Self.permissionMessage(for: c.currentPath)
          ?? (Self.isLocalNetworkDenied(error) ? "请检查本地网络权限" : nil)
        c.cancel()
        self.peers[id] = nil
        self.ready.remove(id)
        if !self.connected {
          self.status?(hint ?? "等待配对设备上线")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
          if let self, let browser = self.browser { self.connect(browser.browseResults) }
        }
      case .cancelled:
        Self.diag("Peer connection cancelled")
        let hint = Self.permissionMessage(for: c.currentPath)
        self.peers[id] = nil
        self.ready.remove(id)
        if !self.connected { self.status?(hint ?? "等待配对设备上线") }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
          if let self, let browser = self.browser { self.connect(browser.browseResults) }
        }
      default: break
      }
    }
    c.start(queue: .main)
    DispatchQueue.main.asyncAfter(deadline: .now() + 12) { [weak self, weak c] in
      if self?.ready.contains(id) != true { c?.cancel() }
    }
  }
  func send(_ packet: ClipPacket) {
    guard connected, let data = try? PropertyListEncoder().encode(packet), data.count <= 800_000
    else { return }
    var size = UInt32(data.count).bigEndian
    let framed = withUnsafeBytes(of: &size) { Data($0) } + data
    for id in ready {
      guard let c = peers[id] else { continue }
      c.send(
        content: framed,
        completion: .contentProcessed { [weak c] error in if error != nil { c?.cancel() } })
    }
  }
  private func receive(_ c: NWConnection) {
    c.receive(minimumIncompleteLength: 4, maximumLength: 4) { [weak self] bytes, _, _, error in
      guard let self, error == nil, let bytes, bytes.count == 4 else {
        c.cancel()
        return
      }
      let size = Int(bytes.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).bigEndian })
      guard (1...800_000).contains(size) else {
        c.cancel()
        return
      }
      c.receive(minimumIncompleteLength: size, maximumLength: size) {
        [weak self] bytes, _, _, error in
        guard let self, self.ready.contains(ObjectIdentifier(c)), error == nil, let bytes,
          bytes.count == size,
          let packet = try? PropertyListDecoder().decode(ClipPacket.self, from: bytes)
        else {
          c.cancel()
          return
        }
        self.onPacket?(packet)
        self.receive(c)
      }
    }
  }
}
