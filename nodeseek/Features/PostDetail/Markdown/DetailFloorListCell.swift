import UIKit

final class DetailFloorListCell: UICollectionViewCell, UIContextMenuInteractionDelegate {
    private let separator = UIView()
    private let avatar = UIImageView()
    private let actions = UIStackView()
    private let footer = UIScrollView()
    private let actionSpacer = UIView()
    private var actionButtons: [FloorButton] = []
    private var usedButtonCount = 0

    private final class FloorButton: UIButton {
        var perform: (() -> Void)?
        lazy var minimumWidth = widthAnchor.constraint(greaterThanOrEqualToConstant: 0)

        func prepare() {
            setContentHuggingPriority(.required, for: .horizontal)
            setContentCompressionResistancePriority(.required, for: .horizontal)
            NSLayoutConstraint.activate([
                minimumWidth,
                heightAnchor.constraint(greaterThanOrEqualToConstant: PostDetailContentLayout.reactionActionHeight)
            ])
            addTarget(self, action: #selector(tapped), for: .touchUpInside)
        }

        @objc private func tapped() { perform?() }
    }
    private let identity = UIStackView()
    private let header = UIStackView()
    private let threadButton = UIButton(type: .system)
    private let floorNumber = UILabel()
    private let timestamp = UILabel()
    private let levelBadge = AuthorLevelBadgeLabel()
    private let sellerBadgeButton = SellerTagBadgeButton()
    private let posterBadge = UILabel()
    private let badgeRow = UIStackView()
    /// 作者标签放不下时折到下一行。
    private let overflowRows = UIStackView()
    private var badgeLabels: [AuthorBadgeLabel] = []
    private let floorBadge = UIImageView()
    /// 管理记录入口，逻辑在 Features/RulingHistory。
    private let rulingButton = RulingHistoryEntryButton()
    private let riskWarning = DetailRiskWarningView()
    private var topInset: NSLayoutConstraint!
    private var headerHeight: NSLayoutConstraint!
    private var bottomInset: CGFloat = 0
    private var authorName = ""
    private var authorURL: URL?
    private var openAuthor: ((URL) -> Void)?
    private var openThread: (() -> Void)?
    private var storedTimeText: String?
    private var storedIsReply = false
    private var storedHasBadges = false
    private var storedBadgeCount = 0
    private var storedAuthorRank: Int?
    private var storedJoinDateText: String?
    private var isJoinDateExpanded = false
    var onJoinDateExpansionChange: ((Bool) -> Void)?
    var authorID: Int?
    var textIndent: CGFloat = 0
    let stack = UIStackView()
    let heading = UILabel()
    let metadata = UILabel()
    struct FloorAction {
        let title: String
        var image: UIImage?
        let perform: () -> Bool
    }

    private let menuSurface = UIView()
    private weak var anchorHighlight: UIView?
    var floorActions: [FloorAction] = [] {
        didSet {
            for label in [heading, floorNumber, metadata] { label.accessibilityCustomActions = nil }
            let anchor = !heading.isHidden ? heading : !floorNumber.isHidden ? floorNumber : metadata
            anchor.accessibilityCustomActions = floorActions.map { action in
                UIAccessibilityCustomAction(name: action.title) { _ in action.perform() }
            }
            if anchor === metadata && metadata.text?.isEmpty != false {
                metadata.accessibilityLabel = DetailListStrings.text("more")
            }
        }
    }
    /// 主楼计数过万按「万 / 亿」缩写；回复楼层显示原数字。
    var compactCounts = false
    private(set) var body = DetailBlockStack()
    private(set) var request: DetailFloorRequest?
    private(set) var contentInstalled = false
    private var signatureLoading = false
    /// 正文和签名装好即可展示首屏，图片尺寸可以稍后回填。
    var isSettled: Bool { contentInstalled && !signatureLoading && !body.isLayingOutDisclosures }
    var canReuseHeight: Bool {
        isSettled && !body.hasEstimatedMediaHeight && signatureStack?.hasEstimatedMediaHeight != true
    }
    private(set) var copyText: String?
    var onNative: (([DetailLayoutBlock]) -> Void)?
    private let signatureSectionView = UIStackView()
    private let signatureCollapsedRow = UIStackView()
    private let signatureCollapsedButton = UIButton(type: .system)
    private let signatureExpandedCard = UIView()
    private let signatureCardTitleLabel = UILabel()
    private let signatureCollapseButton = UIButton(type: .system)
    private let signatureContentHost = UIStackView()
    private var pendingSignatureHTML: String?
    private var pendingSignaturePointSize: CGFloat = 0
    private var isSignatureExpanded = false
    var onSignatureExpansionChange: ((Bool) -> Void)?
    private var signatureStack: DetailBlockStack?
    private var signatureTask: Task<Void, Never>?
    var renderTask: Task<Void, Never>?
    var didInstall: (() -> Void)?
    final class Receiver {
        private weak var cell: DetailFloorListCell?

        init(_ cell: DetailFloorListCell) { self.cell = cell }

