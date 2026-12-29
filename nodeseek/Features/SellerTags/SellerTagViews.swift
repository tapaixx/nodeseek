import SafariServices
import UIKit

/// 将远端 `meta.json` 的 `#rrggbb` 主色转换为浅色/深色模式下均清晰可读的动态语义配色。
enum SellerTagColorPalette {
    struct ResolvedColors {
        let foreground: UIColor
        let background: UIColor
        let border: UIColor
    }

    static func resolve(hex: String, isWeak: Bool, traitCollection: UITraitCollection) -> ResolvedColors {
        let isDark = traitCollection.userInterfaceStyle == .dark
        let base = baseRGB(from: hex) ?? (0.545, 0.580, 0.620)
        let fgTuple: (CGFloat, CGFloat, CGFloat)
        if isDark {
            // 暗黑模式下适度提亮低明度色（如深红、深棕橙），避免在深色背景上发暗难辨认。
            fgTuple = liftForDarkMode(r: base.0, g: base.1, b: base.2)
        } else {
            fgTuple = base
        }
        let foreground = UIColor(red: fgTuple.0, green: fgTuple.1, blue: fgTuple.2, alpha: 1.0)
        let background = foreground.withAlphaComponent(isDark ? 0.20 : 0.13)
        let borderAlpha: CGFloat = isWeak ? (isDark ? 0.42 : 0.34) : (isDark ? 0.58 : 0.46)
        let border = foreground.withAlphaComponent(borderAlpha)
        return ResolvedColors(foreground: foreground, background: background, border: border)
    }

    private static func baseRGB(from hex: String) -> (CGFloat, CGFloat, CGFloat)? {
        let cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        let raw = cleaned.hasPrefix("#") ? String(cleaned.dropFirst()) : cleaned
        guard raw.count == 6, let value = UInt32(raw, radix: 16) else { return nil }
        let r = CGFloat((value >> 16) & 0xFF) / 255.0
        let g = CGFloat((value >> 8) & 0xFF) / 255.0
        let b = CGFloat(value & 0xFF) / 255.0
        return (r, g, b)
    }

    private static func liftForDarkMode(r: CGFloat, g: CGFloat, b: CGFloat) -> (CGFloat, CGFloat, CGFloat) {
        let color = UIColor(red: r, green: g, blue: b, alpha: 1)
        var h: CGFloat = 0, s: CGFloat = 0, br: CGFloat = 0, a: CGFloat = 0
        guard color.getHue(&h, saturation: &s, brightness: &br, alpha: &a) else {
            return (min(1, r + 0.22), min(1, g + 0.22), min(1, b + 0.22))
        }
        let liftedBrightness = max(br, 0.86)
        let adjustedSaturation = s > 0.15 ? min(max(s * 0.82, 0.45), 0.88) : s
        let lifted = UIColor(hue: h, saturation: adjustedSaturation, brightness: liftedBrightness, alpha: 1)
        var nr: CGFloat = 0, ng: CGFloat = 0, nb: CGFloat = 0
        lifted.getRed(&nr, green: &ng, blue: &nb, alpha: &a)
        return (nr, ng, nb)
    }
}

/// 帖子详情页、楼中楼与个人主页共用的可点击卖家标签胶囊（支持 `weak` 虚线描边与 `已删 N` 分段展示）。
final class SellerTagBadgeButton: UIControl {
    var onTap: (() -> Void)?
    private(set) var currentBadge: NodeSeekSellerDirectory.ResolvedBadge?

    private let titleLabel = UILabel()
    private let dividerView = UIView()
    private let deletedLabel = UILabel()
    private let contentRow = UIStackView()
    private let borderLayer = CAShapeLayer()
    private let padding = UIEdgeInsets(top: 1.5, left: 6, bottom: 1.5, right: 6)

