//
//  DetailImageURLInspector.swift
//  nodeseek
//

import UIKit

enum DetailImageLoadInspectionState: Equatable {
    case loading
    case loaded
    case failed
}

enum DetailImageURLInspector {
    /// 长按菜单顶部摘要：直接显示完整原始链接以及当前加载/失败状态，方便一眼看出是哪个图床域名和为什么卡住。
    static func menuHeaderText(
        for originalURL: URL,
        state: DetailImageLoadInspectionState,
        now: Date = Date()
    ) -> String {
        var lines: [String] = [originalURL.absoluteString]
        if let resolved = ImageURLResolver.resolve(originalURL),
           resolved.absoluteString != originalURL.absoluteString {
            lines.append("\(DetailListStrings.text("image-resolved-url-prefix")) \(resolved.absoluteString)")
        }
        lines.append(statusLine(for: originalURL, state: state, now: now))
        return lines.joined(separator: "\n")
    }

    /// 完整诊断文本：用于弹窗完整展示超长 URL、域名、实际请求 URL 与详细耗时/错误原因。
    static func fullDiagnosticText(
        for originalURL: URL,
        state: DetailImageLoadInspectionState,
        now: Date = Date()
    ) -> String {
        var lines: [String] = []
        if let host = (originalURL.host ?? ImageURLResolver.resolve(originalURL)?.host), !host.isEmpty {
            lines.append("\(DetailListStrings.text("image-host-prefix")) \(host)")
        }
        lines.append("\(DetailListStrings.text("image-original-url-prefix")) \(originalURL.absoluteString)")
        if let resolved = ImageURLResolver.resolve(originalURL),
           resolved.absoluteString != originalURL.absoluteString {
            lines.append("\(DetailListStrings.text("image-resolved-url-prefix")) \(resolved.absoluteString)")
        }
        lines.append("\(DetailListStrings.text("image-status-prefix")) \(statusLine(for: originalURL, state: state, now: now))")
        return lines.joined(separator: "\n\n")
    }

    static func statusLine(
        for originalURL: URL,
        state: DetailImageLoadInspectionState,
        now: Date = Date()
    ) -> String {
        if let snapshot = ImageLoadDiagnosticsStore.shared.snapshot(for: originalURL) {
            switch snapshot.phase {
            case .loading(let startedAt):
                let elapsed = max(0, now.timeIntervalSince(startedAt))
                return String(format: DetailListStrings.text("image-status-loading-elapsed"), elapsed)
            case let .succeeded(source, byteCount, _, durationMs, retriedWithoutReferer):
                let sourceText: String
                switch source {
                case .disk:
                    sourceText = DetailListStrings.text("image-source-cache")
                case .network:
                    sourceText = DetailListStrings.text("image-source-network")
                case .dataURL:
                    sourceText = "Data URL"
                }
                var parts = [sourceText, ImageLoadDiagnosticsStore.byteCountText(byteCount)]
                if let durationMs {
                    parts.append(String(format: "%.2fs", Double(durationMs) / 1000.0))
                }
                if retriedWithoutReferer {
                    parts.append(DetailListStrings.text("image-no-referer-fallback"))
                }
                return "\(DetailListStrings.text("image-status-loaded"))（\(parts.joined(separator: " · "))）"
            case let .failed(reason, _, _, _, durationMs):
                if let durationMs, durationMs > 0 {
                    return "\(reason)（\(String(format: "%.1fs", Double(durationMs) / 1000.0))）"
                }
                return reason
            }
        }

        switch state {
        case .loading:
            return DetailListStrings.text("image-status-loading")
        case .loaded:
            return DetailListStrings.text("image-status-loaded")
        case .failed:
            return DetailListStrings.text("image-status-failed")
        }
    }

    @MainActor
    static func copyOriginalURL(_ url: URL, from sourceView: UIView? = nil, presenter: UIViewController? = nil) {
        UIPasteboard.general.string = url.absoluteString
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        if let vc = presenter ?? sourceView.flatMap(nearestPresentingViewController(from:)) {
            presentBriefToast(DetailListStrings.text("image-url-copied"), from: vc)
        }
    }

    @MainActor
    static func openInBrowser(_ url: URL) {
        let targetURL = ImageURLResolver.resolve(url) ?? url
        guard let scheme = targetURL.scheme?.lowercased(), ["http", "https"].contains(scheme) else { return }
        UIApplication.shared.open(targetURL, options: [:], completionHandler: nil)
    }

