import AudioToolbox
import UIKit

public enum KeyFeedbackKind: Sendable {
    case character
    case delete
    case modifier

    var systemSoundID: SystemSoundID {
        switch self {
        case .character: return 1123
        case .delete: return 1155
        case .modifier: return 1156
        }
    }
}

@MainActor
public final class HapticController {
    private weak var attachedView: UIView?
    private var lightImpact: UIImpactFeedbackGenerator
    private var selectionFeedback: UISelectionFeedbackGenerator

    public init() {
        self.lightImpact = UIImpactFeedbackGenerator(style: .light)
        self.selectionFeedback = UISelectionFeedbackGenerator()
    }

    /// Rebinds feedback generators to a mounted view on iOS 17.5+ so Taptic Engine
    /// stays active inside keyboard extensions.
    public func attach(to view: UIView) {
        guard attachedView !== view else { return }
        attachedView = view
        if #available(iOS 17.5, *) {
            lightImpact = UIImpactFeedbackGenerator(style: .light, view: view)
            selectionFeedback = UISelectionFeedbackGenerator(view: view)
        }
    }

    public func prepare() {
        lightImpact.prepare()
    }

    public func triggerKeyTap(
        hapticsEnabled: Bool,
        soundEnabled: Bool,
        kind: KeyFeedbackKind = .character,
        hasFullAccess: Bool = true
    ) {
        if hapticsEnabled {
            lightImpact.impactOccurred(intensity: 1.0)
            lightImpact.prepare()
        }
        if soundEnabled {
            if hasFullAccess {
                AudioServicesPlaySystemSound(kind.systemSoundID)
            } else {
                UIDevice.current.playInputClick()
            }
        }
    }

    public func triggerCursorStep(hapticsEnabled: Bool) {
        guard hapticsEnabled else { return }
        selectionFeedback.selectionChanged()
        selectionFeedback.prepare()
    }
}