        func install(_ request: DetailFloorRequest, _ layout: sending DetailFloorLayout) {
            cell?.install(request, layout)
        }
    }
    private(set) lazy var receiver = Receiver(self)

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.backgroundColor = .systemBackground
        stack.axis = .vertical
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)
        let inset = PostDetailContentLayout.horizontalInset
        topInset = stack.topAnchor.constraint(equalTo: contentView.topAnchor)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: inset),
            stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -inset),
            topInset
        ])
        heading.font = AppTypography.font(.headline)
        metadata.font = AppTypography.font(.subheadline)
        metadata.textColor = .secondaryLabel
        for label in [heading, metadata, floorNumber, timestamp] {
            label.numberOfLines = 0
        }
        floorNumber.textColor = .tertiaryLabel
        floorNumber.textAlignment = .natural
        floorNumber.setContentHuggingPriority(.required, for: .horizontal)
        timestamp.accessibilityIdentifier = "detail-floor-metadata"
        timestamp.textColor = .secondaryLabel
        // 把菜单装在正文的同级视图上，文字和媒体的触摸不会进入菜单的识别器。
        menuSurface.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        menuSurface.frame = contentView.bounds
        menuSurface.addInteraction(UIContextMenuInteraction(delegate: self))
        menuSurface.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapNearBodyLink(_:))))
        contentView.insertSubview(menuSurface, at: 0)
        avatar.widthAnchor.constraint(equalToConstant: PostDetailContentLayout.avatarSize).isActive = true
        avatar.heightAnchor.constraint(equalToConstant: PostDetailContentLayout.avatarSize).isActive = true
        avatar.contentMode = .scaleAspectFill
        avatar.clipsToBounds = true
        avatar.backgroundColor = .secondarySystemBackground
        avatar.layer.cornerRadius = PostDetailContentLayout.avatarCornerRadius
        avatar.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(showAuthor)))
        avatar.addInteraction(UIContextMenuInteraction(delegate: self))
        // E2E 按这些标识定位作者，不要改名。
        avatar.accessibilityIdentifier = "comment-author-avatar"
        metadata.accessibilityIdentifier = "comment-author-name"
        metadata.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(showAuthor)))
        metadata.addInteraction(UIContextMenuInteraction(delegate: self))
        // 作者名、楼主、状态标签各自独立，作者名过长时先换行，标签保持完整。
        metadata.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        levelBadge.isHidden = true
        levelBadge.isUserInteractionEnabled = true
        levelBadge.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(levelBadgeTapped)))
        sellerBadgeButton.isHidden = true
        posterBadge.accessibilityIdentifier = "detail-poster-badge"
        posterBadge.text = DetailListStrings.text("poster")
        posterBadge.textColor = .systemOrange
        badgeRow.spacing = 5
        badgeRow.alignment = .center
        floorBadge.isAccessibilityElement = true
        floorBadge.contentMode = .scaleAspectFit
        threadButton.setImage(UIImage(systemName: "arrow.turn.down.right"), for: .normal)
        threadButton.tintColor = .tertiaryLabel
        threadButton.isHidden = true
        threadButton.accessibilityLabel = DetailListStrings.text("thread-replies")
        threadButton.addTarget(self, action: #selector(threadButtonTapped), for: .touchUpInside)
        for view in [levelBadge, sellerBadgeButton, posterBadge, badgeRow, floorBadge, threadButton] as [UIView] {
            view.setContentHuggingPriority(.required, for: .horizontal)
            view.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        identity.spacing = 5
        identity.alignment = .center
        identity.addArrangedSubview(metadata)
        identity.addArrangedSubview(levelBadge)
        identity.addArrangedSubview(posterBadge)
        identity.addArrangedSubview(badgeRow)
        identity.addArrangedSubview(UIView())
        identity.addArrangedSubview(floorBadge)
        identity.setCustomSpacing(6, after: floorBadge)
        identity.addArrangedSubview(threadButton)
        identity.setCustomSpacing(2, after: threadButton)
        identity.addArrangedSubview(floorNumber)
        header.axis = .vertical
        header.distribution = .equalCentering
        header.spacing = 3
        header.addArrangedSubview(identity)
        overflowRows.axis = .vertical
        overflowRows.alignment = .leading
        overflowRows.spacing = 3
        overflowRows.isHidden = true
        header.addArrangedSubview(overflowRows)
        header.addArrangedSubview(timestamp)
        header.isLayoutMarginsRelativeArrangement = true
        headerHeight = header.heightAnchor.constraint(greaterThanOrEqualToConstant: 28)
        headerHeight.isActive = true
        stack.addArrangedSubview(heading)
        stack.addArrangedSubview(header)
        stack.addArrangedSubview(body)
        body.axis = .vertical
        body.spacing = 8
        setupSignatureSection()
        stack.addArrangedSubview(signatureSectionView)
        riskWarning.isHidden = true
        stack.addArrangedSubview(riskWarning)

        contentView.addSubview(avatar)
        avatar.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            avatar.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            avatar.topAnchor.constraint(equalTo: header.topAnchor)
        ])
        separator.translatesAutoresizingMaskIntoConstraints = false
        separator.backgroundColor = .separator
        contentView.addSubview(separator)
        NSLayoutConstraint.activate([
            separator.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            separator.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            separator.heightAnchor.constraint(equalToConstant: 1 / max(1, traitCollection.displayScale))
        ])
        actions.spacing = PostDetailContentLayout.reactionActionSpacing
        actions.addArrangedSubview(actionSpacer)
        actions.translatesAutoresizingMaskIntoConstraints = false
        footer.showsHorizontalScrollIndicator = false
        footer.addSubview(actions)
        stack.addArrangedSubview(footer)
        NSLayoutConstraint.activate([
            actions.leadingAnchor.constraint(equalTo: footer.contentLayoutGuide.leadingAnchor),
            actions.trailingAnchor.constraint(equalTo: footer.contentLayoutGuide.trailingAnchor),
            actions.topAnchor.constraint(equalTo: footer.contentLayoutGuide.topAnchor),
            actions.bottomAnchor.constraint(equalTo: footer.contentLayoutGuide.bottomAnchor),
            actions.heightAnchor.constraint(equalTo: footer.frameLayoutGuide.heightAnchor),
            actions.widthAnchor.constraint(greaterThanOrEqualTo: footer.frameLayoutGuide.widthAnchor)
        ])
        let fit = actions.widthAnchor.constraint(equalTo: footer.frameLayoutGuide.widthAnchor)
        fit.priority = .defaultLow
        fit.isActive = true
        footer.isHidden = true
    }

    func configureHeader(title: String?, requiredLevel: Int?, name: String, isPoster: Bool = false, badges: [String], time: String?,
                         floor: String?, isHot: Bool = false, isPinnedCopy: Bool = false, showsRiskWarning: Bool = false,
                         authorRank: Int? = nil, authorJoinDateText: String? = nil, isJoinDateExpanded: Bool = false,
                         sellerBadge: NodeSeekSellerDirectory.ResolvedBadge? = nil, onTapSellerBadge: (() -> Void)? = nil,
                         authorMetaText: String? = nil) {
        let isReply = title == nil
        storedIsReply = isReply
        storedHasBadges = !badges.isEmpty
        storedBadgeCount = badges.count
        storedTimeText = time
        storedAuthorRank = authorRank
        let resolvedJoinText = authorJoinDateText ?? authorMetaText
        storedJoinDateText = resolvedJoinText
        self.isJoinDateExpanded = isJoinDateExpanded
        let hasAuthor = AuthorDisplayPolicy.isDisplayable(name)
        // 详情只跟随 App 内字号设置，与正文一致，不随系统字号缩放。
        let small = AppTypography.commentMetadataFont()
        let badgeFont = AppTypography.commentBadgeFont()
        let authorFont = isReply ? AppTypography.commentAuthorFont() : AppTypography.detailMetadataFont()
        let author = NSMutableAttributedString(string: hasAuthor ? name : "", attributes: [
            .font: authorFont, .foregroundColor: isReply ? ReadingColors.text : UIColor.secondaryLabel
        ])
        metadata.accessibilityLabel = nil
        metadata.accessibilityValue = nil
        metadata.attributedText = author
        metadata.isHidden = author.length == 0
        applyLevelBadge(hasAuthor: hasAuthor, badgeFont: badgeFont)
        configureSellerBadge(sellerBadge, hasAuthor: hasAuthor, badgeFont: badgeFont, onTap: onTapSellerBadge)
        posterBadge.font = badgeFont
        posterBadge.isHidden = !isPoster
        while badgeLabels.count < badges.count {
            let label = AuthorBadgeLabel()
            badgeLabels.append(label)
            badgeRow.addArrangedSubview(label)
        }
        for (index, label) in badgeLabels.enumerated() {
            label.isHidden = index >= badges.count
            if index < badges.count { label.configure(badges[index], font: badgeFont) }
        }
        riskWarning.isHidden = !showsRiskWarning
        floorNumber.font = small
        floorNumber.text = floor
        floorNumber.isHidden = floor?.isEmpty != false
        applyTimestamp(time: time)
        floorBadge.isHidden = !(isHot || isPinnedCopy) || floorNumber.isHidden
        floorBadge.image = UIImage(systemName: isPinnedCopy ? "pin.fill" : "flame.fill",
                                 withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold))
        floorBadge.tintColor = isPinnedCopy ? .systemRed : .systemOrange
        floorBadge.accessibilityIdentifier = isPinnedCopy ? "detail-pinned-badge" : "detail-hot-badge"
        floorBadge.accessibilityLabel = DetailListStrings.text(isPinnedCopy ? "pinned" : "hot-comment")
        header.directionalLayoutMargins = .init(top: 0, leading: hasAuthor ? PostDetailContentLayout.avatarSize + PostDetailContentLayout.avatarSpacing : 0, bottom: 0, trailing: 0)
        wrapBadges(Array(badgeLabels.prefix(badges.count)))
        headerHeight.constant = !isReply && hasAuthor ? PostDetailContentLayout.avatarSize : 0
        header.isHidden = !isReply && !hasAuthor && badges.isEmpty && metadata.isHidden && timestamp.isHidden
        separator.isHidden = !isReply
        heading.isHidden = isReply
        let titleFont = AppTypography.detailTitleFont()
        heading.font = titleFont
        heading.attributedText = title.map { title in
            let text = NSMutableAttributedString(string: title, attributes: [.font: titleFont, .foregroundColor: ReadingColors.text])
            if let requiredLevel {
                text.append(NSAttributedString(string: " 🔒 \(requiredLevel)", attributes: [.font: authorFont, .foregroundColor: UIColor.systemRed]))
            }
            return text
        }
        topInset.constant = isReply ? PostDetailContentLayout.commentTopInset : 18
        bottomInset = isReply ? PostDetailContentLayout.commentBottomInset : 14
        stack.spacing = isReply ? 8 : 12
        stack.setCustomSpacing(header.isHidden ? 18 : stack.spacing, after: heading)
        stack.setCustomSpacing(isReply ? 8 : 18, after: header)
        body.spacing = stack.spacing
    }

    /// 异步拿到作者等级与注册时间后，就地刷新等级微胶囊，注册时间默认保持折叠。
    func updateAuthorMeta(rank: Int?, joinDateText: String?) {
        storedAuthorRank = rank
        storedJoinDateText = joinDateText
        applyLevelBadge(hasAuthor: !metadata.isHidden, badgeFont: AppTypography.commentBadgeFont())
        wrapBadges(Array(badgeLabels.prefix(storedBadgeCount)))
    }

    /// 异步更新卖家标签胶囊。
    func updateSellerBadge(_ badge: NodeSeekSellerDirectory.ResolvedBadge?, onTap: (() -> Void)?) {
        configureSellerBadge(badge, hasAuthor: !metadata.isHidden, badgeFont: AppTypography.commentBadgeFont(), onTap: onTap)
        wrapBadges(Array(badgeLabels.prefix(storedBadgeCount)))
    }

    private func applyLevelBadge(hasAuthor: Bool, badgeFont: UIFont) {
        if hasAuthor, let rank = storedAuthorRank {
            let trimmedJoin = storedJoinDateText?.trimmingCharacters(in: .whitespacesAndNewlines)
            let validJoin = (trimmedJoin?.isEmpty == false) ? trimmedJoin : nil
            levelBadge.configure(
                rank: rank,
                joinDateText: validJoin,
                isExpanded: isJoinDateExpanded,
                font: badgeFont
            )
            levelBadge.isHidden = false
        } else {
            levelBadge.isHidden = true
        }
    }

    private func configureSellerBadge(
        _ badge: NodeSeekSellerDirectory.ResolvedBadge?,
        hasAuthor: Bool,
        badgeFont: UIFont,
        onTap: (() -> Void)?
    ) {
        sellerBadgeButton.removeFromSuperview()
        if hasAuthor, let badge {
            sellerBadgeButton.configure(badge: badge, font: badgeFont)
            sellerBadgeButton.onTap = onTap
            sellerBadgeButton.isHidden = false
        } else {
            sellerBadgeButton.onTap = nil
            sellerBadgeButton.isHidden = true
        }
    }

    @objc func levelBadgeTapped() {
        let trimmedJoin = storedJoinDateText?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedJoin?.isEmpty == false else { return }
        isJoinDateExpanded.toggle()
        applyLevelBadge(hasAuthor: !metadata.isHidden, badgeFont: AppTypography.commentBadgeFont())
        wrapBadges(Array(badgeLabels.prefix(storedBadgeCount)))
        onJoinDateExpansionChange?(isJoinDateExpanded)
    }

    private func applyTimestamp(time: String?) {
        let small = AppTypography.commentMetadataFont()
        let monoSmall = AppTypography.monospacedDigitFont(exactPointSize: small.pointSize, weight: .regular)
        let trimmedTime = time?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let trimmedTime, !trimmedTime.isEmpty else {
            timestamp.attributedText = nil
            timestamp.text = nil
            timestamp.isHidden = true
            return
        }
        timestamp.attributedText = NSAttributedString(string: trimmedTime, attributes: [
            .font: monoSmall,
            .foregroundColor: UIColor.secondaryLabel
        ])
        timestamp.isHidden = false
    }

    func configureAuthor(name: String, avatarURL: URL?, profileURL: URL?, open: @escaping (URL) -> Void) {
        avatar.isHidden = !AuthorDisplayPolicy.isDisplayable(name)
        avatar.isUserInteractionEnabled = profileURL != nil
        metadata.isUserInteractionEnabled = profileURL != nil
        authorName = name
        authorURL = profileURL
        openAuthor = open
        // 名字可点开主页，读屏说明用途。
        if profileURL != nil, let display = AuthorDisplayPolicy.displayName(from: name) {
            metadata.accessibilityLabel = String(format: DetailListStrings.text("view-profile"), display)
            metadata.accessibilityTraits = .button
        } else {
            metadata.accessibilityTraits = .staticText
        }
        if !avatar.isHidden { ImageLoad.url(avatarURL).toAvatar(requestID: request?.id ?? name).into(avatar) }
    }

    /// 需在 configureHeader 之前调用，折行时才能把图标排在对应标签后面。
    func configureRulingEntry(perform: (() -> Void)?) {
        rulingButton.onTap = perform
    }

    func configureThreadEntry(floor: Int?, perform: (() -> Void)?) {
        openThread = perform
        let isEnabled = floor != nil && perform != nil
        threadButton.isHidden = !isEnabled
        guard let floor, isEnabled else {
            threadButton.accessibilityIdentifier = nil
            return
        }
        let small = AppTypography.commentMetadataFont()
        // 跟随楼号字体缩放，.small + light 让图标比楼号更轻，只作提示不抢阅读注意力。
        let config = UIImage.SymbolConfiguration(font: small, scale: .small)
            .applying(UIImage.SymbolConfiguration(weight: .light))
        threadButton.setPreferredSymbolConfiguration(config, forImageIn: .normal)
        threadButton.accessibilityIdentifier = "detail-floor-thread-button-\(floor)"
        threadButton.accessibilityLabel = "\(DetailListStrings.text("thread-replies")) #\(floor)"
    }

    @objc private func threadButtonTapped() {
        openThread?()
    }

    /// 作者标签按作者栏实际宽度折行：第一行跟在作者名、等级、楼主之后，右侧留出热评和楼层号。
    private func wrapBadges(_ labels: [AuthorBadgeLabel]) {
        rulingButton.removeFromSuperview()
        sellerBadgeButton.removeFromSuperview()
        rulingButton.updateSymbol(font: AppTypography.commentMetadataFont())
        // 作者栏与正文同在楼层内容区，左侧再让出头像；主楼正文不缩进，不能直接用正文宽度。
        let contentWidth = request.map { $0.appearance.width + textIndent } ?? stack.bounds.width
        let width = contentWidth - header.directionalLayoutMargins.leading
        let spacing = identity.spacing
        func size(_ view: UIView) -> CGFloat { view.isHidden ? 0 : ceil(view.intrinsicContentSize.width) + spacing }
        var used = size(metadata) + size(levelBadge) + size(posterBadge) + size(floorBadge) + size(threadButton) + size(floorNumber)
        var lineHasContent = !metadata.isHidden || !levelBadge.isHidden || !posterBadge.isHidden
        var lines: [[UIView]] = [[]]
        if !sellerBadgeButton.isHidden {
            let w = ceil(sellerBadgeButton.intrinsicContentSize.width)
            if lineHasContent, used + w > width {
                lines.append([])
                used = 0
            }
            lines[lines.count - 1].append(sellerBadgeButton)
            used += w + spacing
            lineHasContent = true
        }
        var rulingPlaced = rulingButton.onTap == nil
        for label in labels {
            // 管理记录图标紧跟第一个可查询的标签，与它一起折行。
            let withRuling = !rulingPlaced && label.supportsRulingHistory
            let views: [UIView] = withRuling ? [label, rulingButton] : [label]
            if withRuling { rulingPlaced = true }
            let w = views.map { ceil($0.intrinsicContentSize.width) }.reduce(-spacing) { $0 + $1 + spacing }
            // 行首的标签即使超宽也放下，避免空行。
            if lineHasContent, used + w > width {
                lines.append([])
                used = 0
            }
            lines[lines.count - 1].append(contentsOf: views)
            used += w + spacing
            lineHasContent = true
        }
        lines[0].forEach(badgeRow.addArrangedSubview)
        badgeRow.isHidden = lines[0].isEmpty
        overflowRows.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for line in lines.dropFirst() {
            let row = UIStackView(arrangedSubviews: line)
            row.spacing = spacing
            row.alignment = .center
            overflowRows.addArrangedSubview(row)
        }
        overflowRows.isHidden = lines.count == 1
    }

    @objc private func showAuthor() {
        if let authorURL { openAuthor?(authorURL) }
    }

    // 行末和段落边缘可能落在菜单背景上。仅补单击；长按仍由选字或楼层菜单处理。
    @objc private func tapNearBodyLink(_ tap: UITapGestureRecognizer) {
        openLink(near: tap.location(in: contentView))
    }

    /// 点在正文、签名文字之外的空白处时，找附近的链接。签名在正文下方，点到签名顶部以下时先按签名的放大点击区找。
    func openLink(near point: CGPoint) {
        if let signatureStack, point.y >= signatureStack.convert(signatureStack.bounds, to: contentView).minY {
            for case let text as DetailSelectableTextView in allSubviews(of: signatureStack)
            where !text.isHidden && text.activateLink(at: contentView.convert(point, to: text)) {
                return
            }
        }
        let padding = DetailSelectableTextView.linkHitPadding
        var closest: (url: URL, distance: CGFloat)?
        func visit(_ view: UIView) {
            let point = contentView.convert(point, to: view)
            guard !view.isHidden, view.alpha > 0.01,
                  view.bounds.insetBy(dx: -padding, dy: -padding).contains(point),
                  !view.clipsToBounds || view.bounds.contains(point) else { return }
            if let text = view as? DetailSelectableTextView {
                if let hit = text.linkHit(at: point), hit.distance < closest?.distance ?? .infinity {
                    closest = hit
                }
            } else {
                for child in view.subviews { visit(child) }
            }
        }
        visit(body)
        if let closest { body.onLink?(closest.url) }
    }

    private func allSubviews(of view: UIView) -> [UIView] {
        view.subviews + view.subviews.flatMap(allSubviews)
    }

    func flashAnchorHighlight() {
        clearAnchorHighlight()
        let overlay = UIView(frame: contentView.bounds)
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        overlay.isUserInteractionEnabled = false
        overlay.accessibilityIdentifier = "detail-anchor-highlight"
        overlay.backgroundColor = NodeSeekLinkStyle.color.withAlphaComponent(0.16)
        contentView.addSubview(overlay)
        anchorHighlight = overlay
        UIView.animate(withDuration: 0.35, delay: 0.8, options: [.curveEaseOut, .allowUserInteraction]) {
            overlay.alpha = 0
        } completion: { _ in overlay.removeFromSuperview() }
    }

    func clearAnchorHighlight() {
        anchorHighlight?.removeFromSuperview()
        anchorHighlight = nil
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        // 只在 UIKit 命中当前楼层后扩大楼号热区，避免隐藏的热评拦截其他楼层的触摸。
        guard let hit = super.hitTest(point, with: event) else { return nil }
        if let ruling = rulingButton.expandedHit(point, in: self) { return ruling }
        if let sellerHit = sellerBadgeButton.expandedHit(point, in: self) { return sellerHit }
        if let levelHit = levelBadge.expandedHit(point, in: self) { return levelHit }
        if !signatureSectionView.isHidden {
            if !signatureCollapsedButton.isHidden {
                let toggleRect = signatureCollapsedButton.convert(signatureCollapsedButton.bounds, to: self).insetBy(dx: -8, dy: -8)
                if toggleRect.contains(point) { return signatureCollapsedButton }
            }
            if !signatureCollapseButton.isHidden {
                let collapseRect = signatureCollapseButton.convert(signatureCollapseButton.bounds, to: self).insetBy(dx: -12, dy: -10)
                if collapseRect.contains(point) { return signatureCollapseButton }
            }
        }
        if !threadButton.isHidden, threadButton.isUserInteractionEnabled, openThread != nil {
            let iconRect = threadButton.convert(threadButton.bounds, to: self)
            let combinedRect = floorNumber.isHidden
                ? iconRect
                : iconRect.union(floorNumber.convert(floorNumber.bounds, to: self))
            let expandedRect = combinedRect.insetBy(dx: -8, dy: -10)
            if expandedRect.contains(point) {
                return threadButton
            }
        }
        guard !floorActions.isEmpty else { return hit }
        if hit === threadButton { return hit }
        if let text = hit as? DetailSelectableTextView {
            return text.handlesTouch(at: convert(point, to: text)) ? text : menuSurface
        }
        if !avatar.isHidden, avatar.bounds.contains(convert(point, to: avatar)) { return hit }
        if hit === metadata && metadata.isUserInteractionEnabled { return hit }
        if hit === self || hit === contentView || hit === stack || hit === heading || hit.isDescendant(of: header) {
            return menuSurface
        }
        if (hit === actionSpacer || hit === actions || hit === footer),
           footer.contentSize.width <= footer.bounds.width + 1 {
            return menuSurface
        }
        var container: UIView? = hit
        while let view = container as? UIStackView {
            if view === body || view === signatureStack { return menuSurface }
            container = view.superview
        }
        return hit
    }

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        if interaction.view === menuSurface {
            guard let request, !floorActions.isEmpty else { return nil }
            let actions = floorActions
            return UIContextMenuConfiguration(identifier: request.id as NSString, previewProvider: nil) { _ in
                UIMenu(children: actions.map { action in UIAction(title: action.title, image: action.image) { _ in _ = action.perform() } })
            }
        }
        guard interaction.view === avatar || interaction.view === metadata, let authorURL else { return nil }
        return UserAvatarMenu.avatarConfiguration(url: authorURL, name: authorName, source: self)
    }

    private func floorPreview(_ interaction: UIContextMenuInteraction, _ configuration: UIContextMenuConfiguration) -> UITargetedPreview? {
        guard interaction.view === menuSurface, let request,
              configuration.identifier as? String == request.id, contentView.window != nil else { return nil }
        // 手势挂在空白层上，系统浮起和放回的快照应包含整层回复。
        return UITargetedPreview(view: contentView)
    }

    @available(iOS 16.0, *)
    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configuration: UIContextMenuConfiguration,
                                highlightPreviewForItemWithIdentifier identifier: NSCopying) -> UITargetedPreview? {
        floorPreview(interaction, configuration)
    }

    @available(iOS 16.0, *)
    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configuration: UIContextMenuConfiguration,
                                dismissalPreviewForItemWithIdentifier identifier: NSCopying) -> UITargetedPreview? {
        floorPreview(interaction, configuration)
    }

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                previewForHighlightingMenuWithConfiguration configuration: UIContextMenuConfiguration) -> UITargetedPreview? {
        floorPreview(interaction, configuration)
    }

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                previewForDismissingMenuWithConfiguration configuration: UIContextMenuConfiguration) -> UITargetedPreview? {
        floorPreview(interaction, configuration)
    }

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, willPerformPreviewActionForMenuWith configuration: UIContextMenuConfiguration, animator: UIContextMenuInteractionCommitAnimating) {
        guard interaction.view === avatar || interaction.view === metadata else { return }
        animator.addCompletion { [weak self] in self?.showAuthor() }
    }

    func replaceActions(_ configure: () -> Void) {
        usedButtonCount = 0
        configure()
        for button in actionButtons.dropFirst(usedButtonCount) {
            button.perform = nil
            button.minimumWidth.constant = 0
            button.isHidden = true
        }
        footer.isHidden = usedButtonCount == 0
    }

    func addVotes(like: Int?, chicken: Int?, oppose: Int?, liked: Bool, rewarded: Bool, opposed: Bool, isOwn: Bool,
                  onLike: (() -> Void)? = nil, onChicken: (() -> Void)? = nil, onOppose: (() -> Void)? = nil) {
        if liked || (!isOwn && onLike != nil) || (like ?? 0) > 0 {
            addAction("like", symbol: liked ? "hand.thumbsup.fill" : "hand.thumbsup", count: like, selected: liked, enabled: !isOwn && onLike != nil, perform: onLike)
        }
        if (!isOwn && onChicken != nil) || (chicken ?? 0) > 0 {
            addAction("chicken", symbol: "fork.knife", count: chicken, selected: rewarded, enabled: !isOwn && onChicken != nil, perform: onChicken)
        }
        if (!isOwn && onOppose != nil) || (oppose ?? 0) > 0 {
            addAction("oppose", symbol: opposed ? "hand.thumbsdown.fill" : "hand.thumbsdown", count: oppose, selected: opposed, enabled: !isOwn && onOppose != nil, perform: onOppose)
        }
    }

    func addAction(_ key: String, symbol: String, count: Int? = nil, selected: Bool = false, enabled: Bool = true,
                   label: String? = nil, identifier: String? = nil, perform: (() -> Void)?) {
        let button: FloorButton
        if usedButtonCount < actionButtons.count {
            button = actionButtons[usedButtonCount]
        } else {
            button = FloorButton(type: .system)
            button.prepare()
            actionButtons.append(button)
            actions.addArrangedSubview(button)
        }
        usedButtonCount += 1
        button.isHidden = false
        button.perform = perform
        let config = UIImage.SymbolConfiguration(pointSize: PostDetailContentLayout.reactionSymbolPointSize, weight: .regular)
        let icon = key == "chicken" ? UIImage(named: "ChickenLeg") : UIImage(systemName: symbol)
        button.setImage(icon?.applyingSymbolConfiguration(config)?.withRenderingMode(.alwaysTemplate), for: .normal)
        // 系统按钮默认会把符号按自身样式再放大一档，固定为 14pt 才与正文配套。
        button.setPreferredSymbolConfiguration(config, forImageIn: .normal)
        button.isEnabled = enabled || perform == nil
        button.isUserInteractionEnabled = perform != nil
        button.accessibilityTraits = perform == nil ? .staticText : .button
        if selected { button.accessibilityTraits.insert(.selected) }
        let displayedCount = selected && (key == "like" || key == "favorite") ? nil : count
        footer.isHidden = false
        button.setTitle(displayedCount.flatMap { $0 > 0 ? " " + (compactCounts ? PostDetailContentLayout.reactionCountText($0) : String($0)) : nil }, for: .normal)
        button.titleLabel?.font = AppTypography.commentActionFont()
        button.minimumWidth.constant = (displayedCount ?? 0) > 0 ? PostDetailContentLayout.reactionActionMinWidth : PostDetailContentLayout.reactionIconOnlyWidth
        button.accessibilityLabel = DetailListStrings.text(label ?? key)
        button.accessibilityIdentifier = identifier
        button.accessibilityValue = (key == "like" ? count : displayedCount).map { String($0) }
        button.tintColor = selected ? (key == "chicken" || key == "favorite" ? .systemOrange : .systemRed) : UIColor.secondaryLabel.withAlphaComponent(PostDetailContentLayout.inactiveReactionAlpha)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    deinit { renderTask?.cancel(); signatureTask?.cancel() }

    override func prepareForReuse() {
        super.prepareForReuse()
        clear()
    }

    func clear() {
        clearAnchorHighlight()
        renderTask?.cancel()
        renderTask = nil
        signatureTask?.cancel()
        signatureTask = nil
        signatureLoading = false
        pendingSignatureHTML = nil
        pendingSignaturePointSize = 0
        isSignatureExpanded = false
        onSignatureExpansionChange = nil
        signatureSectionView.isHidden = true
        signatureCollapsedRow.isHidden = true
        signatureCollapsedButton.isHidden = true
        signatureCollapseButton.isHidden = true
        signatureExpandedCard.isHidden = true
        signatureStack?.removeFromSuperview()
        signatureStack = nil
        onNative = nil
        AvatarImageLoader.shared.cancel(on: avatar)
        avatar.image = nil
        levelBadge.isHidden = true
        sellerBadgeButton.isHidden = true
        sellerBadgeButton.onTap = nil
        sellerBadgeButton.removeFromSuperview()
        authorID = nil
        storedTimeText = nil
        storedIsReply = false
        storedHasBadges = false
        storedBadgeCount = 0
        storedAuthorRank = nil
        storedJoinDateText = nil
        isJoinDateExpanded = false
        onJoinDateExpansionChange = nil
        authorURL = nil
        authorName = ""
        openAuthor = nil
        openThread = nil
        threadButton.isHidden = true
        threadButton.accessibilityIdentifier = nil
        rulingButton.onTap = nil
        rulingButton.removeFromSuperview()
        replaceActions {}
        footer.contentOffset = .zero
        contentInstalled = false
        request = nil
        copyText = nil
        didInstall = nil
        body.removeFromSuperview()
        body = DetailBlockStack()
        body.axis = .vertical
        body.spacing = 8
        stack.insertArrangedSubview(body, at: 2)
        floorActions = []
        accessibilityIdentifier = nil
    }

    func bind(_ request: DetailFloorRequest) {
        // diffable 重配可跳过 prepareForReuse；首次绑定和刚完成复用的空楼层无需再拆一次视图。
        if self.request != nil { clear() }
        self.request = request
        body.appearance = request.appearance
        copyText = request.source.visibleMarkdown
        accessibilityIdentifier = request.id
    }

    func installPageSummary(_ request: DetailFloorRequest, hasAvatar: Bool) {
        body.isHidden = true
        if !hasAvatar {
            avatar.isHidden = true
            header.directionalLayoutMargins.leading = 0
            headerHeight.constant = 0
        }
        install(request, .native([]))
    }

    private func install(_ delivered: DetailFloorRequest, _ layout: consuming DetailFloorLayout) {
        guard request == delivered else { return }
        contentInstalled = true
        body.removeAllBlocks()
        switch layout {
        case .native(let blocks):
            onNative?(blocks)
            body.append(blocks, to: body, width: delivered.appearance.width)
        case .webpage(let blocks):
            #if DEBUG
            body.appendMarkdownFallbackNotice(for: delivered.source)
            #endif
            body.appendLegacy(blocks, to: body, width: delivered.appearance.width)
            copyText = copyText ?? CommentCopyTextFormatter.plainText(from: blocks, includingStickerCodes: true)
        }
        body.refreshPlayback()
        didInstall?()
    }

    /// 正文与签名的动图都按是否在可视区内播放。
    func refreshPlayback() {
        body.refreshPlayback()
        signatureStack?.refreshPlayback()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.hasDifferentColorAppearance(comparedTo: traitCollection) == true {
            updateSignatureSurfaceBorders()
        }
    }

    /// 配置可折叠签名区（默认显示紧凑轻胶囊，点击展开后以圆角轻卡片包裹签名内容）。
    func configureSignature(_ html: String, pointSize: CGFloat, expanded: Bool, for floor: DetailFloorRequest) {
        pendingSignatureHTML = html
        pendingSignaturePointSize = pointSize
        isSignatureExpanded = expanded
        signatureSectionView.directionalLayoutMargins = .init(top: 2, leading: textIndent, bottom: 2, trailing: 0)
        signatureSectionView.isHidden = false
        applySignaturePresentationState()
        if expanded {
            loadSignature(html, pointSize: pointSize, for: floor)
        } else {
            signatureTask?.cancel()
            signatureTask = nil
            signatureLoading = false
            signatureStack?.removeFromSuperview()
            signatureStack = nil
        }
    }

    private func setupSignatureSection() {
        signatureSectionView.axis = .vertical
        signatureSectionView.spacing = 0
        signatureSectionView.isLayoutMarginsRelativeArrangement = true
        signatureSectionView.directionalLayoutMargins = .init(top: 2, leading: 0, bottom: 2, trailing: 0)
        signatureSectionView.isHidden = true

        // 折叠态：左对齐圆角轻胶囊，去除横跨整行的生硬分割线。
        var collapsedConfig = UIButton.Configuration.plain()
        collapsedConfig.contentInsets = NSDirectionalEdgeInsets(top: 5, leading: 10, bottom: 5, trailing: 10)
        collapsedConfig.imagePlacement = .trailing
        collapsedConfig.imagePadding = 4
        collapsedConfig.cornerStyle = .capsule
        signatureCollapsedButton.configuration = collapsedConfig
        signatureCollapsedButton.layer.cornerRadius = 13
        signatureCollapsedButton.layer.cornerCurve = .continuous
        signatureCollapsedButton.layer.borderWidth = 0.5
        signatureCollapsedButton.clipsToBounds = true
        signatureCollapsedButton.accessibilityIdentifier = "detail-signature-toggle"
        signatureCollapsedButton.setContentHuggingPriority(.required, for: .horizontal)
        signatureCollapsedButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        signatureCollapsedButton.isHidden = true
        signatureCollapsedButton.addTarget(self, action: #selector(toggleSignatureTapped), for: .touchUpInside)

        signatureCollapsedRow.axis = .horizontal
        signatureCollapsedRow.alignment = .center
        signatureCollapsedRow.addArrangedSubview(signatureCollapsedButton)
        signatureCollapsedRow.addArrangedSubview(UIView())
        signatureCollapsedRow.isHidden = true

        // 展开态：圆角轻卡片容器（左上角「签名」、右上角「收起 ⌃」、下方挂载签名正文）。
        signatureExpandedCard.backgroundColor = .secondarySystemBackground
        signatureExpandedCard.layer.cornerRadius = 10
        signatureExpandedCard.layer.cornerCurve = .continuous
        signatureExpandedCard.layer.borderWidth = 0.5
        signatureExpandedCard.clipsToBounds = true
        signatureExpandedCard.isHidden = true

        signatureCardTitleLabel.text = "签名"
        signatureCardTitleLabel.textColor = .secondaryLabel
        signatureCardTitleLabel.translatesAutoresizingMaskIntoConstraints = false

        var collapseConfig = UIButton.Configuration.plain()
        collapseConfig.contentInsets = NSDirectionalEdgeInsets(top: 2, leading: 6, bottom: 2, trailing: 2)
        collapseConfig.imagePlacement = .trailing
        collapseConfig.imagePadding = 3
        signatureCollapseButton.configuration = collapseConfig
        signatureCollapseButton.accessibilityIdentifier = "detail-signature-toggle"
        signatureCollapseButton.translatesAutoresizingMaskIntoConstraints = false
        signatureCollapseButton.isHidden = true
        signatureCollapseButton.addTarget(self, action: #selector(toggleSignatureTapped), for: .touchUpInside)

        signatureContentHost.axis = .vertical
        signatureContentHost.spacing = 4
        signatureContentHost.translatesAutoresizingMaskIntoConstraints = false

        signatureExpandedCard.addSubview(signatureCardTitleLabel)
        signatureExpandedCard.addSubview(signatureCollapseButton)
        signatureExpandedCard.addSubview(signatureContentHost)

        signatureSectionView.addArrangedSubview(signatureCollapsedRow)
        signatureSectionView.addArrangedSubview(signatureExpandedCard)

        NSLayoutConstraint.activate([
            signatureCardTitleLabel.leadingAnchor.constraint(equalTo: signatureExpandedCard.leadingAnchor, constant: 10),
            signatureCardTitleLabel.topAnchor.constraint(equalTo: signatureExpandedCard.topAnchor, constant: 8),

            signatureCollapseButton.trailingAnchor.constraint(equalTo: signatureExpandedCard.trailingAnchor, constant: -8),
            signatureCollapseButton.centerYAnchor.constraint(equalTo: signatureCardTitleLabel.centerYAnchor),
            signatureCollapseButton.leadingAnchor.constraint(greaterThanOrEqualTo: signatureCardTitleLabel.trailingAnchor, constant: 8),

            signatureContentHost.leadingAnchor.constraint(equalTo: signatureExpandedCard.leadingAnchor, constant: 10),
            signatureContentHost.trailingAnchor.constraint(equalTo: signatureExpandedCard.trailingAnchor, constant: -10),
            signatureContentHost.topAnchor.constraint(equalTo: signatureCardTitleLabel.bottomAnchor, constant: 6),
            signatureContentHost.bottomAnchor.constraint(equalTo: signatureExpandedCard.bottomAnchor, constant: -9)
        ])
        applySignaturePresentationState()
        updateSignatureSurfaceBorders()
    }

    private func applySignaturePresentationState() {
        let font = AppTypography.commentMetadataFont()

        var collapsedConfig = signatureCollapsedButton.configuration ?? .plain()
        collapsedConfig.title = "签名 · 点击展开"
        collapsedConfig.setTitleFont(font)
        collapsedConfig.image = UIImage(
            systemName: "chevron.down",
            withConfiguration: UIImage.SymbolConfiguration(font: font, scale: .small)
        )
        collapsedConfig.baseForegroundColor = .secondaryLabel
        collapsedConfig.background.backgroundColor = .secondarySystemBackground
        signatureCollapsedButton.configuration = collapsedConfig
        signatureCollapsedButton.accessibilityLabel = "展开签名"

        signatureCardTitleLabel.font = font
        var collapseConfig = signatureCollapseButton.configuration ?? .plain()
        collapseConfig.title = "收起"
        collapseConfig.setTitleFont(font)
        collapseConfig.image = UIImage(
            systemName: "chevron.up",
            withConfiguration: UIImage.SymbolConfiguration(font: font, scale: .small)
        )
        collapseConfig.baseForegroundColor = .systemBlue
        signatureCollapseButton.configuration = collapseConfig
        signatureCollapseButton.accessibilityLabel = "收起签名"

        if signatureSectionView.isHidden {
            signatureCollapsedRow.isHidden = true
            signatureCollapsedButton.isHidden = true
            signatureCollapseButton.isHidden = true
            signatureExpandedCard.isHidden = true
        } else if isSignatureExpanded {
            signatureCollapsedRow.isHidden = true
            signatureCollapsedButton.isHidden = true
            signatureExpandedCard.isHidden = false
            signatureCollapseButton.isHidden = false
        } else {
            signatureCollapsedRow.isHidden = false
            signatureCollapsedButton.isHidden = false
            signatureExpandedCard.isHidden = true
            signatureCollapseButton.isHidden = true
        }
        updateSignatureSurfaceBorders()
    }

    private func updateSignatureSurfaceBorders() {
        let borderColor = UIColor.separator.withAlphaComponent(traitCollection.userInterfaceStyle == .dark ? 0.55 : 0.38)
            .resolvedColor(with: traitCollection).cgColor
        signatureCollapsedButton.layer.borderColor = borderColor
        signatureExpandedCard.layer.borderColor = borderColor
    }

    @objc private func toggleSignatureTapped() {
        guard let html = pendingSignatureHTML, let floor = request else { return }
        isSignatureExpanded.toggle()
        applySignaturePresentationState()
        if isSignatureExpanded {
            loadSignature(html, pointSize: pendingSignaturePointSize, for: floor)
            onSignatureExpansionChange?(true)
        } else {
            signatureTask?.cancel()
            signatureTask = nil
            signatureLoading = false
            signatureStack?.removeFromSuperview()
            signatureStack = nil
            onSignatureExpansionChange?(false)
            didInstall?()
        }
    }

    /// 签名用 TextKit 排版，字号单独给出；结构不支持时退回网页渲染。
    func loadSignature(_ html: String, pointSize: CGFloat, for floor: DetailFloorRequest) {
        signatureTask?.cancel()
        signatureStack?.removeFromSuperview()
        signatureStack = nil
        let usesCardContainer = !signatureExpandedCard.isHidden
        let cardHorizontalPadding: CGFloat = usesCardContainer ? 20 : 0
        let signatureWidth = max(1, floor.appearance.width - cardHorizontalPadding)
        let appearance = DetailTextAppearance(width: signatureWidth, pointSize: pointSize,
                                              scale: floor.appearance.scale, dark: floor.appearance.dark)
        let request = DetailFloorRequest(id: floor.id, version: floor.version, source: .init(html: html, visibleMarkdown: nil),
                                         appearance: appearance, baseURL: floor.baseURL)
        signatureLoading = true
        signatureTask = body.renderer.startSignature(request) { [weak self] _, layout in
            guard let self, self.request == floor else { return }
            self.signatureLoading = false
            guard self.pendingSignatureHTML == nil || self.isSignatureExpanded else { return }
            let signature = DetailBlockStack()
            signature.axis = .vertical
            signature.spacing = 4
            signature.onLink = self.body.onLink
            signature.onSignatureLinks = self.body.onSignatureLinks
            // 签名里每个链接至少 72×48 的点击区。
            signature.linkTargetSize = CGSize(width: 72, height: 48)
            signature.onPhotos = self.body.onPhotos
            signature.onStickerSizeChange = self.body.onStickerSizeChange
            signature.imageSize = self.body.imageSize
            signature.onImageSize = self.body.onImageSize
            signature.onSizeChange = self.body.onSizeChange
            signature.viewport = self.body.viewport
            self.signatureStack = signature
            signature.accessibilityIdentifier = "detail-signature"
            if usesCardContainer {
                signature.isLayoutMarginsRelativeArrangement = false
                self.signatureContentHost.addArrangedSubview(signature)
            } else {
                signature.isLayoutMarginsRelativeArrangement = true
                signature.directionalLayoutMargins = .init(top: 0, leading: self.textIndent, bottom: 0, trailing: 0)
                let insertIndex = self.stack.arrangedSubviews.firstIndex(of: self.signatureSectionView).map { $0 + 1 } ?? 3
                self.stack.insertArrangedSubview(signature, at: insertIndex)
            }
            switch layout {
            case .native(let blocks):
                signature.append(blocks, to: signature, width: signatureWidth)
            case .webpage(let blocks):
                signature.appendLegacy(PostDetailViewController.styledSignatureBlocks(blocks), to: signature, width: signatureWidth)
            }
            signature.refreshPlayback()
            self.didInstall?()
        }
    }

    func measuredHeight(width: CGFloat) -> CGFloat {
        let size = CGSize(width: width - 2 * PostDetailContentLayout.horizontalInset, height: UIView.layoutFittingCompressedSize.height)
        let measured = stack.systemLayoutSizeFitting(size, withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
        return ceil(measured.height + topInset.constant + bottomInset)
    }
}

/// 作者等级微胶囊：按等级区分语义色（Lv0–1 暖橙提醒，Lv2–3 灰，Lv4–5 青蓝，Lv6+ 靛紫）；注册时间默认折叠，点击可就地展开为「LvX · 注册 YYYY-MM-DD」。
final class AuthorLevelBadgeLabel: UILabel {
    private let insets = UIEdgeInsets(top: 1.5, left: 5.5, bottom: 1.5, right: 5.5)
    private var currentRank = 0
    private(set) var canToggleJoinDate = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        accessibilityIdentifier = "detail-author-level-badge"
        layer.cornerRadius = 5
        layer.cornerCurve = .continuous
        clipsToBounds = true
        textAlignment = .center
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(rank: Int, joinDateText: String? = nil, isExpanded: Bool = false, font: UIFont) {
        currentRank = rank
        let trimmedJoin = joinDateText?.trimmingCharacters(in: .whitespacesAndNewlines)
        canToggleJoinDate = trimmedJoin?.isEmpty == false
        if isExpanded, let trimmedJoin, !trimmedJoin.isEmpty {
            text = "Lv\(rank) · \(trimmedJoin)"
            accessibilityLabel = "等级 Lv\(rank)，\(trimmedJoin)"
            accessibilityHint = "点击收起注册时间"
        } else {
            text = "Lv\(rank)"
            accessibilityLabel = "等级 Lv\(rank)"
            accessibilityHint = canToggleJoinDate ? "点击展开注册时间" : nil
        }
        accessibilityTraits = canToggleJoinDate ? .button : .staticText
        self.font = AppTypography.monospacedDigitFont(exactPointSize: font.pointSize, weight: .semibold)
        applyColors()
        invalidateIntrinsicContentSize()
    }

    func expandedHit(_ point: CGPoint, in coordinateView: UIView) -> UIView? {
        guard !isHidden, alpha > 0.01, isUserInteractionEnabled, canToggleJoinDate else { return nil }
        let rect = convert(bounds, to: coordinateView).insetBy(dx: -6, dy: -8)
        return rect.contains(point) ? self : nil
    }

    private func applyColors() {
        let isDark = traitCollection.userInterfaceStyle == .dark
        switch currentRank {
        case ...1:
            textColor = isDark ? .systemOrange : UIColor(red: 0.78, green: 0.43, blue: 0.04, alpha: 1)
            backgroundColor = UIColor.systemOrange.withAlphaComponent(isDark ? 0.22 : 0.14)
        case 2...3:
            textColor = .secondaryLabel
            backgroundColor = .tertiarySystemFill
        case 4...5:
            textColor = isDark ? .systemTeal : UIColor(red: 0.04, green: 0.45, blue: 0.56, alpha: 1)
            backgroundColor = UIColor.systemTeal.withAlphaComponent(isDark ? 0.24 : 0.13)
        default:
            textColor = isDark ? .systemIndigo : UIColor(red: 0.32, green: 0.27, blue: 0.72, alpha: 1)
            backgroundColor = UIColor.systemIndigo.withAlphaComponent(isDark ? 0.28 : 0.13)
        }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.hasDifferentColorAppearance(comparedTo: traitCollection) == true {
            applyColors()
        }
    }

    override func drawText(in rect: CGRect) { super.drawText(in: rect.inset(by: insets)) }

    override var intrinsicContentSize: CGSize {
        let size = super.intrinsicContentSize
        return CGSize(width: size.width + insets.left + insets.right, height: size.height + insets.top + insets.bottom)
    }
}

/// 作者状态标签。禁言、封禁和交易风险标红，账号停用保留普通样式。
final class AuthorBadgeLabel: UILabel {
    private let insets = UIEdgeInsets(top: 2, left: 5, bottom: 2, right: 5)
    private(set) var supportsRulingHistory = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        accessibilityIdentifier = "detail-author-badge"
        layer.cornerRadius = 4
        layer.borderWidth = 1
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(_ text: String, font: UIFont) {
        self.text = text
        self.font = font
        accessibilityLabel = text
        supportsRulingHistory = RulingHistoryEntry.supportsLookup(text)
        applyColors()
    }

    private func applyColors() {
        let isWarning = supportsRulingHistory && text != "已停用"
        textColor = isWarning ? .systemRed : .label
        layer.borderColor = (isWarning ? UIColor.systemRed : UIColor.separator).resolvedColor(with: traitCollection).cgColor
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        applyColors()
    }

    override func drawText(in rect: CGRect) { super.drawText(in: rect.inset(by: insets)) }

    override var intrinsicContentSize: CGSize {
        let size = super.intrinsicContentSize
        return CGSize(width: size.width + insets.left + insets.right, height: size.height + insets.top + insets.bottom)
    }
}

/// 楼主等级过低时的交易提醒卡片。
final class DetailRiskWarningView: UIView {
    static let message = AppL10n.text("『温馨提醒』检测到楼主用户等级在lv1以下，交易需要通过中介，禁止发起拼车")
    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        accessibilityIdentifier = "detail-risk-warning"
        backgroundColor = UIColor.systemOrange.withAlphaComponent(0.12)
        layer.cornerRadius = 12
        layer.cornerCurve = .continuous
        clipsToBounds = true
        let icon = UIImageView(image: UIImage(systemName: "exclamationmark.shield.fill"))
        icon.tintColor = .systemOrange
        icon.isAccessibilityElement = false
        label.text = Self.message
        label.font = AppTypography.font(.subheadline)
        label.textColor = .label
        label.numberOfLines = 0
        for view in [icon, label] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 20),
            icon.heightAnchor.constraint(equalToConstant: 20),
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            icon.topAnchor.constraint(equalTo: topAnchor, constant: 14),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
            icon.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -12)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

enum DetailListStrings {
    static func text(_ key: String) -> String { NSLocalizedString(key, tableName: "DetailPrototype", comment: "") }
}
