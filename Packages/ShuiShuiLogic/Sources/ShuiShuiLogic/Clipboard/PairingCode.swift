import Foundation

#if os(macOS)
  import CoreImage
  import CoreImage.CIFilterBuiltins
#endif

extension PairingKey {
  // Not a URL. Only the in-app scanner consumes this versioned message.
  private static let prefix = "SHUISHUI:PAIR:1:"

  static func isFormattedCode(_ text: String) -> Bool {
    guard text.utf8.count == 39, let key = parse(text) else { return false }
    return format(key) == text
  }

  static func scannedCode(_ payload: String) -> String? {
    guard payload.utf8.count == prefix.utf8.count + 39, payload.hasPrefix(prefix) else {
      return nil
    }
    let code = String(payload.dropFirst(prefix.count))
    return isFormattedCode(code) ? code : nil
  }

  #if os(macOS)
    static func qrImage(_ code: String) -> CGImage? {
      guard isFormattedCode(code) else { return nil }
      let filter = CIFilter.qrCodeGenerator()
      filter.message = Data((prefix + code).utf8)
      filter.correctionLevel = "M"
      guard let image = filter.outputImage else { return nil }
      let scaled = image.transformed(by: CGAffineTransform(scaleX: 6, y: 6))
      return CIContext().createCGImage(scaled, from: scaled.extent)
    }
  #endif
}
