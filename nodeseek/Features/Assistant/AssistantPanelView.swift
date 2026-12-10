import SwiftUI
import UIKit

/// 新版悬浮 AI 助手对话与 VPS 剩余价值计算面板（支持跨帖子上下文、流式回复、多会话管理、剩余价值一键识别与暗黑模式）。
struct AssistantPanelView: View {
    @ObservedObject var store: AssistantSessionStore
    @ObservedObject var panelState: FloatingAssistantPanelState
    let onDismiss: () -> Void
    var onRequestExpand: (() -> Void)? = nil

    init(
        store: AssistantSessionStore,
        panelState: FloatingAssistantPanelState? = nil,
        onDismiss: @escaping () -> Void,
        onRequestExpand: (() -> Void)? = nil
    ) {
        self.store = store
        self.panelState = panelState ?? FloatingAssistantPanelState()
        self.onDismiss = onDismiss
        self.onRequestExpand = onRequestExpand
    }

    @State private var inputText = ""
    @State private var showingSessions = false
    @State private var showingSettings = false
    @State private var showingContextManager = false
    @State private var confirmingExternalPrompt: String?
    @State private var copiedTurnID: UUID?
    @State private var toastMessage: String?
    @State private var hasMountedCalculator = false
    @State private var pointOffset = AppTextSizeSettings.shared.pointOffset
    @FocusState private var isInputFocused: Bool

    private var session: AssistantSession {
        store.activeSession
    }

    /// 除当前浏览帖子外，会话中已引用过的其他帖子数量（用于跨帖子对比提示）。
    private var otherReferencedPostCount: Int {
        let currentID = store.currentPageContext?.id
        return session.referencedContexts.filter { $0.id != currentID }.count
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            modeTabBar
            Divider().opacity(0.6)

            ZStack {
                VStack(spacing: 0) {
                    conversationArea
                    Divider().opacity(0.6)
                    composerSection
                }
                .opacity(panelState.selectedTab == .aiChat ? 1 : 0)
                .allowsHitTesting(panelState.selectedTab == .aiChat)
                .accessibilityHidden(panelState.selectedTab != .aiChat)

                if hasMountedCalculator || panelState.selectedTab == .vpsCalculator {
                    VPSValueCalculatorView(
                        sessionStore: store,
                        rateStore: VPSExchangeRateStore.shared,
                        pointOffset: pointOffset,
                        onInsertToComposer: panelState.hasComposerInsertTarget ? { text in
                            panelState.composerInsertHandler?(text) ?? false
                        } : nil,
                        onRequestExpand: onRequestExpand,
                        onDismiss: onDismiss
                    )
                    .opacity(panelState.selectedTab == .vpsCalculator ? 1 : 0)
                    .allowsHitTesting(panelState.selectedTab == .vpsCalculator)
                    .accessibilityHidden(panelState.selectedTab != .vpsCalculator)
                }
            }
        }
        .background(Color(UIColor.systemBackground).ignoresSafeArea())
        .onAppear {
            if panelState.selectedTab == .vpsCalculator {
                hasMountedCalculator = true
            }
        }
        .onChange(of: panelState.selectedTab) { tab in
            if tab == .vpsCalculator {
                isInputFocused = false
                hasMountedCalculator = true
            } else {
                store.hasUnreadReply = false
            }
        }
        .overlay(alignment: .top) {
            if let toastMessage {
                Text(toastMessage)
                    .font(.app(basePointSize: 13, weight: .medium, pointOffset: pointOffset))
                    .foregroundColor(Color(UIColor.systemBackground))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Capsule().fill(Color.primary.opacity(0.88)))
                    .padding(.top, 58)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .onChange(of: isInputFocused) { focused in
            if focused {
                onRequestExpand?()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AppTextSizeSettings.didChangeNotification)) { _ in
            pointOffset = AppTextSizeSettings.shared.pointOffset
        }
        .sheet(isPresented: $showingSessions) {
            AssistantSessionListSheet(store: store, pointOffset: pointOffset)
        }
        .sheet(isPresented: $showingSettings) {
            AssistantProviderSettingsSheet(store: store, pointOffset: pointOffset)
        }
        .sheet(isPresented: $showingContextManager) {
            AssistantReferencedContextsSheet(store: store, pointOffset: pointOffset)
        }
        .alert(
            ChatAssistantText.text("externalConfirm"),
            isPresented: Binding(
                get: { confirmingExternalPrompt != nil },
                set: { if !$0 { confirmingExternalPrompt = nil } }
            )
        ) {
            Button(ChatAssistantText.text("close"), role: .cancel) {
                confirmingExternalPrompt = nil
            }
            Button(ChatAssistantText.text("confirmAndSend")) {
                if let pending = confirmingExternalPrompt {
                    confirmingExternalPrompt = nil
                    store.confirmExternalEndpointConsent()
                    store.sendMessage(pending)
                    if inputText.trimmingCharacters(in: .whitespacesAndNewlines) == pending {
                        inputText = ""
                    }
                }
            }
        } message: {
            if let endpoint = store.apiConfiguration?.endpoint.absoluteString {
                Text(String(format: ChatAssistantText.text("externalChatConfirmBody"), locale: .current, endpoint))
            }
        }
    }

