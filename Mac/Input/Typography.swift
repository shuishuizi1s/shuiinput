import Foundation

/// Width changes only literal input. Candidate navigation and Rime codes use the original keys.
enum Typography {
  static let chineseMarks = [",": "，", ".": "。", "?": "？", "!": "！", ";": "；", ":": "："]

  static func endsInLatinOrDigit(_ text: String) -> Bool {
    guard let last = text.unicodeScalars.last else { return false }
    switch last.value {
    case 48...57, 65...90, 97...122, 0xFF10...0xFF19, 0xFF21...0xFF3A, 0xFF41...0xFF5A:
      return true
    default: return false
    }
  }

  static func wide(_ text: String) -> String {
    var output = ""
    for scalar in text.unicodeScalars {
      switch scalar.value {
      case 32: output.append("\u{3000}")
      case 33...126: output.unicodeScalars.append(Unicode.Scalar(scalar.value + 0xFEE0)!)
      default: output.unicodeScalars.append(scalar)
      }
    }
    return output
  }
}
