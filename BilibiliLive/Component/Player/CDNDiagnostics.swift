//
//  CDNDiagnostics.swift
//  BilibiliLive
//

import Alamofire
import Foundation

extension DataRequest {
    // Reject a full-file response before Alamofire starts buffering a movie.
    // Some CDNs deliver valid 206s chunked, without a Content-Length header.
    func validateMediaRange(_ requested: MediaByteRange, allowShorter: Bool = false) -> Self {
        let queue = DispatchQueue.global(qos: .utility)
        return onHTTPResponse(on: queue) { response, completion in
            guard response.statusCode == 206,
                  let header = response.value(forHTTPHeaderField: "Content-Range"),
                  let parsed = MediaRangeParsing.parseContentRange(header),
                  parsed.range.start == requested.start,
                  parsed.range.end == requested.end || (allowShorter && parsed.range.end < requested.end),
                  response.expectedContentLength < 0 || response.expectedContentLength == parsed.range.length
            else {
                completion(.cancel)
                return
            }
            completion(.allow)
        }.downloadProgress(queue: queue) { [weak self] progress in
            if progress.completedUnitCount > requested.length { self?.cancel() }
        }
    }
}

/// 主动实测各 CDN 候选节点的吞吐。
///
/// 用固定大小的 Range 请求实测各 CDN 候选吞吐。
/// 静态域名分级已不再承担选速职责（仅 PCDN 垫底），起播 sidx 也只验证连通性。
enum CDNDiagnostics {
    struct ProbeResult {
        let url: String
        let bytes: Int
        /// 首字节之后的传输耗时，反映纯下载速度
        let transferTime: TimeInterval
        /// DNS + 建连 + TLS + 首字节等待，跨境链路的高 RTT 主要体现在这里
        let setupTime: TimeInterval
        let error: String?

        var host: String {
            URLComponents(string: url)?.host ?? "unknown"
        }

        var isPCDN: Bool {
            BVideoUrlUtils.isPCDN(url)
        }

        var mbps: Double? {
            guard error == nil, transferTime > 0, bytes > 0 else { return nil }
            return Double(bytes) * 8 / transferTime / 1_000_000
        }
    }

    /// 菜单手动测速 / 运行时切换：较大样本，结果更稳
    private static let fullProbeBytes = 2 * 1024 * 1024
    /// 起播择优：并发测速样本，避免选到低延迟但限速的节点拖慢 4K 起播与跳转
    private static let quickProbeBytes = 256 * 1024
    /// 首个达到该实测吞吐即可立刻胜出，不必等其余候选完成
    private static let fastEnoughMbps: Double = 18.0
    /// 仅当胜出节点吞吐达标时才写入 5 分钟缓存，避免慢节点污染后续起播
    private static let minCacheableMbps: Double = 12.0
    /// 最近最快节点缓存（5 分钟内起播直接命中，0ms）
    private static let cacheLock = NSLock()
    private static var cachedHost: (host: String, expiresAt: Date)?
    private static let hostCacheTTL: TimeInterval = 300

    static func recordFastestHost(_ host: String) {
        cacheLock.lock()
        cachedHost = (host: host, expiresAt: Date().addingTimeInterval(hostCacheTTL))
        cacheLock.unlock()
    }

    static func invalidateHostCache(host: String? = nil) {
        cacheLock.lock()
        if host == nil || cachedHost?.host == host {
            cachedHost = nil
        }
        cacheLock.unlock()
    }

    private static func validCachedHost() -> String? {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        guard let entry = cachedHost, entry.expiresAt > Date() else {
            cachedHost = nil
            return nil
        }
        return entry.host
    }

