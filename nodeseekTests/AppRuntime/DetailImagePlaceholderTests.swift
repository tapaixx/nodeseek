import UIKit
import XCTest
@testable import nodeseek

@MainActor
final class DetailImagePlaceholderTests: XCTestCase {
    func testCachedImagesKeepFloorHeightWhenLoadedAgain() throws {
        let stack = DetailBlockStack()
        stack.axis = .vertical
        let url = try DetailWebPTestFixture.url()
        let original = CGSize(width: 1200, height: 948)
        stack.imageSize = { _ in original }
        let image = RenderedContentBlock.image(.init(url: url, altText: nil))
        stack.appendLegacy(Array(repeating: image, count: 6), to: stack, width: 370)
        XCTAssertFalse(stack.hasEstimatedMediaHeight)
        func height() -> CGFloat {
            stack.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize).height
        }
        let initial = height()
        let blocks = stack.arrangedSubviews.compactMap { $0 as? DetailImageBlockView }
        XCTAssertEqual(blocks.count, 6)
        for block in blocks {
            block.applyLoadedImage(.init(image: UIImage(), resolvedKind: nil, originalSize: original))
        }
        XCTAssertEqual(height(), initial)
    }

    func testEachOccurrenceMustResolveBeforeReusingImageHeight() throws {
        let stack = DetailBlockStack()
        let image = RenderedContentBlock.image(.init(url: try DetailWebPTestFixture.url(), altText: nil))
        stack.appendLegacy([image, image], to: stack, width: 320)
        let first = try XCTUnwrap(stack.arrangedSubviews.first as? DetailImageBlockView)
        let last = try XCTUnwrap(stack.arrangedSubviews.last as? DetailImageBlockView)
        // 真实尺寸与占位高度相同，也要结束等待。
        let result = DetailInlineImageResult(image: UIImage(), resolvedKind: nil, originalSize: CGSize(width: 640, height: 480))
        first.applyLoadedImage(result)
        XCTAssertTrue(stack.hasEstimatedMediaHeight)
        last.applyLoadedImage(result)
        XCTAssertFalse(stack.hasEstimatedMediaHeight)
        last.applyLoadedImage(.failure)
        XCTAssertTrue(stack.hasEstimatedMediaHeight)
        stack.removeAllBlocks()
        XCTAssertFalse(stack.hasEstimatedMediaHeight)
    }

    func testBlockKeepsGrayPlaceholderUntilImageCanFit() throws {
        let block = DetailImageBlockView(
            imageBlock: RenderedImageBlock(url: try DetailWebPTestFixture.url(), altText: nil), imageKind: .normal,
            onImageLoaded: { _, _ in }, onImageTapped: {}
        )
        block.frame = CGRect(x: 0, y: 0, width: 160, height: 20)
        block.layoutIfNeeded()
        let placeholder = try XCTUnwrap(block.subviews.compactMap { $0 as? DetailImagePlaceholderView }.first)
        XCTAssertFalse(placeholder.isHidden)
        XCTAssertEqual(placeholder.frame, block.bounds)
        XCTAssertFalse(placeholder.hasFailed)
        let image = try XCTUnwrap(ImageRenderer.downsampledImage(data: DetailWebPTestFixture.data(), maxPixelSize: 160))
        block.applyLoadedImage(DetailInlineImageResult(image: image, resolvedKind: nil, originalSize: CGSize(width: 640, height: 640)))
        block.layoutIfNeeded()
        XCTAssertFalse(placeholder.isHidden, "图片等行高到位时也要保留灰底")
        block.frame.size.height = 160
        block.setNeedsLayout()
        block.layoutIfNeeded()
        XCTAssertTrue(placeholder.isHidden)
    }

    func testFailedBlockAndInlineAttachmentBecomeCompactWithoutReloadLoop() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("broken-\(UUID()).webp")
        try Data("<!doctype html><html>expired image host</html>".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let controller = DetailImageFailureFixtureController(url: url)
        window.rootViewController = controller
        window.windowLevel = .normal + 1
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        try await waitFor {
            let placeholders = self.descendants(of: controller.view, type: DetailImagePlaceholderView.self)
            return placeholders.count == 2 && placeholders.allSatisfy { $0.hasFailed && !$0.isHidden }
        }
        // 等附件重建和 行高回流，确保不会因失败触发反复下载和重排。
        try await Task.sleep(nanoseconds: 400_000_000)
        let placeholders = descendants(of: controller.view, type: DetailImagePlaceholderView.self)
        XCTAssertEqual(placeholders.count, 2)
        XCTAssertTrue(placeholders.allSatisfy { $0.hasFailed && !$0.isHidden })
        XCTAssertEqual(controller.imageSizesReported, 0, "失败不能以 8×8 兜底图污染原图尺寸缓存")
        let block = try XCTUnwrap(controller.stack.arrangedSubviews.first as? DetailImageBlockView)
        let rich = try XCTUnwrap(controller.stack.arrangedSubviews.last as? DetailRichTextView)
        XCTAssertEqual(block.bounds.height, 44, accuracy: 1)
        XCTAssertLessThan(rich.bounds.height, 120)
        XCTAssertGreaterThanOrEqual(rich.frame.minY, block.frame.maxY)
        let invalidations = controller.invalidations
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(controller.invalidations, invalidations)
        for style in [UIUserInterfaceStyle.light, .dark] {
            window.overrideUserInterfaceStyle = style
            controller.view.layoutIfNeeded()
            try await Task.sleep(nanoseconds: 100_000_000)
            let screenshot = XCTAttachment(image: UIGraphicsImageRenderer(bounds: controller.view.bounds).image { _ in
                controller.view.drawHierarchy(in: controller.view.bounds, afterScreenUpdates: true)
            })
            screenshot.name = "Detail-image-failure-\(style == .light ? "light" : "dark")"
            screenshot.lifetime = .keepAlways
            add(screenshot)
        }
    }

    func testLongPressContextMenuExposesOriginalURLAcrossLoadingFailedAndLoadedStates() throws {
        let originalURL = try XCTUnwrap(URL(string: "http://slow-img.example.org/uploads/2026/12/sample-test.webp"))
        ImageLoadDiagnosticsStore.shared.clear(for: originalURL)
        defer { ImageLoadDiagnosticsStore.shared.clear(for: originalURL) }

        let block = DetailImageBlockView(
            imageBlock: RenderedImageBlock(url: originalURL, altText: "sample"),
            imageKind: .normal,
            onImageLoaded: { _, _ in },
            onImageTapped: {}
        )
        XCTAssertTrue(block.interactions.contains { $0 is UIContextMenuInteraction })

        // 1. 加载中状态：菜单标题包含原始链接以及自动升级后的 HTTPS 请求链接
        XCTAssertEqual(block.inspectionLoadState, .loading)
        let loadingMenu = block.makeContextMenuForTesting()
        XCTAssertTrue(loadingMenu.title.contains("http://slow-img.example.org/uploads/2026/12/sample-test.webp"))
        XCTAssertTrue(loadingMenu.title.contains("https://slow-img.example.org/uploads/2026/12/sample-test.webp"))
        let loadingActionTitles = loadingMenu.children.compactMap { ($0 as? UIAction)?.title }
        XCTAssertTrue(loadingActionTitles.contains(DetailListStrings.text("image-copy-url")))
        XCTAssertTrue(loadingActionTitles.contains(DetailListStrings.text("image-reload")))
        XCTAssertFalse(loadingActionTitles.contains(DetailListStrings.text("image-view-large")))

        // 2. 失败状态：菜单标题直接展示具体失败诊断原因
        ImageLoadDiagnosticsStore.shared.recordFailure(
            originalURL: originalURL,
            resolvedURL: ImageURLResolver.resolve(originalURL),
            reason: "HTTP 403（拒绝访问或防盗链拦截）",
            httpStatusCode: 403,
            mimeType: "text/plain",
            byteCount: 19,
            durationMs: 420
        )
        block.applyLoadedImage(.failure)
        XCTAssertEqual(block.inspectionLoadState, .failed)
        let failedMenu = block.makeContextMenuForTesting()
        XCTAssertTrue(failedMenu.title.contains(originalURL.absoluteString))
        XCTAssertTrue(failedMenu.title.contains("HTTP 403"))

        // 3. 已加载状态：支持查看大图 + 复制原始链接
        let validImage = try XCTUnwrap(ImageRenderer.downsampledImage(data: DetailWebPTestFixture.data(), maxPixelSize: 120))
        ImageLoadDiagnosticsStore.shared.recordSuccess(
            originalURL: originalURL,
            resolvedURL: try XCTUnwrap(ImageURLResolver.resolve(originalURL)),
            source: .network,
            byteCount: 4096,
            mimeType: "image/webp",
            durationMs: 180,
            retriedWithoutReferer: true
        )
        block.applyLoadedImage(DetailInlineImageResult(image: validImage, resolvedKind: nil, originalSize: CGSize(width: 640, height: 640)))
        XCTAssertEqual(block.inspectionLoadState, .loaded)
        let loadedMenu = block.makeContextMenuForTesting()
        let loadedActionTitles = loadedMenu.children.compactMap { ($0 as? UIAction)?.title }
        XCTAssertTrue(loadedActionTitles.contains(DetailListStrings.text("image-view-large")))
        XCTAssertTrue(loadedActionTitles.contains(DetailListStrings.text("image-copy-url")))

        DetailImageURLInspector.copyOriginalURL(originalURL)
        XCTAssertEqual(UIPasteboard.general.string, originalURL.absoluteString)
    }

    private func descendants<T: UIView>(of view: UIView, type: T.Type) -> [T] {
        view.subviews.flatMap { child in
            (child as? T).map { [$0] } ?? descendants(of: child, type: type)
        }
    }

    private func waitFor(_ condition: () -> Bool) async throws {
        let start = ProcessInfo.processInfo.systemUptime
        while !condition() {
            if ProcessInfo.processInfo.systemUptime - start > 5 {
                XCTFail("等待图片失败占位超时")
                throw DetailOriginalFileError.unavailable
            }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
    }
}

@MainActor
private final class DetailImageFailureFixtureController: UIViewController {
    private let url: URL
    let stack = DetailBlockStack()
    var imageSizesReported = 0
    var invalidations = 0
    init(url: URL) { self.url = url; super.init(nibName: nil, bundle: nil) }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        stack.axis = .vertical
        stack.spacing = 24
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            stack.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            stack.widthAnchor.constraint(equalToConstant: 320)
        ])
        stack.imageSize = { _ in CGSize(width: 640, height: 640) }
        stack.onImageSize = { [weak self] _, _ in self?.imageSizesReported += 1 }
        stack.onSizeChange = { [weak self] in self?.invalidations += 1 }
        let inline = DTCoreTextHTMLContentRenderer().renderTextBlocks(
            fragment: "<p>我也试试<img src='\(url.absoluteString)'></p>", baseURL: NodeSeekSite.baseURL, maxImageWidth: 320
        )
        stack.appendLegacy([.image(.init(url: url, altText: nil))] + inline, to: stack, width: 320)
    }
}