    override init(frame: CGRect) {
        super.init(frame: frame)
        accessibilityIdentifier = "seller-tag-badge"
        isAccessibilityElement = true
        accessibilityTraits = .button
        layer.cornerRadius = 5.5
        layer.cornerCurve = .continuous
        clipsToBounds = true

        borderLayer.fillColor = UIColor.clear.cgColor
        borderLayer.lineWidth = 1.0
        layer.addSublayer(borderLayer)

        contentRow.axis = .horizontal
        contentRow.alignment = .center
        contentRow.spacing = 4.5
        contentRow.isUserInteractionEnabled = false
        contentRow.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.numberOfLines = 1
        deletedLabel.numberOfLines = 1

        dividerView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            dividerView.widthAnchor.constraint(equalToConstant: 1),
            dividerView.heightAnchor.constraint(equalToConstant: 9)
        ])

        contentRow.addArrangedSubview(titleLabel)
        contentRow.addArrangedSubview(dividerView)
        contentRow.addArrangedSubview(deletedLabel)
        addSubview(contentRow)

        NSLayoutConstraint.activate([
            contentRow.leadingAnchor.constraint(equalTo: leadingAnchor, constant: padding.left),
            contentRow.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -padding.right),
            contentRow.topAnchor.constraint(equalTo: topAnchor, constant: padding.top),
            contentRow.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -padding.bottom)
        ])

        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        addTarget(self, action: #selector(handleTap), for: .touchUpInside)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isHighlighted: Bool {
        didSet {
            alpha = isHighlighted ? 0.68 : 1.0
        }
    }

    func configure(badge: NodeSeekSellerDirectory.ResolvedBadge, font: UIFont = AppTypography.commentBadgeFont()) {
        currentBadge = badge
        titleLabel.font = AppTypography.font(exactPointSize: font.pointSize, weight: .semibold)
        titleLabel.text = badge.badgeTitleText

        if let deletedText = badge.deletedSuffixText {
            let smallSize = max(9.5, font.pointSize - 0.5)
            deletedLabel.font = AppTypography.monospacedDigitFont(exactPointSize: smallSize, weight: .medium)
            deletedLabel.text = deletedText
            dividerView.isHidden = false
            deletedLabel.isHidden = false
        } else {
            deletedLabel.text = nil
            dividerView.isHidden = true
            deletedLabel.isHidden = true
        }

        accessibilityLabel = badge.accessibilitySummary
        accessibilityHint = "点击查看交易标签详情与公开档案"
        applyAppearance()
        invalidateIntrinsicContentSize()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let insetBounds = bounds.insetBy(dx: 0.5, dy: 0.5)
        borderLayer.frame = bounds
        borderLayer.path = UIBezierPath(roundedRect: insetBounds, cornerRadius: max(0, layer.cornerRadius - 0.5)).cgPath
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.hasDifferentColorAppearance(comparedTo: traitCollection) == true {
            applyAppearance()
        }
    }

    override var intrinsicContentSize: CGSize {
        let rowSize = contentRow.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        return CGSize(
            width: ceil(rowSize.width + padding.left + padding.right),
            height: ceil(rowSize.height + padding.top + padding.bottom)
        )
    }

    func expandedHit(_ point: CGPoint, in coordinateView: UIView) -> UIView? {
        guard !isHidden, alpha > 0.01, isUserInteractionEnabled else { return nil }
        let rect = convert(bounds, to: coordinateView).insetBy(dx: -6, dy: -8)
        return rect.contains(point) ? self : nil
    }

    private func applyAppearance() {
        guard let badge = currentBadge else { return }
        let palette = SellerTagColorPalette.resolve(
            hex: badge.primaryTag.colorHex,
            isWeak: badge.primaryTag.isWeak,
            traitCollection: traitCollection
        )
        backgroundColor = palette.background
        titleLabel.textColor = palette.foreground
        deletedLabel.textColor = palette.foreground.withAlphaComponent(0.88)
        dividerView.backgroundColor = palette.foreground.withAlphaComponent(0.35)
        borderLayer.strokeColor = palette.border.cgColor
        borderLayer.lineDashPattern = badge.primaryTag.isWeak ? [3, 2] : nil
    }

    @objc private func handleTap() {
        onTap?()
    }
}

/// 帖子列表行富文本用的线程安全卖家胶囊位图缓存（后台排版时同步生成并复用）。
final class ListSellerBadgeRasterizer: @unchecked Sendable {
    static let shared = ListSellerBadgeRasterizer()

    private struct CacheKey: Hashable {
        let text: String
        let colorHex: String
        let isWeak: Bool
        let pointSizeHundredths: Int
        let isDark: Bool
        let scaleHundredths: Int
    }

    private let lock = NSLock()
    private var cache: [CacheKey: UIImage] = [:]
    private let queue = DispatchQueue(label: "com.nodeseek.app.seller-badge-rasterizer")

