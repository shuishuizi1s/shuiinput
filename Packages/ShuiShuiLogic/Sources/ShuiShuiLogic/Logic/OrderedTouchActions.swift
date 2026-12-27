import Foundation

/// Delivers actions in touch-down order even when a later finger lifts first.
public struct OrderedTouchActions<TouchID: Equatable, Action> {
    private struct Entry {
        let id: TouchID
        var actions: [Action] = []
        var finished = false
    }

    private var entries: [Entry] = []

    public init() {}

    public var firstTouchID: TouchID? { entries.first?.id }

    public mutating func begin(_ id: TouchID) {
        entries.append(Entry(id: id))
    }

    public mutating func enqueue(_ action: Action, for id: TouchID) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[index].actions.append(action)
    }

    public mutating func finish(_ id: TouchID) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[index].finished = true
    }

    public mutating func cancel(_ id: TouchID) {
        entries.removeAll { $0.id == id }
    }

    public mutating func removeAll() {
        entries.removeAll(keepingCapacity: true)
    }

    public mutating func nextAction() -> Action? {
        while let first = entries.first {
            if !first.actions.isEmpty {
                return entries[0].actions.removeFirst()
            }
            guard first.finished else { return nil }
            entries.removeFirst()
        }
        return nil
    }
}
