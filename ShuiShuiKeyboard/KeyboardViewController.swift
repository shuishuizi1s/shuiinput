import UIKit
import ShuiShuiLogic
import ShuiShuiKeyboardUI

final class KeyboardViewController: UIInputViewController {
    private let preferences = PreferencesStore()
    private let phraseStore = PhraseClipboardStore()
    private lazy var engine = StandaloneChineseEngine(
        preferences: preferences
    )
    private lazy var rootKeyboardView = ShuiShuiKeyboardRootView(
        engine: engine,
        preferences: preferences,
        phraseStore: phraseStore
    )

    private var heightConstraint: NSLayoutConstraint?
    private var needsRecoveryAfterDisappear = false
    private var lastHostedWindowID: ObjectIdentifier?

    override func viewDidLoad() {
        let signpost = KeyboardPerfSignpost.begin("KeyboardViewDidLoad")
        defer { KeyboardPerfSignpost.end("KeyboardViewDidLoad", signpost) }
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
        rootKeyboardView.onOpenAppSettings = { [weak self] in
            self?.openAppSettings()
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

        // Start warming up standalone engine & offline dictionaries off the main thread immediately
        // during viewDidLoad so the engine is ready before the keyboard slide-in finishes.
        rootKeyboardView.activateEngineIfNeeded()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleExtensionWillSuspend(_:)),
            name: .NSExtensionHostWillResignActive,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleExtensionWillSuspend(_:)),
            name: .NSExtensionHostDidEnterBackground,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleExtensionDidResume(_:)),
            name: .NSExtensionHostDidBecomeActive,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleExtensionDidResume(_:)),
            name: .NSExtensionHostWillEnterForeground,
            object: nil
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func handleExtensionWillSuspend(_ note: Notification) {
        _ = note
        HapticController.shared.keyboardWillDisappear()
        ClipboardHub.stopIfInitialized()
        rootKeyboardView.flushUserDictionaryNow()
    }

    @objc private func handleExtensionDidResume(_ note: Notification) {
        _ = note
        guard isViewLoaded, view.window != nil else { return }
        HapticController.shared.keyboardWillAppear(
            hapticsEnabled: preferences.enableHaptics,
            soundEnabled: preferences.enableKeySound,
            soundStyle: preferences.keySoundStyle,
            soundEQ: preferences.keySoundEQ,
            hasFullAccess: hasFullAccess
        )
        recoverRemoteHostingIfNeeded(force: true)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        updateKeyboardHeight()
        // Do not read textDocumentProxy.documentIdentifier in viewWillAppear: UIKit's
        // _UITextDocumentInterface._controllerState may not be initialized yet (SIGSEGV).
        rootKeyboardView.syncPreferencesAndTheme(syncDocument: false)
        HapticController.shared.keyboardWillAppear(
            hapticsEnabled: preferences.enableHaptics,
            soundEnabled: preferences.enableKeySound,
            soundStyle: preferences.keySoundStyle,
            soundEQ: preferences.keySoundEQ,
            hasFullAccess: hasFullAccess
        )
    }

    override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge {
        [.left, .right, .bottom]
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        KeyboardPerfSignpost.emit("KeyboardDidAppear")
        setNeedsUpdateOfScreenEdgesDeferringSystemGestures()
        HapticController.shared.keyboardDidAppear(
            hapticsEnabled: preferences.enableHaptics,
            soundEnabled: preferences.enableKeySound,
            soundStyle: preferences.keySoundStyle,
            soundEQ: preferences.keySoundEQ,
            hasFullAccess: hasFullAccess
        )
        let currentWindowID = view.window.map(ObjectIdentifier.init)
        let windowChanged = lastHostedWindowID != nil && currentWindowID != lastHostedWindowID
        lastHostedWindowID = currentWindowID
        if needsRecoveryAfterDisappear || windowChanged {
            needsRecoveryAfterDisappear = false
            recoverRemoteHostingIfNeeded(force: true)
        }
        rootKeyboardView.documentDidChange()
        rootKeyboardView.checkClipboardForVerificationCode()
        // Ensure warmup is active if mode changed between viewDidLoad and viewDidAppear.
        rootKeyboardView.activateEngineIfNeeded()
        rootKeyboardView.scheduleAlternateKeyboardPrewarm()
    }

    override func viewWillDisappear(_ animated: Bool) {
        HapticController.shared.keyboardWillDisappear()
        ClipboardHub.stopIfInitialized()
        rootKeyboardView.flushUserDictionaryNow()
        super.viewWillDisappear(animated)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        needsRecoveryAfterDisappear = true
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
        HapticController.shared.keyboardDidReceiveMemoryWarning()
        rootKeyboardView.handleMemoryWarning()
    }

    private func recoverRemoteHostingIfNeeded(force: Bool) {
        guard isViewLoaded, view.window != nil else { return }
        if !force && !needsRecoveryAfterDisappear { return }

        view.isHidden = false
        view.alpha = 1
        rootKeyboardView.isHidden = false
        rootKeyboardView.alpha = 1
        updateKeyboardHeight()
        view.setNeedsLayout()
        view.layoutIfNeeded()
        rootKeyboardView.recoverAfterWindowReattach()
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

    private func openAppSettings() {
        guard let url = URL(string: "shuishui://settings") else { return }
        // Release App Group SQLite handle before switching to the container app to avoid 0xdead10cc.
        ClipboardHub.stopIfInitialized()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            var responder: UIResponder? = self
            while let current = responder {
                if let application = current as? UIApplication {
                    application.open(url, options: [:], completionHandler: nil)
                    return
                }
                responder = current.next
            }
            self.extensionContext?.open(url, completionHandler: nil)
        }
    }
}
