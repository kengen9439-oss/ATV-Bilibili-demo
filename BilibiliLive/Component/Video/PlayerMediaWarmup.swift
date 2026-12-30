//
//  PlayerMediaWarmup.swift
//  BilibiliLive
//
//  Created by OpenAI on 2026/4/4.
//

import AVFoundation
import Foundation

final class PreparedPlayerMedia: @unchecked Sendable {
    let asset: AVURLAsset
    let delegate: BilibiliVideoResourceLoaderDelegate

    let fetchedAt: Date
    let fetchedUptime: TimeInterval
    let urlTTL: TimeInterval

    var isExpired: Bool {
        let elapsed = max(0, Date().timeIntervalSince(fetchedAt), ProcessInfo.processInfo.systemUptime - fetchedUptime)
        return elapsed >= max(60, urlTTL - 300)
    }

    init(asset: AVURLAsset, delegate: BilibiliVideoResourceLoaderDelegate,
         fetchedAt: Date, fetchedUptime: TimeInterval, urlTTL: TimeInterval) {
        self.fetchedAt = fetchedAt
        self.fetchedUptime = fetchedUptime
        self.urlTTL = urlTTL
        self.asset = asset
        self.delegate = delegate
    }

    var hasPenalizedHost: Bool {
        guard let host = delegate.currentSegmentHost?.lowercased() else { return false }
        let candidates = delegate.cdnCandidates
        guard candidates.count > 1 else { return false }
        let healthy = SidxDownloader.orderedURLs(candidates, excludePenalized: true)
        return !healthy.isEmpty && !healthy.contains { URLComponents(string: $0)?.host?.lowercased() == host }
    }
}

