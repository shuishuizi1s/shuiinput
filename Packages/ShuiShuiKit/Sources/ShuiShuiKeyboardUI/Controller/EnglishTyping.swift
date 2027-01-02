import UIKit
import ShuiShuiLogic

@MainActor
final class EnglishTyping {
    private var checker: UITextChecker?
    private var session = EnglishCorrectionSession()

    func reset() {
        session = EnglishCorrectionSession()
    }

    @discardableResult
    func insert(_ text: String, into proxy: UITextDocumentProxy, strength: @autoclosure () -> CorrectionStrength, touch: LetterTouch?) -> Bool {
        if text == "\n", !session.hasPendingEdit {
            proxy.insertText(text)
            return false
        }
        let strength = strength()
        guard strength != .off, allowsCorrection(proxy) else {
            reset()
            proxy.insertText(text)
            return false
        }
        if text.count == 1, let ch = text.first, ch.isASCII && ch.isLetter {
            if let id = proxy.safeDocumentIdentifier {
                session.record(letter: text, in: id, touch: touch)
            } else {
                reset()
            }
        } else if text.count == 1, " \n.,!?;:，。！？；：".contains(text) {
            if let id = proxy.safeDocumentIdentifier,
               let edit = session.finish(delimiter: text, before: proxy.documentContextBeforeInput,
                                         after: proxy.documentContextAfterInput, in: id,
                                         strength: strength, guessesIfMisspelled: guesses) {
                apply(edit, to: proxy)
                return true
            }
        } else {
            reset()
        }
        proxy.insertText(text)
        return false
    }

    func backspace(in proxy: UITextDocumentProxy) {
        // Avoid synchronous host reads on every delete in a burst or long hold.
        guard session.hasPendingEdit else {
            proxy.deleteBackward()
            return
        }
        guard allowsCorrection(proxy), let before = proxy.documentContextBeforeInput else {
            reset()
            proxy.deleteBackward()
            return
        }
        if let id = proxy.safeDocumentIdentifier,
           let edit = session.backspace(before: before, in: id) {
            apply(edit, to: proxy)
        } else {
            proxy.deleteBackward()
        }
    }

    private func allowsCorrection(_ proxy: UITextDocumentProxy) -> Bool {
        guard proxy.autocorrectionType != .no, proxy.isSecureTextEntry != true,
              proxy.selectedText?.isEmpty != false else { return false }
        switch proxy.textContentType {
        case .password, .newPassword, .oneTimeCode, .creditCardNumber, .username, .emailAddress, .telephoneNumber, .URL:
            return false
        default: break
        }
        switch proxy.keyboardType ?? .default {
        case .default, .asciiCapable, .webSearch: return true
        default: return false
        }
    }

    private func guesses(_ word: String) -> [String]? {
        if checker == nil { checker = UITextChecker() }
        guard let checker else { return nil }
        let range = NSRange(location: 0, length: word.utf16.count)
        let miss = checker.rangeOfMisspelledWord(in: word, range: range, startingAt: 0, wrap: false, language: "en_US")
        guard miss == range else { return nil }
        return checker.guesses(forWordRange: range, in: word, language: "en_US") ?? []
    }

    private func apply(_ edit: EnglishCorrectionSession.Edit, to proxy: UITextDocumentProxy) {
        for _ in 0..<edit.deleteCount { proxy.deleteBackward() }
        if !edit.insertion.isEmpty { proxy.insertText(edit.insertion) }
    }
}
