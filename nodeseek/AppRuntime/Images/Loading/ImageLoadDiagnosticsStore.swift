//
//  ImageLoadDiagnosticsStore.swift
//  nodeseek
//

import Foundation

nonisolated struct ImageLoadDiagnosticSnapshot: Equatable, Sendable {
    nonisolated enum Phase: Equatable, Sendable {
        case loading(startedAt: Date)
        case succeeded(
            source: ImageDataSource,
            byteCount: Int,
            mimeType: String?,
            durationMs: Int?,
            retriedWithoutReferer: Bool
        )
        case failed(
            reason: String,
            httpStatusCode: Int?,
            mimeType: String?,
            byteCount: Int?,
            durationMs: Int?
        )
    }

    let originalURL: URL
    let resolvedURL: URL?
    let phase: Phase
    let updatedAt: Date
}

nonisolated final class ImageLoadDiagnosticsStore: @unchecked Sendable {
    static let shared = ImageLoadDiagnosticsStore()

    private let lock = NSLock()
    private let maxEntries = 256
    private var entriesByKey: [String: ImageLoadDiagnosticSnapshot] = [:]
    private var keyOrder: [String] = []

    init() {}

    func snapshot(for url: URL) -> ImageLoadDiagnosticSnapshot? {
        let resolvedKey = (ImageURLResolver.resolve(url) ?? url).absoluteString
        let rawKey = url.absoluteString
        lock.lock()
        defer { lock.unlock() }
        return entriesByKey[resolvedKey] ?? entriesByKey[rawKey]
    }

    func clear(for url: URL) {
        let resolvedKey = (ImageURLResolver.resolve(url) ?? url).absoluteString
        let rawKey = url.absoluteString
        lock.lock()
        entriesByKey.removeValue(forKey: resolvedKey)
        entriesByKey.removeValue(forKey: rawKey)
        keyOrder.removeAll { $0 == resolvedKey || $0 == rawKey }
        lock.unlock()
    }

    func recordLoading(originalURL: URL, resolvedURL: URL, startedAt: Date = Date()) {
        store(
            ImageLoadDiagnosticSnapshot(
                originalURL: originalURL,
                resolvedURL: resolvedURL,
                phase: .loading(startedAt: startedAt),
                updatedAt: startedAt
            ),
            for: resolvedURL
        )
    }

    func recordSuccess(
        originalURL: URL,
        resolvedURL: URL,
        source: ImageDataSource,
        byteCount: Int,
        mimeType: String?,
        durationMs: Int?,
        retriedWithoutReferer: Bool
    ) {
        store(
            ImageLoadDiagnosticSnapshot(
                originalURL: originalURL,
                resolvedURL: resolvedURL,
                phase: .succeeded(
                    source: source,
                    byteCount: byteCount,
                    mimeType: mimeType,
                    durationMs: durationMs,
                    retriedWithoutReferer: retriedWithoutReferer
                ),
                updatedAt: Date()
            ),
            for: resolvedURL
        )
    }

    func recordFailure(
        originalURL: URL,
        resolvedURL: URL?,
        reason: String,
        httpStatusCode: Int? = nil,
        mimeType: String? = nil,
        byteCount: Int? = nil,
        durationMs: Int? = nil
    ) {
        let keyURL = resolvedURL ?? originalURL
        store(
            ImageLoadDiagnosticSnapshot(
                originalURL: originalURL,
                resolvedURL: resolvedURL,
                phase: .failed(
                    reason: reason,
                    httpStatusCode: httpStatusCode,
                    mimeType: mimeType,
                    byteCount: byteCount,
                    durationMs: durationMs
                ),
                updatedAt: Date()
            ),
            for: keyURL
        )
    }

    func recordDecodeFailure(
        originalURL: URL,
        resolvedURL: URL,
        mimeType: String?,
        byteCount: Int
    ) {
        let mimeSummary = mimeType?.trimmingCharacters(in: .whitespacesAndNewlines)
        let detail: String
        if let mimeSummary, !mimeSummary.isEmpty {
            detail = "图片数据无法解码（MIME: \(mimeSummary)，\(Self.byteCountText(byteCount))）"
        } else {
            detail = "图片数据无法解码（\(Self.byteCountText(byteCount))）"
        }
        recordFailure(
            originalURL: originalURL,
            resolvedURL: resolvedURL,
            reason: detail,
            httpStatusCode: nil,
            mimeType: mimeSummary,
            byteCount: byteCount,
            durationMs: nil
        )
    }

    static func classifyNetworkFailure(
        data: Data?,
        response: URLResponse?,
        error: Error?
    ) -> (reason: String, httpStatusCode: Int?, mimeType: String?, byteCount: Int?) {
        let httpStatus = (response as? HTTPURLResponse)?.statusCode
        let mimeType = response?.mimeType
        let byteCount = data?.count

        if let urlError = error as? URLError {
            let reason: String
            switch urlError.code {
            case .timedOut:
                reason = "连接超时（图床响应过慢或当前网络无法直连）"
            case .cannotFindHost, .dnsLookupFailed:
                reason = "DNS 解析失败（域名失效或无法解析）"
            case .cannotConnectToHost, .networkConnectionLost:
                reason = "无法连接图床服务器（连接被拒绝或中断）"
            case .notConnectedToInternet, .dataNotAllowed:
                reason = "当前网络未连接"
            case .secureConnectionFailed,
                 .serverCertificateUntrusted,
                 .serverCertificateHasBadDate,
                 .serverCertificateNotYetValid,
                 .serverCertificateHasUnknownRoot,
                 .clientCertificateRejected:
                reason = "HTTPS/SSL 证书或握手失败"
            case .cancelled:
                reason = "请求已取消"
            default:
                reason = "网络请求失败（\(urlError.code.rawValue)）"
            }
            return (reason, httpStatus, mimeType, byteCount)
        }

        if let error {
            return (error.localizedDescription, httpStatus, mimeType, byteCount)
        }

        if let data, HTMLPayloadInspector.containsCloudflareChallenge(data) {
            let prefix = httpStatus.map { "HTTP \($0) · " } ?? ""
            return ("\(prefix)被 Cloudflare 人机验证拦截", httpStatus, mimeType, byteCount)
        }

        if let data, HTMLPayloadInspector.looksLikeHTMLPayload(data) {
            let prefix = httpStatus.map { "HTTP \($0) · " } ?? ""
            return ("\(prefix)返回了网页 HTML 而非图片（链接失效或防盗链跳转）", httpStatus, mimeType, byteCount)
        }

        if let httpStatus, !(200 ..< 300).contains(httpStatus) {
            let hint: String
            switch httpStatus {
            case 401, 403:
                hint = "拒绝访问或防盗链拦截"
            case 404, 410:
                hint = "图片不存在或已删除"
            case 429:
                hint = "请求过于频繁被限流"
            case 500 ... 599:
                hint = "图床服务器异常"
            default:
                hint = "HTTP 状态异常"
            }
            return ("HTTP \(httpStatus)（\(hint)）", httpStatus, mimeType, byteCount)
        }

        if data == nil || data?.isEmpty == true {
            return ("服务器返回了空数据（0 B）", httpStatus, mimeType, 0)
        }

        return ("图片不可用", httpStatus, mimeType, byteCount)
    }

    static func byteCountText(_ bytes: Int) -> String {
        if bytes < 1024 {
            return "\(bytes) B"
        }
        let kb = Double(bytes) / 1024.0
        if kb < 1024 {
            return String(format: "%.1f KB", kb)
        }
        return String(format: "%.2f MB", kb / 1024.0)
    }

    private func store(_ snapshot: ImageLoadDiagnosticSnapshot, for keyURL: URL) {
        let key = keyURL.absoluteString
        lock.lock()
        entriesByKey[key] = snapshot
        keyOrder.removeAll { $0 == key }
        keyOrder.append(key)
        if keyOrder.count > maxEntries, let oldest = keyOrder.first {
            keyOrder.removeFirst()
            entriesByKey.removeValue(forKey: oldest)
        }
        lock.unlock()
    }
}
