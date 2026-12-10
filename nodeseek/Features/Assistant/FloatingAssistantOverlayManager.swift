import Combine
import SwiftUI
import UIKit

/// 悬浮助手面板顶部模式标签。
enum FloatingAssistantTab: String, CaseIterable {
    case aiChat
    case vpsCalculator
}

/// 悬浮面板共享的标签与发帖插入回调状态，支持在面板已打开时直接切换模式。
@MainActor
final class FloatingAssistantPanelState: ObservableObject {
    @Published var selectedTab: FloatingAssistantTab = .aiChat
    @Published var hasComposerInsertTarget = false
    var composerInsertHandler: ((String) -> Bool)? {
        didSet {
            hasComposerInsertTarget = composerInsertHandler != nil
        }
    }
}

/// 全局可拖曳贴边悬浮 AI 助手管理器。
/// 通过透传宿主视图挂在主窗口上，自动跟随窗口安全区布局，支持随时呼出、状态指示、长按快捷菜单与半屏/全屏悬浮对话/剩余价值计算面板。
@MainActor
final class FloatingAssistantOverlayManager: NSObject {
    static let shared = FloatingAssistantOverlayManager()

    private weak var window: UIWindow?
    private let store: AssistantSessionStore
    private let settings: FloatingAssistantSettings
    private let panelState = FloatingAssistantPanelState()

    private var hostView: FloatingAssistantHostView?
    private var floatingContainer: FloatingControlContainerView?
    private var orbButton: FloatingAssistantOrbButton?
    private weak var presentedSheetController: AssistantPanelHostingController<AssistantPanelView>?

    private var cancellables: Set<AnyCancellable> = []
    private var settingsObserver: NSObjectProtocol?
    private var keyboardShowObserver: NSObjectProtocol?
    private var keyboardHideObserver: NSObjectProtocol?
    private var idleDimWorkItem: DispatchWorkItem?
    private var isKeyboardVisible = false
    private var hasPositionedOrb = false

    private let orbSize: CGFloat = 52

    init(
        store: AssistantSessionStore? = nil,
        settings: FloatingAssistantSettings? = nil
    ) {
        self.store = store ?? .shared
        self.settings = settings ?? .shared
        super.init()
        observeState()
    }

    deinit {
        if let settingsObserver { NotificationCenter.default.removeObserver(settingsObserver) }
        if let keyboardShowObserver { NotificationCenter.default.removeObserver(keyboardShowObserver) }
        if let keyboardHideObserver { NotificationCenter.default.removeObserver(keyboardHideObserver) }
        idleDimWorkItem?.cancel()
    }

    func attach(window: UIWindow) {
        self.window = window
        ensureOrbInstalled(in: window)
        updateOrbVisibility(animated: false)
    }

    func bringToFrontIfNeeded() {
        guard let window else { return }
        if hostView?.superview !== window {
            ensureOrbInstalled(in: window)
        } else if let hostView {
            window.bringSubviewToFront(hostView)
            hostView.setNeedsLayout()
        }
        updateOrbVisibility(animated: false)
    }