enum PlayerMediaFactory {
    static func prepare(aid: Int,
                        urlInfo: VideoPlayURLInfo,
                        playerInfo: PlayerInfo?,
                        fetchedAt: Date = Date(),
                        fetchedUptime: TimeInterval = ProcessInfo.processInfo.systemUptime,
                        maxQuality: Int? = nil,
                        streamIndex: Int? = nil,
                        preferredHost: String? = nil,
                        transportMode: MediaTransportMode = .direct,
                        epid: Int? = nil,
                        forceStandardAudio: Bool = false,
                        enableIFrameThumbnails: Bool = Settings.scrubThumbnailEnabled,
                        hdrStrategy: HDRPlaybackStrategy = .patchedHvc1) async throws -> PreparedPlayerMedia
    {
        try Task.checkCancellation()
        guard let playURL = URL(string: BilibiliVideoResourceLoaderDelegate.URLs.play) else {
            throw URLError(.badURL)
        }
        let headers: [String: String] = [
            "User-Agent": Keys.userAgent,
            "Referer": Keys.referer(for: aid, epid: epid),
        ]
        let asset = AVURLAsset(url: playURL, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
        let delegate = BilibiliVideoResourceLoaderDelegate()
        delegate.setBilibili(info: urlInfo,
                             subtitles: playerInfo?.subtitle?.subtitles ?? [],
                             aid: aid,
                             maxQuality: maxQuality,
                             streamIndex: streamIndex,
                             preferredHost: preferredHost,
                             transportMode: transportMode,
                             epid: epid,
                             forceStandardAudio: forceStandardAudio,
                             enableIFrameThumbnails: enableIFrameThumbnails,
                             hdrStrategy: hdrStrategy)
        do {
            try await loadAsset(asset, delegate: delegate, aid: aid, hdrStrategy: hdrStrategy)
        } catch {
            try Task.checkCancellation()
            if delegate.didEncounterForbiddenError {
                throw NSError(domain: NSURLErrorDomain, code: NSURLErrorNoPermissionsToReadFile,
                              userInfo: [NSLocalizedDescriptionKey: "SIDX HTTP 403", NSUnderlyingErrorKey: error])
            }
            throw error
        }
        return PreparedPlayerMedia(asset: asset, delegate: delegate, fetchedAt: fetchedAt,
                                   fetchedUptime: fetchedUptime, urlTTL: urlInfo.effectiveURLTTL(fetchedAt: fetchedAt))
    }

    private static func loadAsset(_ asset: AVURLAsset, delegate: BilibiliVideoResourceLoaderDelegate,
                                  aid: Int, hdrStrategy: HDRPlaybackStrategy) async throws {
        if delegate.isHDR && hdrStrategy == .patchedHvc1 {
            try Task.checkCancellation()
            try await withTaskCancellationHandler {
                async let initTask: Void = delegate.prepareHDRInitSegmentsIfNeeded()
                async let prewarmTask: Void = delegate.prewarmPrimaryVideoIndex()
                await initTask
                try Task.checkCancellation()
                asset.resourceLoader.setDelegate(delegate, queue: DispatchQueue(label: "loader.\(aid).\(UUID().uuidString)"))
                let playable = try await asset.load(.isPlayable)
                try Task.checkCancellation()
                guard playable else {
                    delegate.cancelPendingIndexLoads()
                    throw "加载资源失败"
                }
                await prewarmTask
                try Task.checkCancellation()
            } onCancel: {
                asset.cancelLoading()
                delegate.cancelPendingIndexLoads()
            }
        } else {
            asset.resourceLoader.setDelegate(delegate, queue: DispatchQueue(label: "loader.\(aid).\(UUID().uuidString)"))
            try Task.checkCancellation()
            try await withTaskCancellationHandler {
                async let playableTask = asset.load(.isPlayable)
                async let prewarmTask: Void = delegate.prewarmPrimaryVideoIndex()
                let playable = try await playableTask
                try Task.checkCancellation()
                guard playable else {
                    delegate.cancelPendingIndexLoads()
                    throw "加载资源失败"
                }
                await prewarmTask
                try Task.checkCancellation()
            } onCancel: {
                asset.cancelLoading()
                delegate.cancelPendingIndexLoads()
            }
        }
    }
}

actor PlayerMediaWarmupManager {
    private struct InFlightEntry {
        let token: UUID
        let task: Task<PreparedPlayerMedia, Error>
        var waiters = Set<UUID>()
    }

    private let maxPreparedEntries = 4
    private let playContextCache: PlayContextCache
    private var prepared = [String: PreparedPlayerMedia]()
    private var inFlight = [String: InFlightEntry]()
    private var accessOrder = [String]()
    private var cancellationGeneration = 0

    init(playContextCache: PlayContextCache) {
        self.playContextCache = playContextCache
    }

    func preload(playInfo: PlayInfo) async {
        _ = try? await preparedMedia(for: playInfo)
    }

    func preparedMedia(for playInfo: PlayInfo) async throws -> PreparedPlayerMedia {
        let generation = cancellationGeneration
        let resolvedPlayInfo = try await PlayInfoResolver.resolve(playInfo)
        try Task.checkCancellation()
        guard cancellationGeneration == generation else { throw CancellationError() }
        // 传输模式与播放偏好纳入缓存身份：切换画质/编码/加速后不复用过期预热资产。
        let transportSnapshot: MediaTransportMode = Settings.multiCDNEnabled ? .accelerated : .direct
        let settingsKey = "q\(Settings.mediaQuality.qn)_avc\(Settings.preferAvc ? 1 : 0)_lock\(Settings.lockInitialStream ? 1 : 0)_la\(Settings.losslessAudio ? 1 : 0)_cdn\(Settings.autoCDNProbeEnabled ? 1 : 0)_thumb\(Settings.scrubThumbnailEnabled ? 1 : 0)"
        let key = resolvedPlayInfo.sequenceKey + "#" + transportCacheKey(for: transportSnapshot) + "#" + settingsKey
        if let cached = prepared[key] {
            if !cached.isExpired && !cached.hasPenalizedHost {
                touch(key)
                return cached
            }
            prepared[key] = nil
            accessOrder.removeAll { $0 == key }
        }
        if let entry = inFlight[key] {
            return try await resolve(entry, for: key)
        }

        let token = UUID()
        let task = Task<PreparedPlayerMedia, Error> { [playContextCache] in
            try Task.checkCancellation()
            let snapshot = try await playContextCache.context(for: resolvedPlayInfo, mode: .regular)
            try Task.checkCancellation()
            var resolvedHost: String?
            if transportSnapshot == .direct, Settings.autoCDNProbeEnabled {
                let candidates = BilibiliVideoResourceLoaderDelegate.primaryCDNCandidates(from: snapshot.videoPlayURLInfo)
                if let best = await CDNDiagnostics.pickFastestHost(urls: candidates) {
                    resolvedHost = best
                    Logger.info("[cdn] 预热选用 host: \(best)")
                }
            }
            return try await PlayerMediaFactory.prepare(
                aid: resolvedPlayInfo.aid,
                urlInfo: snapshot.videoPlayURLInfo,
                playerInfo: snapshot.playerInfo,
                fetchedAt: snapshot.fetchedAt,
                fetchedUptime: snapshot.fetchedUptime,
                preferredHost: resolvedHost,
                transportMode: transportSnapshot,
                epid: resolvedPlayInfo.epid
            )
        }

        let entry = InFlightEntry(token: token, task: task)
        inFlight[key] = entry
        return try await resolve(entry, for: key)
    }

    private func resolve(_ entry: InFlightEntry, for key: String) async throws -> PreparedPlayerMedia {
        // A focus change can cancel a speculative preload while a fullscreen
        // player is joining the same request. Only cancel the last waiter.
        let waiter = UUID()
        inFlight[key]?.waiters.insert(waiter)
        do {
            let media = try await withTaskCancellationHandler {
                try await entry.task.value
            } onCancel: {
                Task { await self.cancelWaiter(waiter, for: key, token: entry.token) }
            }
            try Task.checkCancellation()
            if let cached = prepared[key], cached === media {
                touch(key)
                return cached
            }
            guard inFlight[key]?.token == entry.token else {
                throw CancellationError()
            }
            inFlight[key] = nil
            prepared[key] = media
            touch(key)
            trimToCapacity()
            return media
        } catch {
            if Task.isCancelled {
                cancelWaiter(waiter, for: key, token: entry.token)
            } else if inFlight[key]?.token == entry.token {
                inFlight[key] = nil
            }
            throw error
        }
    }

    private func cancelWaiter(_ waiter: UUID, for key: String, token: UUID) {
        guard inFlight[key]?.token == token,
              inFlight[key]?.waiters.remove(waiter) != nil else { return }
        if inFlight[key]?.waiters.isEmpty == true {
            inFlight[key]?.task.cancel()
            inFlight[key] = nil
        }
    }

    func invalidate(for playInfo: PlayInfo) {
        var prefixes = [playInfo.sequenceKey + "#"]
        if let cid = playInfo.cid, cid > 0 {
            prefixes += ["\(playInfo.aid)-\(cid)-", "\(playInfo.aid)_\(cid)_"]
        }
        for key in Set(prepared.keys).union(inFlight.keys) where prefixes.contains(where: { key.hasPrefix($0) }) {
            prepared[key] = nil
            accessOrder.removeAll { $0 == key }
            inFlight.removeValue(forKey: key)?.task.cancel()
        }
    }

    func cancelAll() {
        cancellationGeneration += 1
        inFlight.values.forEach { $0.task.cancel() }
        inFlight.removeAll()
        prepared.removeAll()
        accessOrder.removeAll()
    }

    private func touch(_ key: String) {
        accessOrder.removeAll { $0 == key }
        accessOrder.append(key)
    }

    private func transportCacheKey(for mode: MediaTransportMode) -> String {
        switch mode {
        case .direct: return "direct"
        case .proxy: return "proxy"
        case .accelerated: return "accel"
        }
    }

    private func trimToCapacity() {
        while prepared.count > maxPreparedEntries, let key = accessOrder.first {
            accessOrder.removeFirst()
            prepared[key] = nil
        }
    }
}
