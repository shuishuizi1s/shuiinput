import UIKit
import ShuiShuiLogic
import ShuiShuiRimeEngine
import ShuiShuiKeyboardUI

private final class AudioFeedbackInputView: UIInputView, UIInputViewAudioFeedback {
    var enableInputClicksWhenVisible: Bool { true }
}

final class KeyboardViewController: UIInputViewController {
    private let preferences = PreferencesStore()
    private let phraseStore = PhraseClipboardStore()
    private lazy var engine = RimeEngineAdapter(
        bundle: .main,
        preferences: preferences,
        fullMaintenanceOnStart: false
    )
    private lazy var rootKeyboardView = ShuiShuiKeyboardRootView(
        engine: engine,
        preferences: preferences,
        phraseStore: phraseStore
    )

    private var heightConstraint: NSLayoutConstraint?

    override func loadView() {
        let keyboardInputView = AudioFeedbackInputView(frame: .zero, inputViewStyle: .keyboard)
        keyboardInputView.allowsSelfSizing = true
        self.inputView = keyboardInputView
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        inputView?.allowsSelfSizing = true
        view.backgroundColor = .clear
        inputView?.backgroundColor = .clear

        rootKeyboardView.translatesAutoresizingMaskIntoConstraints = false
        rootKeyboardView.hasFullAccessProvider = { [weak self] in self?.hasFullAccess == true }
        rootKeyboardView.textProxyProvider = { [weak self] in
            self?.textDocumentProxy
        }
        rootKeyboardView.onDismissKeyboard = { [weak self] in
            self?.dismissKeyboard()
        }
        rootKeyboardView.onPreferredHeightChanged = { [weak self] in
            self?.updateKeyboardHeight()
        }

        view.addSubview(rootKeyboardView)
        NSLayoutConstraint.activate([
            rootKeyboardView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            rootKeyboardView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            rootKeyboardView.topAnchor.constraint(equalTo: view.topAnchor),
            rootKeyboardView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        let desiredHeight: CGFloat = preferredKeyboardHeight()
        let hc = view.heightAnchor.constraint(equalToConstant: desiredHeight)
        hc.priority = UILayoutPriority(999)
        hc.isActive = true
        self.heightConstraint = hc
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        updateKeyboardHeight()
        rootKeyboardView.syncPreferencesAndTheme()
    }

    override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge {
        [.left, .right, .bottom]
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        setNeedsUpdateOfScreenEdgesDeferringSystemGestures()
        // Warm up librime asynchronously after first frame paints to avoid main-thread stall / white screen.
        rootKeyboardView.activateEngineIfNeeded()
        ClipboardHub.shared.start(fullAccess: hasFullAccess)
    }

    override func viewWillDisappear(_ animated: Bool) {
        ClipboardHub.shared.stop()
        rootKeyboardView.suspendLanguageModel()
        super.viewWillDisappear(animated)
    }

    override func textDidChange(_ textInput: UITextInput?) {
        super.textDidChange(textInput)
        rootKeyboardView.documentDidChange()
    }

    override func selectionDidChange(_ textInput: UITextInput?) {
        super.selectionDidChange(textInput)
        rootKeyboardView.documentDidChange()
    }

    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        coordinator.animate { _ in
            self.updateKeyboardHeight()
        }
    }

    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        rootKeyboardView.handleMemoryWarning()
    }

    private func isDeviceLandscape() -> Bool {
        if traitCollection.verticalSizeClass == .compact {
            return true
        }
        let screenBounds = view.window?.windowScene?.screen.bounds ?? UIScreen.main.bounds
        return screenBounds.width > screenBounds.height
    }

    private func updateKeyboardHeight(isLandscape: Bool? = nil) {
        let landscape = isLandscape ?? isDeviceLandscape()
        let desired = preferredKeyboardHeight(isLandscape: landscape)
        if heightConstraint?.constant != desired {
            heightConstraint?.constant = desired
            view.setNeedsLayout()
            view.layoutIfNeeded()
        }
    }

    private func preferredKeyboardHeight(isLandscape: Bool = false) -> CGFloat {
        let baseHeight = CGFloat(preferences.keyboardHeight)
        if isLandscape {
            return max(196, baseHeight - 48)
        }
        return baseHeight
    }
}