    /// 展开半屏/全屏悬浮助手面板（支持 AI 对话与 VPS 剩余价值计算双模式）。
    func presentPanel(
        from presenter: UIViewController? = nil,
        initialTab: FloatingAssistantTab = .aiChat,
        quickPrompt: String? = nil,
        composerInsertHandler: ((String) -> Bool)? = nil
    ) {
        let targetTab: FloatingAssistantTab = quickPrompt != nil ? .aiChat : initialTab
        if targetTab == .aiChat {
            store.hasUnreadReply = false
        }

        let host = presenter ?? topMostPresenter()
        let resolvedInsertHandler: ((String) -> Bool)?
        if let composerInsertHandler {
            resolvedInsertHandler = composerInsertHandler
        } else if let composer = resolveActiveComposer(from: host) {
            resolvedInsertHandler = { [weak composer] text in
                composer?.insertFormattedSnippet(text) ?? false
            }
        } else {
            resolvedInsertHandler = nil
        }

        panelState.selectedTab = targetTab
        panelState.composerInsertHandler = resolvedInsertHandler

        if let existing = presentedSheetController, existing.presentingViewController != nil {
            store.isPanelPresented = true
            updateOrbVisibility(animated: true)
            if targetTab == .vpsCalculator, resolvedInsertHandler != nil {
                existing.expandToLargeDetent()
            }
            if let quickPrompt {
                triggerQuickPromptIfReady(quickPrompt)
            }
            return
        }

        guard let host else {
            store.isPanelPresented = false
            updateOrbVisibility(animated: false)
            return
        }

        store.isPanelPresented = true
        updateOrbVisibility(animated: true)

        var hostingRef: AssistantPanelHostingController<AssistantPanelView>?
        let rootView = AssistantPanelView(
            store: store,
            panelState: panelState,
            onDismiss: { [weak self] in
                self?.dismissPanel()
            },
            onRequestExpand: {
                hostingRef?.expandToLargeDetent()
            }
        )
        let hosting = AssistantPanelHostingController(rootView: rootView) { [weak self] in
            self?.handlePanelDismissed()
        }
        hostingRef = hosting
        hosting.modalPresentationStyle = .pageSheet
        if let sheet = hosting.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            // 从发帖页打开剩余价值计算器时直接展开大屏，浏览帖子时默认半屏且不压暗底层内容。
            sheet.selectedDetentIdentifier = (targetTab == .vpsCalculator && resolvedInsertHandler != nil) ? .large : .medium
            sheet.largestUndimmedDetentIdentifier = .medium
            sheet.prefersGrabberVisible = true
            sheet.prefersScrollingExpandsWhenScrolledToEdge = false
            sheet.preferredCornerRadius = 22
        }

