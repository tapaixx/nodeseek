//
//  ImageDataLoader.swift
//  nodeseek
//
//  Created by Codex on 2026/5/9.
//

import Foundation

struct ImageDataPayload: Equatable {
    let data: Data
    let mimeType: String?
    let resolvedURL: URL
    let source: ImageDataSource
}

nonisolated enum ImageDataSource: String, Equatable, Sendable {
    case dataURL
    case disk
    case network
}

enum ImageDataError: Error, Equatable {
    case invalidURL
    case unavailable
}

final class ImageDataLoader {
    typealias Completion = (Result<ImageDataPayload, ImageDataError>) -> Void

    static let shared = ImageDataLoader()

    private let session: URLSession
    private let diskCache: ImageDiskCache
    private let stateQueue = DispatchQueue(label: "com.nodeseek.app.imageData.state")
    private var callbacksByURL: [URL: [Completion]] = [:]

    /// 原图磁盘缓存目录，磁盘清理也按这个目录工作。
    nonisolated static var defaultCacheDirectory: URL {
        (FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory)
            .appendingPathComponent("Images", isDirectory: true)
            .appendingPathComponent("originals", isDirectory: true)
    }

    /// 默认原图目录占用，可在后台线程调用。
    nonisolated static func defaultCacheDirectoryByteSize() -> Int {
        DiskCacheTrimmer.byteSize(of: defaultCacheDirectory)
    }

    convenience init() {
        self.init(
            session: URLSession(configuration: ImageRequestFactory.makeSessionConfiguration()),
            diskCache: ImageDiskCache(directory: Self.defaultCacheDirectory)
        )
    }

    init(session: URLSession, diskCache: ImageDiskCache) {
        self.session = session
        self.diskCache = diskCache
    }

    func loadData(for imageURL: URL, completion: @escaping Completion) {
        // 本地生成的报告复用预览、保存和分享链路，不交给 URLSession 下载。
        if imageURL.isFileURL {
            DispatchQueue.global(qos: .userInitiated).async {
                guard let data = try? Data(contentsOf: imageURL),
                      !data.isEmpty,
                      !HTMLPayloadInspector.looksLikeHTMLPayload(data) else {
                    ImageLoadDiagnosticsStore.shared.recordFailure(
                        originalURL: imageURL,
                        resolvedURL: imageURL,
                        reason: "本地图片文件不可用或内容非图片"
                    )
                    completion(.failure(.unavailable))
                    return
                }
                ImageLoadDiagnosticsStore.shared.recordSuccess(
                    originalURL: imageURL,
                    resolvedURL: imageURL,
                    source: .disk,
                    byteCount: data.count,
                    mimeType: nil,
                    durationMs: nil,
                    retriedWithoutReferer: false
                )
                completion(.success(ImageDataPayload(data: data, mimeType: nil, resolvedURL: imageURL, source: .disk)))
            }
            return
        }

        if let dataURLPayload = Self.decodeDataURL(imageURL) {
            ImageLoadDiagnosticsStore.shared.recordSuccess(
                originalURL: imageURL,
                resolvedURL: imageURL,
                source: .dataURL,
                byteCount: dataURLPayload.data.count,
                mimeType: dataURLPayload.mimeType,
                durationMs: nil,
                retriedWithoutReferer: false
            )
            completion(.success(ImageDataPayload(
                data: dataURLPayload.data,
                mimeType: dataURLPayload.mimeType,
                resolvedURL: imageURL,
                source: .dataURL
            )))
            return
        }

        guard let resolvedURL = ImageURLResolver.resolve(imageURL) else {
            ImageLoadDiagnosticsStore.shared.recordFailure(
                originalURL: imageURL,
                resolvedURL: nil,
                reason: "图片 URL 格式无效"
            )
            completion(.failure(.invalidURL))
            return
        }

        if let diskData = diskCache.data(for: resolvedURL) {
            if !diskData.isEmpty, HTMLPayloadInspector.looksLikeHTMLPayload(diskData) == false {
                ImageLoadDiagnosticsStore.shared.recordSuccess(
                    originalURL: imageURL,
                    resolvedURL: resolvedURL,
                    source: .disk,
                    byteCount: diskData.count,
                    mimeType: nil,
                    durationMs: nil,
                    retriedWithoutReferer: false
                )
                completion(.success(ImageDataPayload(
                    data: diskData,
                    mimeType: nil,
                    resolvedURL: resolvedURL,
                    source: .disk
                )))
                return
            } else {
                diskCache.remove(for: resolvedURL)
            }
        }

        let shouldStartRequest = stateQueue.sync { () -> Bool in
            if var callbacks = callbacksByURL[resolvedURL] {
                callbacks.append(completion)
                callbacksByURL[resolvedURL] = callbacks
                return false
            }
            callbacksByURL[resolvedURL] = [completion]
            return true
        }
        guard shouldStartRequest else { return }

        let startedAt = Date()
        ImageLoadDiagnosticsStore.shared.recordLoading(
            originalURL: imageURL,
            resolvedURL: resolvedURL,
            startedAt: startedAt
        )
        performNetworkFetch(
            originalURL: imageURL,
            resolvedURL: resolvedURL,
            startedAt: startedAt,
            includeReferer: true
        )
    }