    func attributedBadge(
        for badge: NodeSeekSellerDirectory.ResolvedBadge,
        metadataFont: UIFont
    ) -> NSAttributedString? {
        let traits = UITraitCollection.current
        let scale = traits.displayScale > 0 ? traits.displayScale : UIScreen.main.scale
        let badgeFontSize = max(10.0, metadataFont.pointSize - 2.0)
        let text = badge.compactDisplayText
        let key = CacheKey(
            text: text,
            colorHex: badge.primaryTag.colorHex,
            isWeak: badge.primaryTag.isWeak,
            pointSizeHundredths: Int((badgeFontSize * 100).rounded()),
            isDark: traits.userInterfaceStyle == .dark,
            scaleHundredths: Int((scale * 100).rounded())
        )

        let image: UIImage? = {
            lock.lock()
            if let hit = cache[key] {
                lock.unlock()
                return hit
            }
            lock.unlock()

            return queue.sync {
                lock.lock()
                if let hit = cache[key] {
                    lock.unlock()
                    return hit
                }
                lock.unlock()

                let rendered = renderImage(
                    text: text,
                    colorHex: badge.primaryTag.colorHex,
                    isWeak: badge.primaryTag.isWeak,
                    pointSize: badgeFontSize,
                    traits: traits,
                    scale: scale
                )
                if let rendered {
                    lock.lock()
                    if cache.count > 256 { cache.removeAll(keepingCapacity: true) }
                    cache[key] = rendered
                    lock.unlock()
                }
                return rendered
            }
        }()

        guard let image else { return nil }
        let attachment = NSTextAttachment(image: image)
        attachment.bounds = CGRect(
            x: 0,
            y: (metadataFont.capHeight - image.size.height) / 2,
            width: image.size.width,
            height: image.size.height
        )
        return NSAttributedString(attachment: attachment)
    }

    private func renderImage(
        text: String,
        colorHex: String,
        isWeak: Bool,
        pointSize: CGFloat,
        traits: UITraitCollection,
        scale: CGFloat
    ) -> UIImage? {
        let font = AppTypography.monospacedDigitFont(exactPointSize: pointSize, weight: .semibold)
        let palette = SellerTagColorPalette.resolve(hex: colorHex, isWeak: isWeak, traitCollection: traits)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: palette.foreground
        ]
        let textSize = (text as NSString).size(withAttributes: attrs)
        let hPad: CGFloat = 5.5
        let vPad: CGFloat = 1.5
        let canvasSize = CGSize(
            width: ceil(textSize.width + hPad * 2),
            height: ceil(textSize.height + vPad * 2)
        )
        guard canvasSize.width > 2, canvasSize.height > 2 else { return nil }

        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = false

        let rendered = UIGraphicsImageRenderer(size: canvasSize, format: format).image { ctx in
            let rect = CGRect(origin: .zero, size: canvasSize).insetBy(dx: 0.5, dy: 0.5)
            let path = UIBezierPath(roundedRect: rect, cornerRadius: 4.5)
            palette.background.setFill()
            path.fill()

            palette.border.setStroke()
            path.lineWidth = 1.0
            if isWeak {
                let dash: [CGFloat] = [2.5, 2.0]
                path.setLineDash(dash, count: dash.count, phase: 0)
            }
            path.stroke()

            let drawPoint = CGPoint(
                x: (canvasSize.width - textSize.width) / 2,
                y: (canvasSize.height - textSize.height) / 2
            )
            (text as NSString).draw(at: drawPoint, withAttributes: attrs)
        }
        guard rendered.cgImage != nil else { return nil }
        return rendered
    }
}

/// 点击卖家标签弹出的原生交易档案半屏信息卡：展示全部标签、买卖/删帖统计，并支持一键打开公开快照档案。
@MainActor
final class SellerTagDetailSheetViewController: UIViewController {
    private let badge: NodeSeekSellerDirectory.ResolvedBadge
    private let scrollView = UIScrollView()
    private let contentStack = UIStackView()

    init(badge: NodeSeekSellerDirectory.ResolvedBadge) {
        self.badge = badge
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    static func present(badge: NodeSeekSellerDirectory.ResolvedBadge, from presenter: UIViewController?) {
        guard let host = topPresenter(from: presenter) else { return }
        let sheet = SellerTagDetailSheetViewController(badge: badge)
        sheet.modalPresentationStyle = .pageSheet
        if let controller = sheet.sheetPresentationController {
            if #available(iOS 16.0, *) {
                let custom = UISheetPresentationController.Detent.custom(identifier: .init("seller-card")) { _ in
                    310
                }
                controller.detents = [custom, .medium()]
                controller.selectedDetentIdentifier = custom.identifier
            } else {
                controller.detents = [.medium()]
            }
            controller.prefersGrabberVisible = true
            controller.preferredCornerRadius = 20
        }
        host.present(sheet, animated: true)
    }

    private static func topPresenter(from root: UIViewController?) -> UIViewController? {
        var current = root
        while let presented = current?.presentedViewController, !presented.isBeingDismissed {
            current = presented
        }
        return current
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        view.accessibilityIdentifier = "seller-tag-detail-sheet"
        setupUI()
    }