        presentedSheetController = hosting
        host.present(hosting, animated: true) { [weak self] in
            if let quickPrompt {
                self?.triggerQuickPromptIfReady(quickPrompt)
            }
        }
    }

    func dismissPanel() {
        guard let controller = presentedSheetController else {
            handlePanelDismissed()
            return
        }
        controller.dismiss(animated: true) { [weak self] in
            self?.handlePanelDismissed()
        }
    }

    // MARK: - Private Setup & State

    private func handlePanelDismissed() {
        presentedSheetController = nil
        panelState.composerInsertHandler = nil
        store.isPanelPresented = false
        isKeyboardVisible = false
        updateOrbVisibility(animated: true)
        scheduleIdleDim()
    }

    private func triggerQuickPromptIfReady(_ prompt: String) {
        guard store.isReadyToSend, !store.needsExternalConsent else { return }
        store.sendMessage(prompt)
    }

    private func observeState() {
        store.$isGenerating
            .receive(on: DispatchQueue.main)
            .sink { [weak self] generating in
                self?.orbButton?.setGenerating(generating)
                if generating {
                    self?.cancelIdleDimAndRestoreAlpha()
                } else {
                    self?.scheduleIdleDim()
                }
            }
            .store(in: &cancellables)

        store.$hasUnreadReply
            .receive(on: DispatchQueue.main)
            .sink { [weak self] unread in
                self?.orbButton?.setUnreadBadgeVisible(unread)
                if unread {
                    self?.cancelIdleDimAndRestoreAlpha()
                }
            }
            .store(in: &cancellables)

        store.$currentPageContext
            .receive(on: DispatchQueue.main)
            .sink { [weak self] context in
                self?.orbButton?.setContextAttached(context != nil)
            }
            .store(in: &cancellables)

        settingsObserver = NotificationCenter.default.addObserver(
            forName: FloatingAssistantSettings.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.updateOrbVisibility(animated: true)
            }
        }

        keyboardShowObserver = NotificationCenter.default.addObserver(
            forName: UIResponder.keyboardWillShowNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            Task { @MainActor in
                guard let self else { return }
                // 面板打开期间的键盘属于助手自身输入，不影响外部键盘标记。
                guard !self.store.isPanelPresented else { return }
                if let frame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect,
                   frame.height > 40 {
                    self.isKeyboardVisible = true
                    self.updateOrbVisibility(animated: true)
                }
            }
        }

        keyboardHideObserver = NotificationCenter.default.addObserver(
            forName: UIResponder.keyboardWillHideNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.isKeyboardVisible = false
                self.updateOrbVisibility(animated: true)
            }
        }
    }

    private func ensureOrbInstalled(in window: UIWindow) {
        hostView?.removeFromSuperview()
        hasPositionedOrb = false

        let host = FloatingAssistantHostView(frame: window.bounds)
        host.translatesAutoresizingMaskIntoConstraints = false
        host.onLayout = { [weak self] view in
            self?.layoutOrbIfReady(in: view)
        }

        let container = FloatingControlContainerView(
            accessibilityIdentifier: "floating-ai-assistant-container",
            positionStorageKey: FloatingControlPositionKeys.aiAssistantOrb
        )
        let button = FloatingAssistantOrbButton(size: orbSize)
        button.accessibilityIdentifier = "floating-ai-assistant-orb"
        button.accessibilityLabel = ChatAssistantText.text("title")
        button.accessibilityHint = ChatAssistantText.text("orbAccessibilityHint")
        button.addTarget(self, action: #selector(orbTapped), for: .touchUpInside)
        button.addInteraction(UIContextMenuInteraction(delegate: self))

        container.hostControl(button)
        container.onAdsorbedEdgeChanged = { [weak self] _ in
            self?.scheduleIdleDim()
        }

        host.interactiveSubview = container
        host.addSubview(container)
        window.addSubview(host)
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: window.leadingAnchor),
            host.trailingAnchor.constraint(equalTo: window.trailingAnchor),
            host.topAnchor.constraint(equalTo: window.topAnchor),
            host.bottomAnchor.constraint(equalTo: window.bottomAnchor)
        ])

        self.hostView = host
        self.floatingContainer = container
        self.orbButton = button

        button.setGenerating(store.isGenerating)
        button.setUnreadBadgeVisible(store.hasUnreadReply)
        button.setContextAttached(store.currentPageContext != nil)
        layoutOrbIfReady(in: host)
        scheduleIdleDim()
    }

    /// 只有在窗口完成真实布局（宽高与安全区非零）后才计算吸附边界与默认停靠位置，避免启动早期算成异常边距导致拖不动。
    private func layoutOrbIfReady(in host: UIView) {
        guard let container = floatingContainer else { return }
        let bounds = host.bounds
        guard bounds.width > orbSize * 2, bounds.height > orbSize * 2 else { return }

        let safe = host.safeAreaLayoutGuide.layoutFrame
        let effectiveSafe = (safe.width > orbSize && safe.height > orbSize) ? safe : bounds

        let topInset = max(effectiveSafe.minY + 12, 56)
        let bottomInset = max(bounds.maxY - effectiveSafe.maxY + 18, 28)
        let leftInset = max(effectiveSafe.minX + 10, 10)
        let rightInset = max(bounds.maxX - effectiveSafe.maxX + 10, 10)

        // 确保边界有效，防止极端分屏或过渡帧导致 min > max。
        guard topInset + bottomInset + orbSize * 2 < bounds.height,
              leftInset + rightInset + orbSize * 2 < bounds.width else { return }

        container.floatingEdgeInsets = UIEdgeInsets(top: topInset, left: leftInset, bottom: bottomInset, right: rightInset)

        let defaultX = max(bounds.width - rightInset - orbSize, leftInset)
        let defaultY = min(
            max(bounds.height - bottomInset - orbSize - 110, topInset),
            bounds.height - bottomInset - orbSize
        )
        let anchorView = UIView(frame: CGRect(x: defaultX, y: defaultY, width: orbSize, height: orbSize))

        if !hasPositionedOrb {
            hasPositionedOrb = true
            container.syncFrame(with: anchorView)
        } else {
            container.syncFrame(with: anchorView)
        }
    }

    private func updateOrbVisibility(animated: Bool) {
        guard let host = hostView, let container = floatingContainer else { return }
        let shouldShow = settings.isFloatingOrbEnabled && !store.isPanelPresented && !isKeyboardVisible

        if shouldShow {
            window?.bringSubviewToFront(host)
            host.isHidden = false
            container.isHidden = false
            let targetAlpha: CGFloat = (store.isGenerating || store.hasUnreadReply) ? 1.0 : 0.96
            if animated {
                UIView.animate(withDuration: 0.24, delay: 0, usingSpringWithDamping: 0.82, initialSpringVelocity: 0.5) {
                    container.alpha = targetAlpha
                    container.transform = .identity
                }
            } else {
                container.alpha = targetAlpha
                container.transform = .identity
            }
            scheduleIdleDim()
        } else {
            idleDimWorkItem?.cancel()
            if animated {
                UIView.animate(withDuration: 0.18, animations: {
                    container.alpha = 0
                    container.transform = CGAffineTransform(scaleX: 0.72, y: 0.72)
                }) { _ in
                    if !(self.settings.isFloatingOrbEnabled && !self.store.isPanelPresented && !self.isKeyboardVisible) {
                        container.isHidden = true
                        host.isHidden = true
                    }
                }
            } else {
                container.alpha = 0
                container.transform = CGAffineTransform(scaleX: 0.72, y: 0.72)
                container.isHidden = true
                host.isHidden = true
            }
        }
    }

    private func cancelIdleDimAndRestoreAlpha() {
        idleDimWorkItem?.cancel()
        guard let container = floatingContainer, !container.isHidden else { return }
        UIView.animate(withDuration: 0.2) {
            container.alpha = 1.0
        }
    }

    private func scheduleIdleDim() {
        idleDimWorkItem?.cancel()
        guard !store.isGenerating, !store.hasUnreadReply else { return }
        let item = DispatchWorkItem { [weak self] in
            guard let self, let container = self.floatingContainer,
                  !container.isHidden, !self.store.isGenerating, !self.store.hasUnreadReply else { return }
            UIView.animate(withDuration: 0.35) {
                container.alpha = 0.76
            }
        }
        idleDimWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.2, execute: item)
    }

    @objc private func orbTapped() {
        cancelIdleDimAndRestoreAlpha()
        let feedback = UIImpactFeedbackGenerator(style: .light)
        feedback.impactOccurred()
        presentPanel()
    }

    private func topMostPresenter() -> UIViewController? {
        var controller = window?.rootViewController
        while let presented = controller?.presentedViewController {
            if presented is UIAlertController || presented.isBeingDismissed { break }
            controller = presented
        }
        return controller
    }

    private func resolveActiveComposer(from controller: UIViewController?) -> NewDiscussionViewController? {
        guard let controller else { return nil }
        if let composer = controller as? NewDiscussionViewController {
            return composer
        }
        if let nav = controller as? UINavigationController {
            return resolveActiveComposer(from: nav.topViewController)
        }
        if let tab = controller as? UITabBarController {
            return resolveActiveComposer(from: tab.selectedViewController)
        }
        return nil
    }
}