    private func performNetworkFetch(
        originalURL: URL,
        resolvedURL: URL,
        startedAt: Date,
        includeReferer: Bool
    ) {
        var request = ImageRequestFactory.makeRequest(url: resolvedURL)
        if !includeReferer {
            request.setValue(nil, forHTTPHeaderField: "Referer")
        }

        session.dataTask(with: request) { [weak self] data, response, error in
            guard let self else { return }
            let httpStatus = (response as? HTTPURLResponse)?.statusCode
            let isHTTPError = httpStatus.map { !(200 ..< 300).contains($0) } ?? false

            if includeReferer,
               let httpStatus,
               [401, 403].contains(httpStatus),
               Self.shouldRetryWithoutReferer(url: resolvedURL, data: data) {
                self.performNetworkFetch(
                    originalURL: originalURL,
                    resolvedURL: resolvedURL,
                    startedAt: startedAt,
                    includeReferer: false
                )
                return
            }

            let durationMs = max(0, Int((Date().timeIntervalSince(startedAt) * 1000).rounded()))
            let result: Result<ImageDataPayload, ImageDataError>
            if error == nil,
               !isHTTPError,
               let data,
               !data.isEmpty,
               HTMLPayloadInspector.looksLikeHTMLPayload(data) == false {
                try? self.diskCache.store(data, for: resolvedURL)
                ImageLoadDiagnosticsStore.shared.recordSuccess(
                    originalURL: originalURL,
                    resolvedURL: resolvedURL,
                    source: .network,
                    byteCount: data.count,
                    mimeType: response?.mimeType,
                    durationMs: durationMs,
                    retriedWithoutReferer: !includeReferer
                )
                result = .success(ImageDataPayload(
                    data: data,
                    mimeType: response?.mimeType,
                    resolvedURL: resolvedURL,
                    source: .network
                ))
            } else {
                let failure = ImageLoadDiagnosticsStore.classifyNetworkFailure(
                    data: data,
                    response: response,
                    error: error
                )
                ImageLoadDiagnosticsStore.shared.recordFailure(
                    originalURL: originalURL,
                    resolvedURL: resolvedURL,
                    reason: failure.reason,
                    httpStatusCode: failure.httpStatusCode,
                    mimeType: failure.mimeType,
                    byteCount: failure.byteCount,
                    durationMs: durationMs
                )
                result = .failure(.unavailable)
            }

            let callbacks = self.stateQueue.sync {
                self.callbacksByURL.removeValue(forKey: resolvedURL) ?? []
            }
            callbacks.forEach { $0(result) }
        }.resume()
    }

    func cachedData(for imageURL: URL) -> Data? {
        guard let resolvedURL = ImageURLResolver.resolve(imageURL) else { return nil }
        return diskCache.data(for: resolvedURL)
    }

    func removeCachedData(for imageURL: URL) {
        guard let resolvedURL = ImageURLResolver.resolve(imageURL) else { return }
        diskCache.remove(for: resolvedURL)
    }

    func clearCache() throws {
        try diskCache.clear()
    }

    /// 第三方外链图床返回 401/403（且非 Cloudflare JS 质询页）时，去掉站内 Referer 再试一次，兼容开启防盗链的外部图床。
    private static func shouldRetryWithoutReferer(url: URL, data: Data?) -> Bool {
        guard let host = url.host?.lowercased(), !host.isEmpty else { return false }
        let firstPartySuffixes = ["nodeseek.com", "nodeimage.com"]
        if firstPartySuffixes.contains(where: { host == $0 || host.hasSuffix(".\($0)") }) {
            return false
        }
        if let data, HTMLPayloadInspector.containsCloudflareChallenge(data) {
            return false
        }
        return true
    }

    private static func decodeDataURL(_ url: URL) -> (data: Data, mimeType: String?)? {
        let raw = url.absoluteString
        guard raw.lowercased().hasPrefix("data:"),
              let commaIndex = raw.firstIndex(of: ",")
        else {
            return nil
        }

        let header = String(raw[raw.startIndex ..< commaIndex]).lowercased()
        let payloadStart = raw.index(after: commaIndex)
        let payload = String(raw[payloadStart...])

        guard header.contains(";base64"),
              let data = Data(base64Encoded: payload, options: .ignoreUnknownCharacters)
        else {
            return nil
        }

        let mimeType = header
            .replacingOccurrences(of: "data:", with: "")
            .components(separatedBy: ";")
            .first
        return (data, mimeType)
    }
}