    // MARK: - 顶部栏

    private var headerBar: some View {
        HStack(spacing: 10) {
            if panelState.selectedTab == .aiChat {
                Button {
                    isInputFocused = false
                    showingSessions = true
                } label: {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.fixed(size: 15, weight: .medium))
                        .foregroundColor(.primary)
                        .frame(width: 34, height: 34)
                        .background(Circle().fill(Color(UIColor.secondarySystemBackground)))
                }
                .accessibilityLabel(ChatAssistantText.text("historySessions"))

                Button {
                    isInputFocused = false
                    store.startNewSession()
                } label: {
                    Image(systemName: "square.and.pencil")
                        .font(.fixed(size: 15, weight: .medium))
                        .foregroundColor(.primary)
                        .frame(width: 34, height: 34)
                        .background(Circle().fill(Color(UIColor.secondarySystemBackground)))
                }
                .accessibilityLabel(ChatAssistantText.text("newConversation"))

                Spacer(minLength: 4)

                Button {
                    isInputFocused = false
                    showingSettings = true
                } label: {
                    VStack(spacing: 2) {
                        HStack(spacing: 5) {
                            Image(systemName: "sparkles")
                                .font(.fixed(size: 13, weight: .semibold))
                            Text(ChatAssistantText.text("title"))
                                .font(.app(basePointSize: 15, weight: .semibold, pointOffset: pointOffset))
                        }
                        .foregroundColor(.primary)

                        HStack(spacing: 4) {
                            Circle()
                                .fill(store.isReadyToSend ? Color.green : Color.orange)
                                .frame(width: 6, height: 6)
                            Text(providerStatusText)
                                .font(.app(basePointSize: 11, pointOffset: pointOffset))
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
                .accessibilityIdentifier("assistant-provider-status-button")
            } else {
                HStack(spacing: 8) {
                    Image(systemName: "yensign.circle.fill")
                        .font(.fixed(size: 18, weight: .semibold))
                        .foregroundColor(.primary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("VPS 剩余价值计算器")
                            .font(.app(basePointSize: 15, weight: .semibold, pointOffset: pointOffset))
                            .foregroundColor(.primary)
                        Text("对齐 vps.ss 算法 · 一键复制 NS 格式")
                            .font(.app(basePointSize: 11, pointOffset: pointOffset))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                }
            }

            Spacer(minLength: 4)

            Button {
                isInputFocused = false
                onDismiss()
            } label: {
                Image(systemName: "chevron.down")
                    .font(.fixed(size: 14, weight: .semibold))
                    .foregroundColor(.secondary)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(Color(UIColor.secondarySystemBackground)))
            }
            .accessibilityLabel(ChatAssistantText.text("minimize"))
            .accessibilityIdentifier("assistant-minimize-button")
        }
        .padding(.horizontal, 14)
        .padding(.top, 14)
        .padding(.bottom, 8)
    }

    private var modeTabBar: some View {
        HStack(spacing: 4) {
            modeTabButton(
                tab: .aiChat,
                title: ChatAssistantText.text("title"),
                symbol: "sparkles",
                accessibilityID: "assistant-tab-ai-chat"
            )
            modeTabButton(
                tab: .vpsCalculator,
                title: "剩余价值",
                symbol: "yensign.circle",
                accessibilityID: "assistant-tab-vps-calculator"
            )
        }
        .padding(3)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(Color(UIColor.secondarySystemBackground))
        )
        .padding(.horizontal, 14)
        .padding(.bottom, 8)
    }

    private func modeTabButton(
        tab: FloatingAssistantTab,
        title: String,
        symbol: String,
        accessibilityID: String
    ) -> some View {
        let selected = panelState.selectedTab == tab
        return Button {
            withAnimation(.easeInOut(duration: 0.18)) {
                panelState.selectedTab = tab
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.fixed(size: 12, weight: .semibold))
                Text(title)
                    .font(.app(basePointSize: 13, weight: selected ? .semibold : .medium, pointOffset: pointOffset))
                    .lineLimit(1)
            }
            .foregroundColor(selected ? .primary : .secondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(selected ? Color(UIColor.systemBackground) : Color.clear)
                    .shadow(color: selected ? Color.black.opacity(0.08) : .clear, radius: 2, y: 1)
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(accessibilityID)
    }

    private var providerStatusText: String {
        if store.usesCustomAPI {
            if let model = store.apiConfiguration?.model, !model.isEmpty {
                return model
            }
            return ChatAssistantText.text("apiNotConfiguredShort")
        }
        return store.isOnDeviceAvailable
            ? ChatAssistantText.text("onDevice")
            : ChatAssistantText.text("needSetupShort")
    }

    // MARK: - 对话内容区

    private var conversationArea: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if session.turns.isEmpty {
                        emptyWelcomeView
                    } else {
                        ForEach(session.turns) { turn in
                            turnRow(turn)
                                .id(turn.id)
                        }
                    }
                    Color.clear
                        .frame(height: 6)
                        .id("assistant-bottom-anchor")
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 14)
            }
            .onChange(of: session.turns.count) { _ in
                withAnimation(.easeOut(duration: 0.22)) {
                    proxy.scrollTo("assistant-bottom-anchor", anchor: .bottom)
                }
            }
            .onChange(of: session.turns.last?.content) { _ in
                proxy.scrollTo("assistant-bottom-anchor", anchor: .bottom)
            }
        }
    }

    private var emptyWelcomeView: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(spacing: 8) {
                ZStack {
                    Circle()
                        .fill(Color(UIColor.secondarySystemBackground))
                        .frame(width: 50, height: 50)
                    Image(systemName: "sparkles")
                        .font(.fixed(size: 22, weight: .semibold))
                        .foregroundColor(.primary)
                }
                Text(ChatAssistantText.text("welcomeTitle"))
                    .font(.app(basePointSize: 17, weight: .semibold, pointOffset: pointOffset))
                    .foregroundColor(.primary)
                Text(ChatAssistantText.text("welcomeSubtitle"))
                    .font(.app(basePointSize: 13, pointOffset: pointOffset))
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 12)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 8)

            if !store.isReadyToSend {
                setupBannerCard
            }

            if let context = store.currentPageContext {
                currentContextPreviewCard(context)
            }

            quickPromptGrid
        }
    }

    private var setupBannerCard: some View {
        HStack(spacing: 12) {
            Image(systemName: "key.fill")
                .font(.fixed(size: 15, weight: .medium))
                .foregroundColor(.orange)
                .frame(width: 34, height: 34)
                .background(Circle().fill(Color.orange.opacity(0.14)))

            VStack(alignment: .leading, spacing: 3) {
                Text(ChatAssistantText.text("setupNeededTitle"))
                    .font(.app(basePointSize: 14, weight: .semibold, pointOffset: pointOffset))
                    .foregroundColor(.primary)
                Text(ChatAssistantText.text("setupNeededBody"))
                    .font(.app(basePointSize: 12, pointOffset: pointOffset))
                    .foregroundColor(.secondary)
            }

            Spacer(minLength: 4)

            Button(ChatAssistantText.text("goConfigure")) {
                isInputFocused = false
                showingSettings = true
            }
            .font(.app(basePointSize: 12, weight: .semibold, pointOffset: pointOffset))
            .foregroundColor(Color(UIColor.systemBackground))
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Capsule().fill(Color.primary))
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(UIColor.secondarySystemBackground))
        )
    }

    private func currentContextPreviewCard(_ context: AssistantContextSnapshot) -> some View {
        HStack(spacing: 10) {
            Image(systemName: context.kind == .post ? "doc.text.fill" : "bubble.left.and.bubble.right.fill")
                .font(.fixed(size: 14, weight: .medium))
                .foregroundColor(.primary)
                .frame(width: 32, height: 32)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color(UIColor.tertiarySystemBackground)))

            VStack(alignment: .leading, spacing: 2) {
                Text(ChatAssistantText.text("currentReadingPost"))
                    .font(.app(basePointSize: 11, weight: .medium, pointOffset: pointOffset))
                    .foregroundColor(.secondary)
                Text(context.title)
                    .font(.app(basePointSize: 13, weight: .semibold, pointOffset: pointOffset))
                    .foregroundColor(.primary)
                    .lineLimit(2)
                if let subtitle = context.subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.app(basePointSize: 11, pointOffset: pointOffset))
                        .foregroundColor(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(UIColor.secondarySystemBackground))
        )
    }

    private var quickPromptGrid: some View {
        let items = availableQuickPrompts
        return LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
            ForEach(items, id: \.title) { item in
                Button {
                    submitPrompt(item.prompt)
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: item.icon)
                            .font(.fixed(size: 13, weight: .semibold))
                            .foregroundColor(.primary)
                        Text(item.title)
                            .font(.app(basePointSize: 13, weight: .medium, pointOffset: pointOffset))
                            .foregroundColor(.primary)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 11)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color(UIColor.secondarySystemBackground))
                    )
                }
                .disabled(store.isGenerating)
            }
        }
    }

    private struct QuickPromptItem {
        let title: String
        let icon: String
        let prompt: String
    }

    private var availableQuickPrompts: [QuickPromptItem] {
        var items: [QuickPromptItem] = []
        if let context = store.currentPageContext {
            if context.kind == .post {
                items.append(.init(
                    title: ChatAssistantText.text("postSummary"),
                    icon: "doc.text",
                    prompt: ChatAssistantText.text("quickPromptSummarizePost")
                ))
                items.append(.init(
                    title: ChatAssistantText.text("analysis"),
                    icon: "text.magnifyingglass",
                    prompt: ChatAssistantText.text("quickPromptAnalyzePost")
                ))
                if store.canApplyDraftToCurrentPage {
                    items.append(.init(
                        title: ChatAssistantText.text("reply"),
                        icon: "square.and.pencil",
                        prompt: ChatAssistantText.text("quickPromptDraftReply")
                    ))
                }
                if otherReferencedPostCount > 0 {
                    items.append(.init(
                        title: ChatAssistantText.text("comparePosts"),
                        icon: "arrow.left.arrow.right",
                        prompt: ChatAssistantText.text("quickPromptComparePosts")
                    ))
                } else {
                    items.append(.init(
                        title: ChatAssistantText.text("extractDeals"),
                        icon: "tag",
                        prompt: ChatAssistantText.text("quickPromptExtractSpecs")
                    ))
                }
            } else {
                items.append(.init(
                    title: ChatAssistantText.text("summary"),
                    icon: "doc.text",
                    prompt: ChatAssistantText.text("quickPromptSummarizeChat")
                ))
                items.append(.init(
                    title: ChatAssistantText.text("analysis"),
                    icon: "text.magnifyingglass",
                    prompt: ChatAssistantText.text("quickPromptAnalyzeChat")
                ))
                if store.canApplyDraftToCurrentPage {
                    items.append(.init(
                        title: ChatAssistantText.text("reply"),
                        icon: "square.and.pencil",
                        prompt: ChatAssistantText.text("quickPromptDraftChatReply")
                    ))
                }
            }
        } else {
            items.append(.init(
                title: ChatAssistantText.text("quickGeneralVPS"),
                icon: "server.rack",
                prompt: ChatAssistantText.text("quickGeneralVPSPrompt")
            ))
            items.append(.init(
                title: ChatAssistantText.text("quickGeneralTranslate"),
                icon: "globe",
                prompt: ChatAssistantText.text("quickGeneralTranslatePrompt")
            ))
        }
        return items
    }

    // MARK: - 气泡行

    @ViewBuilder
    private func turnRow(_ turn: AssistantChatTurn) -> some View {
        if turn.role == .user {
            VStack(alignment: .trailing, spacing: 5) {
                if !turn.attachedReferences.isEmpty {
                    HStack(spacing: 4) {
                        ForEach(turn.attachedReferences) { ref in
                            HStack(spacing: 4) {
                                Image(systemName: ref.kind == .post ? "doc.text" : "bubble.left")
                                    .font(.fixed(size: 10, weight: .medium))
                                Text(ref.title)
                                    .font(.app(basePointSize: 11, pointOffset: pointOffset))
                                    .lineLimit(1)
                            }
                            .foregroundColor(.secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(Color(UIColor.secondarySystemBackground)))
                            .frame(maxWidth: 240, alignment: .trailing)
                        }
                    }
                }

                Text(turn.content)
                    .font(.app(basePointSize: 15, pointOffset: pointOffset))
                    .foregroundColor(Color(UIColor.systemBackground))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .fill(Color.primary)
                    )
                    .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.leading, 40)
        } else {
            let isLastTurn = session.turns.last?.id == turn.id
            let isStreamingThis = isLastTurn && store.isGenerating

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles")
                        .font(.fixed(size: 11, weight: .semibold))
                        .foregroundColor(.secondary)
                    Text(ChatAssistantText.text("title"))
                        .font(.app(basePointSize: 12, weight: .medium, pointOffset: pointOffset))
                        .foregroundColor(.secondary)
                }

                VStack(alignment: .leading, spacing: 8) {
                    if turn.content.isEmpty && isStreamingThis {
                        HStack(spacing: 8) {
                            ProgressView()
                                .scaleEffect(0.8)
                            Text(ChatAssistantText.text("working"))
                                .font(.app(basePointSize: 13, pointOffset: pointOffset))
                                .foregroundColor(.secondary)
                        }
                        .padding(.vertical, 2)
                    } else {
                        renderedMarkdownText(turn.content, isError: turn.isError)
                            .textSelection(.enabled)
                    }

                    if !isStreamingThis && !turn.content.isEmpty {
                        HStack(spacing: 14) {
                            if turn.isError {
                                Button {
                                    isInputFocused = false
                                    showingSettings = true
                                } label: {
                                    Label(ChatAssistantText.text("checkSettings"), systemImage: "slider.horizontal.3")
                                        .font(.app(basePointSize: 12, weight: .medium, pointOffset: pointOffset))
                                        .foregroundColor(.primary)
                                }
                            } else {
                                Button {
                                    UIPasteboard.general.string = turn.content
                                    copiedTurnID = turn.id
                                    showToast(ChatAssistantText.text("copiedToast"))
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                                        if copiedTurnID == turn.id { copiedTurnID = nil }
                                    }
                                } label: {
                                    Label(
                                        copiedTurnID == turn.id ? ChatAssistantText.text("copied") : ChatAssistantText.text("copyShort"),
                                        systemImage: copiedTurnID == turn.id ? "checkmark" : "doc.on.doc"
                                    )
                                    .font(.app(basePointSize: 12, pointOffset: pointOffset))
                                    .foregroundColor(copiedTurnID == turn.id ? .green : .secondary)
                                }

                                if store.canApplyDraftToCurrentPage {
                                    Button {
                                        if store.applyDraftToCurrentPage(turn.content) {
                                            showToast(ChatAssistantText.text("draftAppliedToast"))
                                        } else {
                                            showToast(ChatAssistantText.text("draftUnavailable"))
                                        }
                                    } label: {
                                        Label(ChatAssistantText.text("draftShort"), systemImage: "square.and.pencil")
                                            .font(.app(basePointSize: 12, pointOffset: pointOffset))
                                            .foregroundColor(.secondary)
                                    }
                                }
                            }

                            if isLastTurn {
                                Button {
                                    store.regenerateLastReply()
                                } label: {
                                    Label(ChatAssistantText.text("regenerate"), systemImage: "arrow.clockwise")
                                        .font(.app(basePointSize: 12, pointOffset: pointOffset))
                                        .foregroundColor(.secondary)
                                }
                            }
                        }
                        .padding(.top, 2)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(turn.isError
                              ? Color.red.opacity(0.08)
                              : Color(UIColor.secondarySystemBackground))
                )
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.trailing, 20)
        }
    }

    @ViewBuilder
    private func renderedMarkdownText(_ text: String, isError: Bool) -> some View {
        if isError {
            Text(text)
                .font(.app(basePointSize: 13, pointOffset: pointOffset))
                .foregroundColor(.red)
                .fixedSize(horizontal: false, vertical: true)
        } else if let attributed = try? AttributedString(
            markdown: text,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) {
            Text(attributed)
                .font(.app(basePointSize: 15, pointOffset: pointOffset))
                .foregroundColor(.primary)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            Text(text)
                .font(.app(basePointSize: 15, pointOffset: pointOffset))
                .foregroundColor(.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - 底部上下文胶囊 + 输入栏

    private var composerSection: some View {
        VStack(spacing: 8) {
            contextAndQuickChipBar
            inputRow
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 10)
        .background(Color(UIColor.systemBackground))
    }

    @ViewBuilder
    private var contextAndQuickChipBar: some View {
        let hasContext = store.currentPageContext != nil
        let hasReferenced = !session.referencedContexts.isEmpty
        if hasContext || hasReferenced {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    if let current = store.currentPageContext {
                        Button {
                            store.attachCurrentContext.toggle()
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: store.attachCurrentContext ? "checkmark.circle.fill" : "circle")
                                    .font(.fixed(size: 13, weight: .semibold))
                                Text(current.shortTitle)
                                    .font(.app(basePointSize: 12, weight: .medium, pointOffset: pointOffset))
                                    .lineLimit(1)
                            }
                            .foregroundColor(store.attachCurrentContext ? Color(UIColor.systemBackground) : .secondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(
                                Capsule().fill(
                                    store.attachCurrentContext
                                        ? Color.primary
                                        : Color(UIColor.secondarySystemBackground)
                                )
                            )
                        }
                        .accessibilityIdentifier("assistant-current-context-chip")
                    }

                    if hasReferenced {
                        Button {
                            isInputFocused = false
                            showingContextManager = true
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "books.vertical")
                                    .font(.fixed(size: 11, weight: .medium))
                                Text(String(format: ChatAssistantText.text("referencedCountFormat"), session.referencedContexts.count))
                                    .font(.app(basePointSize: 12, weight: .medium, pointOffset: pointOffset))
                            }
                            .foregroundColor(.primary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(Color(UIColor.secondarySystemBackground)))
                        }
                        .accessibilityIdentifier("assistant-referenced-contexts-chip")
                    }

                    // 已有对话且切换到了新帖子时，提供一键跨帖对比按钮
                    if !session.turns.isEmpty, store.currentPageContext?.kind == .post, otherReferencedPostCount > 0 {
                        Button {
                            submitPrompt(ChatAssistantText.text("quickPromptComparePosts"))
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.left.arrow.right")
                                    .font(.fixed(size: 11, weight: .semibold))
                                Text(ChatAssistantText.text("comparePosts"))
                                    .font(.app(basePointSize: 12, weight: .medium, pointOffset: pointOffset))
                            }
                            .foregroundColor(.primary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(
                                Capsule()
                                    .strokeBorder(Color(UIColor.separator), lineWidth: 0.8)
                            )
                        }
                        .disabled(store.isGenerating)
                    }
                }
                .padding(.horizontal, 2)
            }
        }
    }

    private var inputPlaceholder: String {
        store.currentPageContext != nil && store.attachCurrentContext
            ? ChatAssistantText.text("inputPlaceholderWithPost")
            : ChatAssistantText.text("inputPlaceholder")
    }

    private var inputRow: some View {
        HStack(alignment: .bottom, spacing: 8) {
            messageInputField
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .fill(Color(UIColor.secondarySystemBackground))
                )

            if store.isGenerating {
                Button {
                    store.cancelGeneration()
                } label: {
                    Image(systemName: "stop.fill")
                        .font(.fixed(size: 13, weight: .bold))
                        .foregroundColor(Color(UIColor.systemBackground))
                        .frame(width: 36, height: 36)
                        .background(Circle().fill(Color.primary))
                }
                .accessibilityLabel(ChatAssistantText.text("stopGenerating"))
                .accessibilityIdentifier("assistant-stop-button")
            } else {
                let canSend = !inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                Button {
                    submitPrompt(inputText)
                } label: {
                    Image(systemName: "arrow.up")
                        .font(.fixed(size: 15, weight: .bold))
                        .foregroundColor(canSend ? Color(UIColor.systemBackground) : .secondary)
                        .frame(width: 36, height: 36)
                        .background(Circle().fill(canSend ? Color.primary : Color(UIColor.tertiarySystemFill)))
                }
                .disabled(!canSend)
                .accessibilityLabel(ChatAssistantText.text("send"))
                .accessibilityIdentifier("assistant-send-button")
            }
        }
    }

    @ViewBuilder
    private var messageInputField: some View {
        if #available(iOS 16.0, *) {
            TextField(inputPlaceholder, text: $inputText, axis: .vertical)
                .font(.app(basePointSize: 15, pointOffset: pointOffset))
                .lineLimit(1...5)
                .focused($isInputFocused)
                .accessibilityIdentifier("assistant-message-input")
        } else {
            TextField(inputPlaceholder, text: $inputText)
                .font(.app(basePointSize: 15, pointOffset: pointOffset))
                .focused($isInputFocused)
                .submitLabel(.send)
                .onSubmit {
                    submitPrompt(inputText)
                }
                .accessibilityIdentifier("assistant-message-input")
        }
    }

    // MARK: - Actions

    private func submitPrompt(_ rawPrompt: String) {
        let prompt = rawPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return }

        if !store.isReadyToSend {
            isInputFocused = false
            showingSettings = true
            return
        }
        if store.needsExternalConsent {
            isInputFocused = false
            confirmingExternalPrompt = prompt
            return
        }
        isInputFocused = false
        store.sendMessage(prompt)
        if inputText.trimmingCharacters(in: .whitespacesAndNewlines) == prompt {
            inputText = ""
        }
    }

    private func showToast(_ message: String) {
        withAnimation(.easeInOut(duration: 0.2)) {
            toastMessage = message
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
            if toastMessage == message {
                withAnimation(.easeInOut(duration: 0.2)) {
                    toastMessage = nil
                }
            }
        }
    }
}

