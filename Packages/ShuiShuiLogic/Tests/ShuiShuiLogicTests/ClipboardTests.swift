import Network
import XCTest

@testable import ShuiShuiLogic

#if os(macOS)
  import AppKit
  import Vision
#endif

final class ClipboardTests: XCTestCase {
  private let temp = FileManager.default.temporaryDirectory.appendingPathComponent(
    UUID().uuidString)
  private let suite = UUID().uuidString
  override func tearDown() {
    try? FileManager.default.removeItem(at: temp)
    UserDefaults.standard.removePersistentDomain(forName: suite)
  }
  private func clip(_ s: String, _ delta: Double = 0) -> Clip {
    Clip(source: UUID(), text: s, bytes: Data(s.utf8), date: Date(timeIntervalSinceNow: delta))
  }
  func testMigrationLimitAndPin() {
    let prefs = UserDefaults(suiteName: suite)!
    prefs.set(["a", "b"], forKey: "ss.local.clipboard")
    let store = ClipStore(root: temp, defaults: prefs)
    XCTAssertEqual(store.limit, 200)
    XCTAssertEqual(store.history().compactMap(\.text), ["a", "b"])
    XCTAssertTrue(store.ids().isEmpty)
    store.pin(store.history()[1])
    prefs.set(30, forKey: "clips.limit")
    for i in 0..<40 { store.insert(clip("  \(i)\n"), share: true) }
    XCTAssertEqual(store.history().count, 31)
    XCTAssertEqual(store.recent()?.text, "  39\n")
    store.clear()
    XCTAssertEqual(store.history().compactMap(\.text), ["b"])
  }
  func testReplaysAndLocalDeletion() {
    let prefs = UserDefaults(suiteName: suite)!
    let store = ClipStore(root: temp, defaults: prefs)
    let second = ClipStore(root: temp, defaults: prefs)
    let a = clip("123456")
    XCTAssertTrue(store.insert(a, share: true))
    XCTAssertFalse(second.insert(a, share: true, uploaded: true))
    XCTAssertEqual(second.pending().map(\.id), [a.id])
    second.remove(a.id)
    XCTAssertFalse(store.insert(a, share: true))
    XCTAssertTrue(store.insert(clip("123456", 1), share: true))
    XCTAssertFalse(store.insert(clip("123456", -5), share: true))
    XCTAssertEqual(store.history().count, 1)
  }
  func testRecheckBeforeWriting() {
    let a = clip("first", -4)
    let b = clip("next")
    XCTAssertTrue(MirrorRule.allows(b, previous: a, captured: 8, current: 8))
    XCTAssertFalse(MirrorRule.allows(b, previous: a, captured: 8, current: 9))
    XCTAssertFalse(MirrorRule.allows(a, previous: b, captured: 8, current: 8))
    XCTAssertFalse(MirrorRule.allows(clip("old", -120), previous: nil, captured: 5, current: 5))
  }
  func testPairingKey() {
    let k = PairingKey.make()!
    XCTAssertEqual(PairingKey.parse(PairingKey.format(k)), k)
    XCTAssertNil(PairingKey.parse("123456"))
  }
  #if os(macOS)
    func testMacPairingKeyFileStorage() throws {
      let keyURL = temp.appendingPathComponent("ShuiShuiInput/pairing.key")
      XCTAssertNil(PairingKey.get(from: keyURL))

      let first = try XCTUnwrap(PairingKey.make())
      XCTAssertTrue(PairingKey.save(first, to: keyURL))
      XCTAssertEqual(PairingKey.get(from: keyURL), first)

      let attrs = try FileManager.default.attributesOfItem(atPath: keyURL.path)
      let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
      XCTAssertEqual(perms, 0o600)

      let second = try XCTUnwrap(PairingKey.make())
      XCTAssertTrue(PairingKey.save(second, to: keyURL))
      XCTAssertEqual(PairingKey.get(from: keyURL), second)

      XCTAssertFalse(PairingKey.save(Data([1, 2, 3]), to: keyURL))
      XCTAssertEqual(PairingKey.get(from: keyURL), second)

      XCTAssertTrue(PairingKey.save(nil, to: keyURL))
      XCTAssertNil(PairingKey.get(from: keyURL))
      XCTAssertTrue(PairingKey.save(nil, to: keyURL))
    }