    private func setupUI() {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.alwaysBounceVertical = false

        contentStack.axis = .vertical
        contentStack.spacing = 16
        contentStack.translatesAutoresizingMaskIntoConstraints = false

        // 顶部标题栏：用户名 + UID + 关闭按钮
        let titleLabel = UILabel()
        titleLabel.text = badge.username
        titleLabel.font = AppTypography.font(.headline)
        titleLabel.textColor = .label
        titleLabel.numberOfLines = 1

        let uidLabel = UILabel()
        uidLabel.text = "UID \(badge.uid) · NodeSeek 交易标签档案"
        uidLabel.font = AppTypography.monospacedDigitFont(basePointSize: 12, weight: .regular)
        uidLabel.textColor = .secondaryLabel

        let titleColumn = UIStackView(arrangedSubviews: [titleLabel, uidLabel])
        titleColumn.axis = .vertical
        titleColumn.spacing = 2

        var closeConfig = UIButton.Configuration.gray()
        closeConfig.cornerStyle = .capsule
        closeConfig.image = UIImage(
            systemName: "xmark",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .bold)
        )
        closeConfig.contentInsets = NSDirectionalEdgeInsets(top: 7, leading: 7, bottom: 7, trailing: 7)
        let closeButton = UIButton(configuration: closeConfig, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        closeButton.accessibilityLabel = "关闭"
        closeButton.setContentHuggingPriority(.required, for: .horizontal)

        let headerRow = UIStackView(arrangedSubviews: [titleColumn, UIView(), closeButton])
        headerRow.axis = .horizontal
        headerRow.alignment = .center
        headerRow.spacing = 10

        // 标签流式容器
        let tagsWrapView = SellerTagFlowWrapView(tags: badge.allTags)

        // 四列统计卡片：出售 / 收购 / 已出 / 已删
        let statsCard = UIView()
        statsCard.backgroundColor = .secondarySystemBackground
        statsCard.layer.cornerRadius = 12
        statsCard.layer.cornerCurve = .continuous

        let statsStack = UIStackView(arrangedSubviews: [
            makeStatColumn(title: "出售", value: badge.sells.map(String.init) ?? "?", highlightWarning: false),
            makeStatColumn(title: "收购", value: badge.buys.map(String.init) ?? "?", highlightWarning: false),
            makeStatColumn(title: "已出", value: badge.done.map(String.init) ?? "?", highlightWarning: false),
            makeStatColumn(title: "已删", value: "\(badge.deletedCount)", highlightWarning: badge.deletedCount > 0)
        ])
        statsStack.axis = .horizontal
        statsStack.distribution = .fillEqually
        statsStack.spacing = 6
        statsStack.translatesAutoresizingMaskIntoConstraints = false
        statsCard.addSubview(statsStack)

        NSLayoutConstraint.activate([
            statsStack.leadingAnchor.constraint(equalTo: statsCard.leadingAnchor, constant: 10),
            statsStack.trailingAnchor.constraint(equalTo: statsCard.trailingAnchor, constant: -10),
            statsStack.topAnchor.constraint(equalTo: statsCard.topAnchor, constant: 12),
            statsStack.bottomAnchor.constraint(equalTo: statsCard.bottomAnchor, constant: -12)
        ])

        // 跳转公开档案主按钮
        var openConfig = UIButton.Configuration.filled()
        openConfig.cornerStyle = .large
        openConfig.baseBackgroundColor = .label
        openConfig.baseForegroundColor = .systemBackground
        openConfig.image = UIImage(systemName: "arrow.up.right.square")
        openConfig.imagePadding = 6
        openConfig.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16)
        openConfig.title = "查看买卖记录与已删帖快照"
        openConfig.setTitleFont(AppTypography.font(.subheadline))
        let openArchiveButton = UIButton(configuration: openConfig, primaryAction: UIAction { [weak self] _ in
            self?.openPublicArchive()
        })
        openArchiveButton.accessibilityIdentifier = "seller-tag-open-archive-button"

        contentStack.addArrangedSubview(headerRow)
        contentStack.addArrangedSubview(tagsWrapView)
        contentStack.addArrangedSubview(statsCard)
        contentStack.addArrangedSubview(openArchiveButton)