extension FloatingAssistantOverlayManager: UIContextMenuInteractionDelegate {
    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
        UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            guard let self else { return nil }
            var actions: [UIMenuElement] = []

            actions.append(UIAction(
                title: "剩余价值计算器",
                image: UIImage(systemName: "yensign.circle")
            ) { [weak self] _ in
                self?.presentPanel(initialTab: .vpsCalculator)
            })

            if self.store.currentPageContext?.kind == .post {
                actions.append(UIAction(
                    title: ChatAssistantText.text("postSummary"),
                    image: UIImage(systemName: "doc.text")
                ) { [weak self] _ in
                    self?.presentPanel(quickPrompt: ChatAssistantText.text("quickPromptSummarizePost"))
                })
                actions.append(UIAction(
                    title: ChatAssistantText.text("analysis"),
                    image: UIImage(systemName: "text.magnifyingglass")
                ) { [weak self] _ in
                    self?.presentPanel(quickPrompt: ChatAssistantText.text("quickPromptAnalyzePost"))
                })
            }

            actions.append(UIAction(
                title: ChatAssistantText.text("newConversation"),
                image: UIImage(systemName: "square.and.pencil")
            ) { [weak self] _ in
                self?.store.startNewSession()
                self?.presentPanel()
            })

            actions.append(UIAction(
                title: ChatAssistantText.text("hideFloatingOrb"),
                image: UIImage(systemName: "eye.slash"),
                attributes: .destructive
            ) { [weak self] _ in
                self?.settings.isFloatingOrbEnabled = false
            })