    func testPairingQRRoundTrip() throws {
      let code = PairingKey.format(try XCTUnwrap(PairingKey.make()))
      let image = try XCTUnwrap(PairingKey.qrImage(code))
      let padded = try XCTUnwrap(
        CGContext(
          data: nil, width: image.width + 48, height: image.height + 48,
          bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
      padded.setFillColor(CGColor(gray: 1, alpha: 1))
      padded.fill(CGRect(x: 0, y: 0, width: padded.width, height: padded.height))
      padded.draw(image, in: CGRect(x: 24, y: 24, width: image.width, height: image.height))
      let request = VNDetectBarcodesRequest()
      request.symbologies = [.qr]
      try VNImageRequestHandler(cgImage: XCTUnwrap(padded.makeImage())).perform([request])
      let payload = try XCTUnwrap(request.results?.first?.payloadStringValue)
      XCTAssertTrue(PairingKey.scannedCode(payload) == code)
      XCTAssertNil(PairingKey.scannedCode(code))
      XCTAssertNil(PairingKey.scannedCode("SHUISHUI:PAIR:2:" + code))
      XCTAssertNil(PairingKey.scannedCode(payload + "x"))
      XCTAssertNil(PairingKey.qrImage("123456"))
    }

    @MainActor func testPairingCopyExcludedFromHistory() throws {
      let board = NSPasteboard.withUniqueName()
      let prefs = UserDefaults(suiteName: suite)!
      prefs.set(true, forKey: "clips.active")
      let hub = ClipboardHub(board: board, root: temp, prefs: prefs, transport: LocalLink())
      defer {
        hub.stop()
        board.releaseGlobally()
      }
      hub.start()
      let code = PairingKey.format(try XCTUnwrap(PairingKey.make()))
      XCTAssertTrue(hub.copyPairingCode(code))
      XCTAssertTrue(board.string(forType: .string) == code)
      XCTAssertTrue(board.types?.contains(.init("org.nspasteboard.ConcealedType")) == true)
      hub.capture()
      hub.capture(manual: true)
      XCTAssertTrue(hub.items.isEmpty)
      board.clearContents()
      board.setString(code, forType: .string)
      hub.capture()
      XCTAssertTrue(hub.items.isEmpty)
      board.clearContents()
      board.setString("123456", forType: .string)
      hub.capture()
      XCTAssertEqual(hub.items.first?.text, "123456")
    }
    @MainActor func testManualCaptureWhilePaused() {
      let board = NSPasteboard.withUniqueName()
      let hub = ClipboardHub(
        board: board, root: temp, prefs: UserDefaults(suiteName: suite)!, transport: LocalLink())
      defer {
        hub.stop()
        board.releaseGlobally()
      }
      hub.start()
      board.clearContents()
      board.setString("https://example.org", forType: .string)
      hub.capture()
      XCTAssertTrue(hub.items.isEmpty)
      hub.capture(manual: true)
      XCTAssertEqual(hub.items.first?.isLink, true)
      hub.clear()
      hub.capture(manual: true)
      XCTAssertEqual(hub.items.count, 1)
      XCTAssertTrue(
        ClipStore(
          root: temp.appendingPathComponent("History"), defaults: UserDefaults(suiteName: suite)!
        ).ids().isEmpty)
    }
    @MainActor func testTwoStoresWithPrivatePasteboards() async throws {
      let key = PairingKey.make()!
      let a = LocalLink()
      let b = LocalLink()
      let x = NSPasteboard.withUniqueName()
      let y = NSPasteboard.withUniqueName()
      let dx = UserDefaults(suiteName: suite)!
      let dy = UserDefaults(suiteName: suite + "2")!
      dx.set(true, forKey: "clips.active")
      dy.set(true, forKey: "clips.active")
      let left = ClipboardHub(
        board: x, root: temp.appendingPathComponent("A"), prefs: dx, transport: a)
      let right = ClipboardHub(
        board: y, root: temp.appendingPathComponent("B"), prefs: dy, transport: b)
      let listener = try NWListener(using: LocalLink.parameters(key: key))
      defer {
        left.stop()
        right.stop()
        listener.cancel()
        x.releaseGlobally()
        y.releaseGlobally()
        dy.removePersistentDomain(forName: suite + "2")
      }
      left.start()
      right.start()
      let sample = "  示例 123456\n"
      x.clearContents()
      x.setString(sample, forType: .string)
      left.capture()
      listener.newConnectionHandler = { a.open($0) }
      listener.stateUpdateHandler = { state in
        if case .ready = state, let port = listener.port {
          b.open(NWConnection(host: "127.0.0.1", port: port, using: LocalLink.parameters(key: key)))
        }
      }
      listener.start(queue: .main)
      for _ in 0..<40 where !a.connected || !b.connected {
        try await Task.sleep(for: .milliseconds(50))
      }
      XCTAssertTrue(a.connected && b.connected)
      try await Task.sleep(for: .milliseconds(350))
      XCTAssertEqual(y.string(forType: .string), sample)
      XCTAssertEqual(right.items.count, 1)
      let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent(
          "../../../../ShuiShuiInputApp/Assets.xcassets/AppIcon.appiconset/AppIcon.png"
        ).standardizedFileURL
      let bytes = try Data(contentsOf: source)
      y.clearContents()
      y.setData(bytes, forType: .png)
      right.capture()
      for _ in 0..<50 where x.data(forType: .png) == nil {
        try await Task.sleep(for: .milliseconds(80))
      }
      XCTAssertEqual(x.data(forType: .png), bytes)
      XCTAssertEqual(left.items.count, 2)
      let image = try XCTUnwrap(left.items.first)
      XCTAssertNotNil(left.thumbnail(image.id))
      left.remove(image)
      XCTAssertEqual(right.items.count, 2)
      x.clearContents()
      x.setString("skip", forType: .init("org.nspasteboard.ConcealedType"))
      x.setString("confidential", forType: .string)
      left.capture()
      XCTAssertEqual(left.items.count, 1)
      x.clearContents()
      x.setData(Data(), forType: .init("com.apple.is-remote-clipboard"))
      x.setString("from-handoff", forType: .string)
      left.capture()
      XCTAssertEqual(left.items.count, 1)
      left.capture(manual: true)
      XCTAssertEqual(left.items.first?.text, "from-handoff")
    }
    @MainActor func testLoopback() async throws {
      try await loopback(matching: true)
    }
    @MainActor func testOtherKeyRejected() async throws {
      try await loopback(matching: false)
    }
    @MainActor private func loopback(matching: Bool) async throws {
      let key = PairingKey.make()!
      let other = matching ? key : PairingKey.make()!
      let listener = try NWListener(using: LocalLink.parameters(key: key))
      let server = LocalLink()
      let mobile = LocalLink()
      let received = expectation(description: "paired TLS packet")
      received.isInverted = !matching
      let item = clip("fixture")
      server.onPacket = {
        if case .entry(let incoming, _) = $0, incoming == item { received.fulfill() }
      }
      listener.newConnectionHandler = { server.open($0) }
      listener.stateUpdateHandler = { state in
        if case .ready = state, let port = listener.port {
          mobile.open(
            NWConnection(host: "127.0.0.1", port: port, using: LocalLink.parameters(key: other)))
        }
      }
      mobile.onConnect = { [weak mobile] in mobile?.send(.entry(item, nil)) }
      listener.start(queue: .main)
      await fulfillment(of: [received], timeout: matching ? 4 : 1)
      server.stop()
      mobile.stop()
      listener.cancel()
    }
  #endif
}