        view.addSubview(scrollView)
        scrollView.addSubview(contentStack)

        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),

            contentStack.leadingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.leadingAnchor, constant: 20),
            contentStack.trailingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.trailingAnchor, constant: -20),
            contentStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 20),
            contentStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -20)
        ])
    }

    private func makeStatColumn(title: String, value: String, highlightWarning: Bool) -> UIView {
        let valueLabel = UILabel()
        valueLabel.text = value
        valueLabel.font = AppTypography.monospacedDigitFont(basePointSize: 18, weight: .bold)
        valueLabel.textColor = highlightWarning ? .systemRed : .label
        valueLabel.textAlignment = .center

        let titleLabel = UILabel()
        titleLabel.text = title
        titleLabel.font = AppTypography.font(.caption1)
        titleLabel.textColor = highlightWarning ? .systemRed : .secondaryLabel
        titleLabel.textAlignment = .center

        let stack = UIStackView(arrangedSubviews: [valueLabel, titleLabel])
        stack.axis = .vertical
        stack.spacing = 3
        stack.isAccessibilityElement = true
        stack.accessibilityLabel = "\(title) \(value)"
        return stack
    }

    private func openPublicArchive() {
        let safari = SFSafariViewController(url: badge.archiveURL)
        safari.modalPresentationStyle = .pageSheet
        present(safari, animated: true)
    }
}

/// 档案卡片内部的流式折行标签展示视图。
private final class SellerTagFlowWrapView: UIView {
    private let tags: [NodeSeekSellerDirectory.ResolvedTag]
    private var chipViews: [SellerSingleTagChipView] = []
    private var lastWidth: CGFloat = 0
    private var calculatedHeight: CGFloat = 28

    init(tags: [NodeSeekSellerDirectory.ResolvedTag]) {
        self.tags = tags
        super.init(frame: .zero)
        for tag in tags {
            let chip = SellerSingleTagChipView(tagInfo: tag)
            chipViews.append(chip)
            addSubview(chip)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let availableWidth = bounds.width
        guard availableWidth > 0 else { return }

        let hSpacing: CGFloat = 6
        let vSpacing: CGFloat = 6
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0

        for chip in chipViews {
            let size = chip.intrinsicContentSize
            if x > 0, x + size.width > availableWidth {
                x = 0
                y += rowHeight + vSpacing
                rowHeight = 0
            }
            chip.frame = CGRect(origin: CGPoint(x: x, y: y), size: size)
            x += size.width + hSpacing
            rowHeight = max(rowHeight, size.height)
        }

        let newHeight = ceil(y + rowHeight)
        if abs(newHeight - calculatedHeight) > 0.5 || abs(availableWidth - lastWidth) > 0.5 {
            lastWidth = availableWidth
            calculatedHeight = max(24, newHeight)
            invalidateIntrinsicContentSize()
        }
    }

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: calculatedHeight)
    }
}

private final class SellerSingleTagChipView: UIView {
    private let tagInfo: NodeSeekSellerDirectory.ResolvedTag
    private let label = UILabel()
    private let borderLayer = CAShapeLayer()
    private let insets = UIEdgeInsets(top: 3.5, left: 9, bottom: 3.5, right: 9)

    init(tagInfo: NodeSeekSellerDirectory.ResolvedTag) {
        self.tagInfo = tagInfo
        super.init(frame: .zero)
        layer.cornerRadius = 11
        layer.cornerCurve = .continuous
        clipsToBounds = true

        borderLayer.fillColor = UIColor.clear.cgColor
        borderLayer.lineWidth = 1.0
        layer.addSublayer(borderLayer)

        label.text = tagInfo.name
        label.font = AppTypography.font(basePointSize: 12, weight: .semibold)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)

        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: insets.left),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -insets.right),
            label.topAnchor.constraint(equalTo: topAnchor, constant: insets.top),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -insets.bottom)
        ])

        isAccessibilityElement = true
        accessibilityLabel = tagInfo.isWeak ? "\(tagInfo.name)（轻度）" : tagInfo.name
        applyColors()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        borderLayer.frame = bounds
        borderLayer.path = UIBezierPath(
            roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
            cornerRadius: max(0, layer.cornerRadius - 0.5)
        ).cgPath
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.hasDifferentColorAppearance(comparedTo: traitCollection) == true {
            applyColors()
        }
    }

    override var intrinsicContentSize: CGSize {
        let size = label.intrinsicContentSize
        return CGSize(
            width: ceil(size.width + insets.left + insets.right),
            height: ceil(size.height + insets.top + insets.bottom)
        )
    }

    private func applyColors() {
        let palette = SellerTagColorPalette.resolve(
            hex: tagInfo.colorHex,
            isWeak: tagInfo.isWeak,
            traitCollection: traitCollection
        )
        backgroundColor = palette.background
        label.textColor = palette.foreground
        borderLayer.strokeColor = palette.border.cgColor
        borderLayer.lineDashPattern = tagInfo.isWeak ? [3, 2] : nil
    }
}