            return UIMenu(title: ChatAssistantText.text("title"), children: actions)
        }
    }
}

/// 透明透传宿主视图：仅让悬浮球区域拦截触摸，其余所有区域完全透传给下层页面，同时监听窗口安全区变化自动校正悬浮球位置。
private final class FloatingAssistantHostView: UIView {
    weak var interactiveSubview: UIView?
    var onLayout: ((UIView) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        onLayout?(self)
    }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        onLayout?(self)
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard let target = interactiveSubview, !target.isHidden, target.alpha > 0.01 else {
            return nil
        }
        let converted = convert(point, to: target)
        return target.hitTest(converted, with: event)
    }
}

/// 监听面板被手势下拉关闭并支持按需展开到全屏档位的 HostingController。
private final class AssistantPanelHostingController<Content: View>: UIHostingController<Content> {
    private let onDidDisappearDismissed: () -> Void

    init(rootView: Content, onDidDisappearDismissed: @escaping () -> Void) {
        self.onDidDisappearDismissed = onDidDisappearDismissed
        super.init(rootView: rootView)
    }

    @MainActor required dynamic init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func expandToLargeDetent() {
        guard let sheet = sheetPresentationController, sheet.selectedDetentIdentifier != .large else { return }
        sheet.animateChanges {
            sheet.selectedDetentIdentifier = .large
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed || presentingViewController == nil {
            onDidDisappearDismissed()
        }
    }
}

/// 精致毛玻璃悬浮球按钮（适配浅色/深色模式、上下文感知点、生成呼吸动画与未读圆点）。
private final class FloatingAssistantOrbButton: UIControl {
    private let orbSize: CGFloat
    private let shadowView = UIView()
    private let blurView: UIVisualEffectView
    private let surfaceTintView = UIView()
    private let iconView = UIImageView()
    private let contextDot = UIView()
    private let unreadDot = UIView()

