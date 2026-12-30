import Foundation
import os

/// Lightweight `OSSignposter` wrapper for Instruments / Console latency profiling.
/// Zero runtime cost when no signpost observer is attached.
public enum KeyboardPerfSignpost {
    private static let signposter = OSSignposter(
        subsystem: "com.shuishui.input.keyboard",
        category: "Performance"
    )

    public static func begin(_ name: StaticString) -> OSSignpostIntervalState {
        signposter.beginInterval(name)
    }

    public static func end(_ name: StaticString, _ state: OSSignpostIntervalState) {
        signposter.endInterval(name, state)
    }

    public static func emit(_ name: StaticString) {
        signposter.emitEvent(name)
    }
}
