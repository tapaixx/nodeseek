//
//  UserContentListChrome.swift
//  nodeseek
//
//  Created by Codex on 2026/5/11.
//

import UIKit

nonisolated enum UserContentL10n {
    static func text(_ key: String, bundle: Bundle = .main) -> String {
        bundle.localizedString(forKey: key, value: key, table: "UserContent")
    }
}

enum UserContentDisplayMode {
    case content
    case skeleton
    case firstPageError
}

final class UserContentErrorView: UIStackView {
    let messageLabel = UILabel()
    private let titleLabel = UILabel()
    private let retryButton = UIButton(type: .system)
    private let verificationButton = UIButton(type: .system)
    private let verification: SiteVerificationCoordinator
    var onRetry: (() -> Void)?

    init(accessibilityIdentifier: String, verification: SiteVerificationCoordinator? = nil) {
        self.verification = verification ?? .shared
        super.init(frame: .zero)
        axis = .vertical
        alignment = .center
        spacing = 10
        isHidden = true
        self.accessibilityIdentifier = accessibilityIdentifier
        translatesAutoresizingMaskIntoConstraints = false

        titleLabel.text = UserContentL10n.text("加载失败")
        titleLabel.textColor = ReadingColors.text

        messageLabel.textColor = .secondaryLabel
        messageLabel.textAlignment = .center
        messageLabel.numberOfLines = 0

        var configuration = UIButton.Configuration.filled()
        configuration.title = UserContentL10n.text("重试")
        configuration.cornerStyle = .capsule
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 18, bottom: 8, trailing: 18)
        configuration.setTitleFont(AppTypography.font(.body))
        retryButton.configuration = configuration
        retryButton.addTarget(self, action: #selector(retryTapped), for: .touchUpInside)

        addArrangedSubview(titleLabel)
        addArrangedSubview(messageLabel)
        addArrangedSubview(retryButton)
        verificationButton.setTitle("手动验证", for: .normal)
        verificationButton.accessibilityIdentifier = "error-manual-verification"
        verificationButton.addTarget(self, action: #selector(verifyTapped), for: .touchUpInside)
        let touchHeight = verificationButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
        touchHeight.priority = .defaultHigh
        touchHeight.isActive = true
        addArrangedSubview(verificationButton)
        NotificationCenter.default.addObserver(self, selector: #selector(updateVerification), name: SiteVerificationCoordinator.didChange, object: self.verification)
        updateVerification()
        updateTextSize()
    }

    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit { NotificationCenter.default.removeObserver(self) }
    @objc private func updateVerification() { verificationButton.isHidden = verification.requiredURL == nil }
    @objc private func verifyTapped() {
        var responder: UIResponder? = self
        while let current = responder {
            if let controller = current as? UIViewController {
                verification.present(from: controller) { [weak self] in self?.onRetry?() }
                return
            }
            responder = current.next
        }
    }

    /// 常驻页面（如通知）在 App 字号变化后调用
    func updateTextSize() {
        titleLabel.font = AppTypography.font(.headline)
        messageLabel.font = AppTypography.font(.subheadline)
        retryButton.setNeedsUpdateConfiguration()
        verificationButton.titleLabel?.font = AppTypography.font(.subheadline)
    }

    @objc private func retryTapped() {
        onRetry?()
    }
}

final class UserContentFooterView: UIView {
    private let indicator = UIActivityIndicatorView(style: .medium)

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 1, height: 56))
        indicator.hidesWhenStopped = true
        indicator.translatesAutoresizingMaskIntoConstraints = false
        addSubview(indicator)
        NSLayoutConstraint.activate([
            indicator.centerXAnchor.constraint(equalTo: centerXAnchor),
            indicator.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func startAnimating() {
        indicator.startAnimating()
    }

    func stopAnimating() {
        indicator.stopAnimating()
    }
}