// MARK: - 历史会话列表 Sheet

private struct AssistantSessionListSheet: View {
    @ObservedObject var store: AssistantSessionStore
    let pointOffset: CGFloat
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationView {
            List {
                ForEach(store.sessions) { session in
                    Button {
                        store.selectSession(session.id)
                        dismiss()
                    } label: {
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(session.displayTitle)
                                    .font(.app(basePointSize: 15, weight: session.id == store.activeSessionID ? .semibold : .regular, pointOffset: pointOffset))
                                    .foregroundColor(.primary)
                                    .lineLimit(1)
                                HStack(spacing: 8) {
                                    Text(String(format: ChatAssistantText.text("turnCountFormat"), session.turns.count))
                                    if !session.referencedContexts.isEmpty {
                                        Text("·")
                                        Text(String(format: ChatAssistantText.text("referencedCountFormat"), session.referencedContexts.count))
                                    }
                                }
                                .font(.app(basePointSize: 12, pointOffset: pointOffset))
                                .foregroundColor(.secondary)
                            }
                            Spacer()
                            if session.id == store.activeSessionID {
                                Image(systemName: "checkmark")
                                    .font(.fixed(size: 12, weight: .bold))
                                    .foregroundColor(.primary)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
                .onDelete { offsets in
                    let ids = offsets.map { store.sessions[$0].id }
                    ids.forEach { store.deleteSession($0) }
                }
            }
            .navigationTitle(ChatAssistantText.text("historySessions"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(ChatAssistantText.text("close")) { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        store.startNewSession()
                        dismiss()
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
        }
        .navigationViewStyle(.stack)
    }
}

// MARK: - 已引用帖子上下文管理 Sheet

private struct AssistantReferencedContextsSheet: View {
    @ObservedObject var store: AssistantSessionStore
    let pointOffset: CGFloat
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationView {
            List {
                Section(footer: Text(ChatAssistantText.text("referencedContextsFooter")).font(.app(basePointSize: 12, pointOffset: pointOffset))) {
                    ForEach(store.activeSession.referencedContexts) { snapshot in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(snapshot.title)
                                .font(.app(basePointSize: 14, weight: .medium, pointOffset: pointOffset))
                                .foregroundColor(.primary)
                            if let subtitle = snapshot.subtitle, !subtitle.isEmpty {
                                Text(subtitle)
                                    .font(.app(basePointSize: 12, pointOffset: pointOffset))
                                    .foregroundColor(.secondary)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .onDelete { offsets in
                        let ids = offsets.map { store.activeSession.referencedContexts[$0].id }
                        ids.forEach { store.removeReferencedContext(id: $0) }
                    }
                }
            }
            .navigationTitle(ChatAssistantText.text("referencedContextsTitle"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(ChatAssistantText.text("close")) { dismiss() }
                }
            }
        }
        .navigationViewStyle(.stack)
    }
}

// MARK: - 单层直达助手设置 Sheet（内联 API 表单 + 一键测试连接）

private struct AssistantProviderSettingsSheet: View {
    @ObservedObject var store: AssistantSessionStore
    let pointOffset: CGFloat
    @Environment(\.dismiss) private var dismiss

    @State private var address = ""
    @State private var model = ""
    @State private var key = ""
    @State private var isTesting = false
    @State private var testStatusMessage: String?
    @State private var testSucceeded = false
    @State private var formError: String?
    @FocusState private var focusedField: Field?

    private enum Field: Hashable { case address, model, key }

    var body: some View {
        NavigationView {
            Form {
                Section(ChatAssistantText.text("provider")) {
                    Picker(ChatAssistantText.text("provider"), selection: $store.usesCustomAPI) {
                        Text(ChatAssistantText.text("customAPI")).tag(true)
                        Text(ChatAssistantText.text("onDevice")).tag(false)
                    }
                    .pickerStyle(.segmented)

                    if !store.usesCustomAPI && !store.isOnDeviceAvailable {
                        Text(ChatAssistantText.text("unavailable"))
                            .font(.app(basePointSize: 13, pointOffset: pointOffset))
                            .foregroundColor(.secondary)
                    }
                }

                if store.usesCustomAPI {
                    Section(
                        header: Text(ChatAssistantText.text("configureAPI")),
                        footer: Text(ChatAssistantText.text("apiFormat"))
                            .font(.app(basePointSize: 12, pointOffset: pointOffset))
                    ) {
                        TextField(ChatAssistantText.text("endpoint"), text: $address)
                            .font(.app(basePointSize: 15, pointOffset: pointOffset))
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .focused($focusedField, equals: .address)
                            .submitLabel(.next)
                            .onSubmit { focusedField = .model }

                        TextField(ChatAssistantText.text("model"), text: $model)
                            .font(.app(basePointSize: 15, pointOffset: pointOffset))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .focused($focusedField, equals: .model)
                            .submitLabel(.next)
                            .onSubmit { focusedField = .key }

                        SecureField(ChatAssistantText.text("apiKey"), text: $key)
                            .font(.app(basePointSize: 15, pointOffset: pointOffset))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .focused($focusedField, equals: .key)
                            .submitLabel(.done)
                            .onSubmit { focusedField = nil }

                        Button {
                            runConnectionTest()
                        } label: {
                            HStack(spacing: 8) {
                                if isTesting {
                                    ProgressView()
                                        .scaleEffect(0.85)
                                } else {
                                    Image(systemName: "bolt.horizontal.circle")
                                        .font(.fixed(size: 15, weight: .medium))
                                }
                                Text(isTesting ? ChatAssistantText.text("testingConnection") : ChatAssistantText.text("testConnection"))
                                    .font(.app(basePointSize: 15, pointOffset: pointOffset))
                            }
                        }
                        .disabled(isTesting)

                        if let testStatusMessage {
                            Text(testStatusMessage)
                                .font(.app(basePointSize: 13, pointOffset: pointOffset))
                                .foregroundColor(testSucceeded ? .green : .red)
                        }

                        if let formError {
                            Text(formError)
                                .font(.app(basePointSize: 13, pointOffset: pointOffset))
                                .foregroundColor(.red)
                        }

                        if store.apiConfiguration != nil {
                            Button(ChatAssistantText.text("removeAPI"), role: .destructive) {
                                guard ChatAssistantAPIStore.remove() else {
                                    formError = ChatAssistantText.text("keychainFailed")
                                    return
                                }
                                store.updateAPIConfiguration(nil)
                                address = ""
                                model = ""
                                key = ""
                                testStatusMessage = nil
                                formError = nil
                            }
                            .font(.app(basePointSize: 15, pointOffset: pointOffset))
                        }
                    }
                }

                Section {
                    Button(ChatAssistantText.text("clearCurrentSession"), role: .destructive) {
                        store.clearActiveSession()
                        dismiss()
                    }
                    .font(.app(basePointSize: 15, pointOffset: pointOffset))
                }

                Section {
                    Text(ChatAssistantText.text(store.usesCustomAPI ? "postExternalPrivacy" : "postPrivacy"))
                        .font(.app(basePointSize: 12, pointOffset: pointOffset))
                        .foregroundColor(.secondary)
                }
            }
            .navigationTitle(ChatAssistantText.text("assistantSettings"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(ChatAssistantText.text("close")) { dismiss() }
                }
                if store.usesCustomAPI {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(ChatAssistantText.text("save")) { saveAPI() }
                    }
                }
            }
            .onAppear {
                address = store.apiConfiguration?.endpoint.absoluteString ?? ""
                model = store.apiConfiguration?.model ?? ""
                key = store.apiConfiguration?.key ?? ""
            }
        }
        .navigationViewStyle(.stack)
    }

    private func validatedConfiguration() -> ChatAssistantAPIConfiguration? {
        guard let updated = ChatAssistantAPIConfiguration(address: address, model: model, key: key) else {
            formError = ChatAssistantText.text("invalidAPI")
            return nil
        }
        if let existing = store.apiConfiguration,
           updated.endpoint != existing.endpoint,
           !updated.key.isEmpty,
           updated.key == existing.key {
            formError = ChatAssistantText.text("keyForNewEndpoint")
            return nil
        }
        formError = nil
        return updated
    }

    private func runConnectionTest() {
        focusedField = nil
        guard let config = validatedConfiguration() else { return }
        isTesting = true
        testStatusMessage = nil
        testSucceeded = false
        let startedAt = Date()
        Task { @MainActor in
            defer { isTesting = false }
            do {
                _ = try await ChatAssistantAPI().testConnection(configuration: config)
                let elapsedMs = Int(Date().timeIntervalSince(startedAt) * 1000)
                testSucceeded = true
                testStatusMessage = String(format: ChatAssistantText.text("connectionTestSucceeded"), elapsedMs)
            } catch let failure as ChatAssistantAPI.Failure {
                testSucceeded = false
                testStatusMessage = failure.errorDescription ?? ChatAssistantText.text("apiFailed")
            } catch {
                testSucceeded = false
                testStatusMessage = error.localizedDescription
            }
        }
    }

    private func saveAPI() {
        focusedField = nil
        guard let updated = validatedConfiguration() else { return }
        guard ChatAssistantAPIStore.save(updated) else {
            formError = ChatAssistantText.text("keychainFailed")
            return
        }
        store.updateAPIConfiguration(updated)
        dismiss()
    }
}