    private static let session: Session = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 15
        config.headers = HTTPHeaders(["User-Agent": Keys.userAgent])
        return Session(configuration: config)
    }()

    private static let quickSession: Session = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 1.8
        config.timeoutIntervalForResource = 2.5
        config.headers = HTTPHeaders(["User-Agent": Keys.userAgent])
        return Session(configuration: config)
    }()

    /// 逐个实测所有候选，返回原始结果供调用方自行判断（如运行时健康检测比较吞吐）。
    /// 顺序测而非并发：并发会让候选互相抢带宽导致结果失真。
    static func probeAll(urls: [String]) async -> [ProbeResult] {
        await probeAll(urls: urls, bytes: fullProbeBytes, session: session)
    }

    /// 起播用并发竞速 + 短期缓存：命中缓存 0ms 返回；冷启动并发竞速前 3 个非 PCDN 节点，取首个成功响应。
    static func pickFastestHost(urls: [String]) async -> String? {
        let nonPCDN = urls.filter { !BVideoUrlUtils.isPCDN($0) }
        let pool = nonPCDN.isEmpty ? urls : nonPCDN
        guard pool.count > 1 else {
            return pool.first.flatMap { URLComponents(string: $0)?.host }
        }

        if let cached = validCachedHost(),
           pool.contains(where: { URLComponents(string: $0)?.host == cached })
        {
            Logger.info("[cdn] 起播命中缓存 host: \(cached)")
            return cached
        }

        let raceCandidates = Array(pool.prefix(3))
        let winner = await withTaskGroup(of: ProbeResult.self, returning: ProbeResult?.self) { group in
            for url in raceCandidates {
                group.addTask {
                    await probe(url: url, bytes: quickProbeBytes, session: quickSession)
                }
            }
            var best: ProbeResult?
            for await result in group {
                guard let speed = result.mbps else { continue }
                if let currentBest = best?.mbps {
                    if speed > currentBest {
                        best = result
                    }
                } else {
                    best = result
                }
                if speed >= fastEnoughMbps {
                    group.cancelAll()
                    return result
                }
            }
            return best
        }

        guard !Task.isCancelled else { return nil }
        if let winner {
            let speedValue = winner.mbps ?? 0
            if speedValue >= minCacheableMbps {
                recordFastestHost(winner.host)
            }
            let speed = winner.mbps.map { String(format: "%.1fMbps", $0) } ?? "-"
            let cachedHint = speedValue >= minCacheableMbps ? "已缓存" : "低于阈值未缓存"
            Logger.info("[cdn] 起播并发竞速胜出 (\(quickProbeBytes / 1024)KB): \(winner.host)=\(speed) (\(cachedHint))")
            return winner.host
        }

        let fallback = pool.first.flatMap { URLComponents(string: $0)?.host }
        Logger.info("[cdn] 起播并发竞速均失败，回退首个候选: \(fallback ?? "nil")")
        return fallback
    }

    /// 测速并把结果写进日志，返回适合直接显示的文本。
    static func run(urls: [String], currentHost: String?) async -> String {
        guard !urls.isEmpty else { return "无候选 CDN" }
        let results = await probeAll(urls: urls)
        let text = report(results, currentHost: currentHost, probeBytes: fullProbeBytes)
        Logger.info("\n\(text)")
        return text
    }

    private static func probeAll(urls: [String], bytes: Int, session: Session) async -> [ProbeResult] {
        var results = [ProbeResult]()
        for url in urls {
            guard !Task.isCancelled else { break }
            results.append(await probe(url: url, bytes: bytes, session: session))
        }
        return results
    }

    private static func probe(url: String, bytes: Int, session: Session) async -> ProbeResult {
        guard bytes > 0, let range = try? MediaByteRange(start: 0, end: Int64(bytes - 1)) else {
            return ProbeResult(url: url, bytes: 0, transferTime: 0, setupTime: 0, error: "无效的分段范围")
        }
        let response = await session.request(url, headers: [
            "Range": "bytes=0-\(bytes - 1)",
            "Referer": Keys.referer,
            "Accept-Encoding": "identity",
        ]).validateMediaRange(range, allowShorter: true).serializingData().response

        var setupTime: TimeInterval = 0
        var transferTime = response.metrics?.taskInterval.duration ?? 0
        if let metrics = response.metrics?.transactionMetrics.last,
           let fetchStart = metrics.fetchStartDate,
           let responseStart = metrics.responseStartDate,
           let responseEnd = metrics.responseEndDate
        {
            setupTime = responseStart.timeIntervalSince(fetchStart)
            transferTime = responseEnd.timeIntervalSince(responseStart)
        }

        switch response.result {
        case let .success(data):
            guard let header = response.response?.value(forHTTPHeaderField: "Content-Range"),
                  let parsed = MediaRangeParsing.parseContentRange(header),
                  parsed.range.length == Int64(data.count), data.count <= bytes else {
                return ProbeResult(url: url, bytes: 0, transferTime: transferTime, setupTime: setupTime, error: "无效的分段响应")
            }
            return ProbeResult(url: url, bytes: data.count,
                               transferTime: transferTime, setupTime: setupTime, error: nil)
        case let .failure(error):
            return ProbeResult(url: url, bytes: 0,
                               transferTime: transferTime, setupTime: setupTime,
                               error: error.localizedDescription)
        }
    }

    private static func report(_ results: [ProbeResult], currentHost: String?, probeBytes: Int) -> String {
        let ranked = results.sorted { ($0.mbps ?? -1) > ($1.mbps ?? -1) }
        var lines = ["CDN 实测 (\(probeBytes / 1024)KB/节点, 按实测速度排序)"]
        for (index, result) in ranked.enumerated() {
            let speed = result.mbps.map { String(format: "%.1f Mbps", $0) } ?? "失败"
            let setup = String(format: "%.0fms", result.setupTime * 1000)
            var line = "\(index + 1). \(speed)  setup \(setup)  \(result.host)"
            if result.isPCDN {
                line += "  PCDN"
            }
            if result.host == currentHost {
                line += "  <- 正在使用"
            }
            if let error = result.error {
                line += "  (\(error))"
            }
            lines.append(line)
        }
        return lines.joined(separator: "\n")
    }
}
