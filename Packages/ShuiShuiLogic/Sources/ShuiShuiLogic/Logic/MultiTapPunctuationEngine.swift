import Foundation

/// Handles the iOS 26 9-key top-left punctuation key multi-tap cycle:
/// 1st tap: "，" -> 2nd tap: "。" -> 3rd tap: "？" -> 4th tap: "！" -> wraps to "，".
public final class MultiTapPunctuationEngine {
    public struct Action: Equatable, Sendable {
        public let deleteBackwardCount: Int
        public let insertText: String
        public let activeIndex: Int

        public init(deleteBackwardCount: Int, insertText: String, activeIndex: Int) {
            self.deleteBackwardCount = deleteBackwardCount
            self.insertText = insertText
            self.activeIndex = activeIndex
        }
    }

    public let sequence: [String]
    public let timeoutInterval: TimeInterval
    private let clock: () -> TimeInterval

    private var currentIndex: Int?
    private var lastTapTimestamp: TimeInterval?

    public init(
        sequence: [String] = ["，", "。", "？", "！"],
        timeoutInterval: TimeInterval = 0.75,
        clock: @escaping () -> TimeInterval = { Date().timeIntervalSinceReferenceDate }
    ) {
        self.sequence = sequence.isEmpty ? ["，"] : sequence
        self.timeoutInterval = timeoutInterval
        self.clock = clock
    }

    public var activeSymbol: String? {
        guard let index = currentIndex,
              let lastTap = lastTapTimestamp,
              clock() - lastTap <= timeoutInterval else {
            return nil
        }
        return sequence[index]
    }

    /// Processes a tap on the punctuation key.
    /// - Parameter precedingCharacter: The character immediately before the cursor in the text field (if readable).
    public func tap(precedingCharacter: String? = nil) -> Action {
        let now = clock()
        if let prevIndex = currentIndex,
           let lastTap = lastTapTimestamp,
           now - lastTap <= timeoutInterval {
            let expectedPrev = sequence[prevIndex]
            let matchesContext = (precedingCharacter == nil) || (precedingCharacter == expectedPrev)
            if matchesContext {
                let nextIndex = (prevIndex + 1) % sequence.count
                currentIndex = nextIndex
                lastTapTimestamp = now
                return Action(deleteBackwardCount: 1, insertText: sequence[nextIndex], activeIndex: nextIndex)
            }
        }

        currentIndex = 0
        lastTapTimestamp = now
        return Action(deleteBackwardCount: 0, insertText: sequence[0], activeIndex: 0)
    }

    public func reset() {
        currentIndex = nil
        lastTapTimestamp = nil
    }
}
