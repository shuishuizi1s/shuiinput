import Foundation

/// Offline-only local phrase and clipboard history storage backed by App Group UserDefaults.
public final class PhraseClipboardStore {
    private enum Key {
        static let phrases = "ss.local.phrases"
        static let clipboard = "ss.local.clipboard"
    }

    public static let maxClipboardItems = 30
    public static let defaultPhrases: [String] = [
        "好的，收到，马上处理～",
        "稍等一下，到了联系你。",
        "麻烦发我一份，谢谢！",
        "正在开会，稍后回复你。"
    ]

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = ShuiShuiAppGroup.sharedDefaults()) {
        self.defaults = defaults
    }

    public var phrases: [String] {
        get {
            defaults.stringArray(forKey: Key.phrases) ?? Self.defaultPhrases
        }
        set {
            defaults.set(newValue, forKey: Key.phrases)
        }
    }

    public func addPhrase(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var list = phrases.filter { $0 != trimmed }
        list.insert(trimmed, at: 0)
        phrases = list
    }

    public func removePhrase(at index: Int) {
        var list = phrases
        guard list.indices.contains(index) else { return }
        list.remove(at: index)
        phrases = list
    }

    public var clipboardHistory: [String] {
        get { defaults.stringArray(forKey: Key.clipboard) ?? [] }
        set { defaults.set(Array(newValue.prefix(Self.maxClipboardItems)), forKey: Key.clipboard) }
    }

    /// Records a clipboard string on-demand (never polled in background).
    public func recordClipboardText(_ text: String?) {
        guard let raw = text else { return }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var list = clipboardHistory.filter { $0 != trimmed }
        list.insert(trimmed, at: 0)
        clipboardHistory = list
    }

    public func clearClipboard() {
        defaults.removeObject(forKey: Key.clipboard)
    }
}