    init(size: CGFloat) {
        self.orbSize = size
        self.blurView = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterial))
        super.init(frame: CGRect(x: 0, y: 0, width: size, height: size))
        setupViews()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isHighlighted: Bool {
        didSet {
            UIView.animate(withDuration: 0.14) {
                self.transform = self.isHighlighted ? CGAffineTransform(scaleX: 0.91, y: 0.91) : .identity
            }
        }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) {
            updateDynamicAppearance()
        }
    }

    func setGenerating(_ generating: Bool) {
        iconView.layer.removeAnimation(forKey: "pulse")
        if generating {
            let pulse = CABasicAnimation(keyPath: "transform.scale")
            pulse.fromValue = 0.88
            pulse.toValue = 1.16
            pulse.duration = 0.72
            pulse.autoreverses = true
            pulse.repeatCount = .infinity
            pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            iconView.layer.add(pulse, forKey: "pulse")
        }
    }

    func setUnreadBadgeVisible(_ visible: Bool) {
        unreadDot.isHidden = !visible
    }

    func setContextAttached(_ attached: Bool) {
        contextDot.isHidden = !attached
    }

    private func setupViews() {
        backgroundColor = .clear

        shadowView.frame = bounds
        shadowView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        shadowView.isUserInteractionEnabled = false
        shadowView.layer.cornerRadius = orbSize / 2
        shadowView.layer.shadowOffset = CGSize(width: 0, height: 6)
        shadowView.layer.shadowRadius = 14
        addSubview(shadowView)

        blurView.frame = bounds
        blurView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        blurView.isUserInteractionEnabled = false
        blurView.layer.cornerRadius = orbSize / 2
        blurView.clipsToBounds = true
        blurView.layer.borderWidth = 0.75
        addSubview(blurView)

        surfaceTintView.frame = bounds
        surfaceTintView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        surfaceTintView.isUserInteractionEnabled = false
        blurView.contentView.addSubview(surfaceTintView)

        let symbolConfig = UIImage.SymbolConfiguration(pointSize: 21, weight: .semibold)
        iconView.image = UIImage(systemName: "sparkles", withConfiguration: symbolConfig)
        iconView.contentMode = .scaleAspectFit
        iconView.translatesAutoresizingMaskIntoConstraints = false
        blurView.contentView.addSubview(iconView)

        // 右下角微小上下文感应点（说明当前在帖子页，助手已感知当前内容）
        contextDot.translatesAutoresizingMaskIntoConstraints = false
        contextDot.layer.cornerRadius = 4
        contextDot.layer.borderWidth = 1.5
        contextDot.isHidden = true
        addSubview(contextDot)

        // 右上角未读回复提示点
        unreadDot.translatesAutoresizingMaskIntoConstraints = false
        unreadDot.backgroundColor = .systemBlue
        unreadDot.layer.cornerRadius = 5
        unreadDot.layer.borderWidth = 1.5
        unreadDot.isHidden = true
        addSubview(unreadDot)

        NSLayoutConstraint.activate([
            iconView.centerXAnchor.constraint(equalTo: blurView.contentView.centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: blurView.contentView.centerYAnchor),

            contextDot.widthAnchor.constraint(equalToConstant: 8),
            contextDot.heightAnchor.constraint(equalToConstant: 8),
            contextDot.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -3),
            contextDot.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3),

            unreadDot.widthAnchor.constraint(equalToConstant: 10),
            unreadDot.heightAnchor.constraint(equalToConstant: 10),
            unreadDot.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -1),
            unreadDot.topAnchor.constraint(equalTo: topAnchor, constant: 1)
        ])

        updateDynamicAppearance()
    }

    private func updateDynamicAppearance() {
        let isDark = traitCollection.userInterfaceStyle == .dark
        shadowView.backgroundColor = isDark
            ? UIColor.secondarySystemBackground.withAlphaComponent(0.25)
            : UIColor.systemBackground.withAlphaComponent(0.9)
        shadowView.layer.shadowColor = UIColor.black.cgColor
        shadowView.layer.shadowOpacity = isDark ? 0.45 : 0.16

        blurView.layer.borderColor = (isDark ? UIColor.white.withAlphaComponent(0.18) : UIColor.black.withAlphaComponent(0.08)).cgColor
        // 浅色下保持高对比极简墨黑底 + 白星芒，深色下通透亮银感，辨识度高且不花哨。
        surfaceTintView.backgroundColor = isDark
            ? UIColor.white.withAlphaComponent(0.08)
            : UIColor.label.withAlphaComponent(0.92)
        iconView.tintColor = isDark ? UIColor.label : UIColor.systemBackground

        contextDot.backgroundColor = .systemTeal
        contextDot.layer.borderColor = UIColor.systemBackground.cgColor
        unreadDot.layer.borderColor = UIColor.systemBackground.cgColor
    }
}