    @MainActor
    static func presentDiagnosticAlert(
        for url: URL,
        state: DetailImageLoadInspectionState,
        from presenter: UIViewController,
        onReload: (() -> Void)? = nil
    ) {
        let report = fullDiagnosticText(for: url, state: state)
        let alert = UIAlertController(
            title: DetailListStrings.text("image-url-title"),
            message: report,
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: DetailListStrings.text("image-copy-url"), style: .default) { _ in
            UIPasteboard.general.string = url.absoluteString
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        })
        alert.addAction(UIAlertAction(title: DetailListStrings.text("image-copy-diagnostics"), style: .default) { _ in
            UIPasteboard.general.string = report
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        })
        if let scheme = (ImageURLResolver.resolve(url) ?? url).scheme?.lowercased(),
           ["http", "https"].contains(scheme) {
            alert.addAction(UIAlertAction(title: DetailListStrings.text("open-in-browser"), style: .default) { _ in
                openInBrowser(url)
            })
        }
        if let onReload {
            alert.addAction(UIAlertAction(title: DetailListStrings.text("image-reload"), style: .default) { _ in
                onReload()
            })
        }
        alert.addAction(UIAlertAction(title: DetailListStrings.text("close"), style: .cancel))
        presenter.present(alert, animated: true)
    }

    @MainActor
    static func makeContextMenu(
        for url: URL,
        state: DetailImageLoadInspectionState,
        sourceView: UIView?,
        onViewLarge: (() -> Void)? = nil,
        onReload: (() -> Void)? = nil
    ) -> UIMenu {
        var actions: [UIMenuElement] = []

        if state == .loaded, let onViewLarge {
            actions.append(UIAction(
                title: DetailListStrings.text("image-view-large"),
                image: UIImage(systemName: "arrow.up.left.and.arrow.down.right")
            ) { _ in
                onViewLarge()
            })
        }

        actions.append(UIAction(
            title: DetailListStrings.text("image-copy-url"),
            image: UIImage(systemName: "doc.on.doc")
        ) { [weak sourceView] _ in
            copyOriginalURL(url, from: sourceView)
        })

        actions.append(UIAction(
            title: DetailListStrings.text("image-inspect-url"),
            image: UIImage(systemName: "info.circle")
        ) { [weak sourceView] _ in
            guard let sourceView, let presenter = nearestPresentingViewController(from: sourceView) else {
                UIPasteboard.general.string = url.absoluteString
                return
            }
            presentDiagnosticAlert(for: url, state: state, from: presenter, onReload: onReload)
        })

        if let scheme = (ImageURLResolver.resolve(url) ?? url).scheme?.lowercased(),
           ["http", "https"].contains(scheme) {
            actions.append(UIAction(
                title: DetailListStrings.text("open-in-browser"),
                image: UIImage(systemName: "safari")
            ) { _ in
                openInBrowser(url)
            })
        }

        if let onReload {
            actions.append(UIAction(
                title: DetailListStrings.text("image-reload"),
                image: UIImage(systemName: "arrow.clockwise")
            ) { _ in
                onReload()
            })
        }

        return UIMenu(
            title: menuHeaderText(for: url, state: state),
            children: actions
        )
    }

    @MainActor
    static func nearestPresentingViewController(from view: UIView) -> UIViewController? {
        var responder: UIResponder? = view
        while let next = responder?.next {
            if let viewController = next as? UIViewController {
                var top = viewController
                while let presented = top.presentedViewController, !presented.isBeingDismissed {
                    top = presented
                }
                return top
            }
            responder = next
        }
        return nil
    }

    @MainActor
    private static func presentBriefToast(_ message: String, from presenter: UIViewController) {
        guard presenter.viewIfLoaded?.window != nil, presenter.presentedViewController == nil else { return }
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        presenter.present(alert, animated: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak alert] in
            alert?.dismiss(animated: true)
        }
    }
}

@MainActor
final class DetailImageContextMenuController: NSObject, UIContextMenuInteractionDelegate {
    private weak var hostView: UIView?
    private let urlProvider: () -> URL
    private let stateProvider: () -> DetailImageLoadInspectionState
    private let onViewLarge: (() -> Void)?
    private let onReload: (() -> Void)?

    init(
        hostView: UIView,
        urlProvider: @escaping () -> URL,
        stateProvider: @escaping () -> DetailImageLoadInspectionState,
        onViewLarge: (() -> Void)? = nil,
        onReload: (() -> Void)? = nil
    ) {
        self.hostView = hostView
        self.urlProvider = urlProvider
        self.stateProvider = stateProvider
        self.onViewLarge = onViewLarge
        self.onReload = onReload
        super.init()
    }

    func makeMenu() -> UIMenu {
        DetailImageURLInspector.makeContextMenu(
            for: urlProvider(),
            state: stateProvider(),
            sourceView: hostView,
            onViewLarge: onViewLarge,
            onReload: onReload
        )
    }

    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
        UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            self?.makeMenu()
        }
    }
}
