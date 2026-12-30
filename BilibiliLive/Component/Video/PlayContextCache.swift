//
//  PlayContextCache.swift
//  BilibiliLive
//
//  Created by OpenAI on 2026/4/4.
//

import Foundation

struct PlayContextKey: Hashable {
    let aid: Int
    let cid: Int
    let epid: Int
    let seasonId: Int
}

struct PlayContextSnapshot {
    let cid: Int
    var playerInfo: PlayerInfo?
    let videoPlayURLInfo: VideoPlayURLInfo
    var detail: VideoDetail?
    let fetchedAt: Date
    let fetchedUptime: TimeInterval

    init(cid: Int, playerInfo: PlayerInfo?, videoPlayURLInfo: VideoPlayURLInfo, detail: VideoDetail?,
         fetchedAt: Date = Date(), fetchedUptime: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        self.cid = cid
        self.playerInfo = playerInfo
        self.videoPlayURLInfo = videoPlayURLInfo
        self.detail = detail
        self.fetchedAt = fetchedAt
        self.fetchedUptime = fetchedUptime
    }

    func isPlayURLStale(leeway: TimeInterval = 300) -> Bool {
        videoPlayURLInfo.isPlayURLStale(fetchedAt: fetchedAt, fetchedUptime: fetchedUptime, leeway: leeway)
    }
}

enum PlayContextMode: String, Hashable {
    case preview
    case regular

    var includeDetail: Bool {
        switch self {
        case .preview:
            return false
        case .regular:
            return true
        }
    }

    var requestOptions: PlayURLRequestOptions {
        switch self {
        case .preview:
            return .featuredPreview
        case .regular:
            return .regular
        }
    }
}

private struct PlayContextEntryKey: Hashable {
    let contextKey: PlayContextKey
    let mode: PlayContextMode
}

actor PlayContextCache {
    private struct InFlightEntry {
        let token: UUID
        let task: Task<PlayContextSnapshot, Error>
    }

    private let maxEntries = 12
    private let recentEntriesToKeep = 4
    private var entries = [PlayContextEntryKey: PlayContextSnapshot]()
    private var inFlightTasks = [PlayContextEntryKey: InFlightEntry]()
    private var accessOrder = [PlayContextEntryKey]()
    private var suppliedInfo: InitialPlayerInfo?

    // The detail screen may already have fetched resume/subtitle metadata
    // even if the parallel warmup request failed.
    func supplyInitialPlayerInfo(_ initial: InitialPlayerInfo) {
        suppliedInfo = initial
    }

    private func fallbackInfo(for key: PlayContextEntryKey) -> PlayerInfo? {
        guard key.mode == .regular, key.contextKey.epid == 0, key.contextKey.seasonId == 0,
              let initial = suppliedInfo, initial.aid == key.contextKey.aid,
              initial.cid == key.contextKey.cid else { return nil }
        return initial.info
    }

    func preload(playInfo: PlayInfo, mode: PlayContextMode) async {
        _ = try? await context(for: playInfo, mode: mode)
    }

    private func fetchPlayerInfoIfNeeded(mode: PlayContextMode, aid: Int, cid: Int) async -> PlayerInfo? {
        guard mode != .preview else { return nil }
        return try? await WebRequest.requestPlayerInfo(aid: aid, cid: cid)
    }

    private func evict(_ key: PlayContextEntryKey) {
        entries[key] = nil
        accessOrder.removeAll { $0 == key }
        inFlightTasks.removeValue(forKey: key)?.task.cancel()
    }

    func invalidate(for playInfo: PlayInfo) {
        for key in Set(entries.keys).union(inFlightTasks.keys) {
            let context = key.contextKey
            let matchesEpisode = (playInfo.epid ?? 0) > 0 && context.epid == playInfo.epid
            let matchesAid = context.aid == playInfo.aid
            if let cid = playInfo.cid, cid > 0 {
                if matchesAid && context.cid == cid { evict(key) }
            } else if matchesAid || matchesEpisode {
                evict(key)
            }
        }
    }

    func context(for playInfo: PlayInfo, mode: PlayContextMode, forceRefresh: Bool = false) async throws -> PlayContextSnapshot {
        let resolvedPlayInfo = try await PlayInfoResolver.resolve(playInfo)
        let entryKey = PlayContextEntryKey(contextKey: resolvedPlayInfo.contextKey, mode: mode)

        try Task.checkCancellation()
        if forceRefresh || entries[entryKey]?.isPlayURLStale() == true {
            evict(entryKey)
        }
        if var cached = entries[entryKey] {
            touch(entryKey)
            if mode == .regular, cached.playerInfo == nil {
                cached.playerInfo = fallbackInfo(for: entryKey)
                if cached.playerInfo == nil {
                    cached.playerInfo = await fetchPlayerInfoIfNeeded(mode: mode, aid: resolvedPlayInfo.aid, cid: cached.cid)
                }
                cached.playerInfo = cached.playerInfo ?? entries[entryKey]?.playerInfo ?? fallbackInfo(for: entryKey)
                entries[entryKey]?.playerInfo = cached.playerInfo
            }
            if mode.includeDetail, cached.detail == nil {
                cached.detail = try? await WebRequest.requestDetailVideo(aid: resolvedPlayInfo.aid)
                entries[entryKey]?.detail = cached.detail
            }
            return cached
        }

        if let entry = inFlightTasks[entryKey] {
            var snapshot = try await entry.task.value
            snapshot.playerInfo = snapshot.playerInfo ?? fallbackInfo(for: entryKey)
            touch(entryKey)
            if mode.includeDetail, snapshot.detail == nil {
                snapshot.detail = try? await WebRequest.requestDetailVideo(aid: resolvedPlayInfo.aid)
                entries[entryKey]?.detail = snapshot.detail
            }
            return snapshot
        }

        let token = UUID()
        let task = Task<PlayContextSnapshot, Error> {
            try Task.checkCancellation()
            let cid = resolvedPlayInfo.cid ?? 0
            async let detailReq = mode.includeDetail ? (try? WebRequest.requestDetailVideo(aid: resolvedPlayInfo.aid)) : nil
            async let playerInfoReq = self.fetchPlayerInfoIfNeeded(mode: mode, aid: resolvedPlayInfo.aid, cid: cid)

            let playURLInfo: VideoPlayURLInfo
            if resolvedPlayInfo.isBangumi {
                playURLInfo = try await WebRequest.requestPcgPlayUrl(aid: resolvedPlayInfo.aid,
                                                                     cid: cid,
                                                                     epid: resolvedPlayInfo.epid,
                                                                     options: mode.requestOptions)
            } else {
                playURLInfo = try await WebRequest.requestPlayUrl(aid: resolvedPlayInfo.aid,
                                                                  cid: cid,
                                                                  options: mode.requestOptions)
            }
            try Task.checkCancellation()
            let fetchedAt = Date()
            let fetchedUptime = ProcessInfo.processInfo.systemUptime
            let playerInfo = await playerInfoReq
            let detail = await detailReq
            try Task.checkCancellation()

            return PlayContextSnapshot(cid: cid,
                                       playerInfo: playerInfo,
                                       videoPlayURLInfo: playURLInfo,
                                       detail: detail,
                                       fetchedAt: fetchedAt,
                                       fetchedUptime: fetchedUptime)
        }

        let entry = InFlightEntry(token: token, task: task)
        inFlightTasks[entryKey] = entry
        return try await resolve(entry, for: entryKey)
    }

    func trim(keeping playInfos: [PlayInfo]) {
        let baseKeysToKeep = Set(playInfos.compactMap { info -> PlayContextKey? in
            guard let cid = info.cid, cid > 0 else { return nil }
            return PlayContextKey(aid: info.aid,
                                  cid: cid,
                                  epid: info.epid ?? 0,
                                  seasonId: info.seasonId ?? 0)
        })
        let recentKeys = Array(accessOrder.reversed().prefix(recentEntriesToKeep))
        let entryKeysToKeep = Set((Array(entries.keys) + Array(inFlightTasks.keys)).filter {
            baseKeysToKeep.contains($0.contextKey)
        } + recentKeys)
        for key in inFlightTasks.keys.filter({ !entryKeysToKeep.contains($0) }) {
            inFlightTasks[key]?.task.cancel()
            inFlightTasks[key] = nil
        }
        entries = entries.filter { entryKeysToKeep.contains($0.key) }
        accessOrder.removeAll { !entryKeysToKeep.contains($0) }
    }

    private func resolve(_ entry: InFlightEntry, for key: PlayContextEntryKey) async throws -> PlayContextSnapshot {
        do {
            var snapshot = try await entry.task.value
            guard inFlightTasks[key]?.token == entry.token else {
                throw CancellationError()
            }
            inFlightTasks[key] = nil
            snapshot.playerInfo = snapshot.playerInfo ?? fallbackInfo(for: key)
            entries[key] = snapshot
            touch(key)
            trimToMaxEntryCount()
            return snapshot
        } catch {
            if inFlightTasks[key]?.token == entry.token {
                inFlightTasks[key] = nil
            }
            throw error
        }
    }

    private func touch(_ key: PlayContextEntryKey) {
        accessOrder.removeAll { $0 == key }
        accessOrder.append(key)
    }

    private func trimToMaxEntryCount() {
        guard entries.count > maxEntries else { return }
        var removableKeys = accessOrder
        while entries.count > maxEntries, let key = removableKeys.first {
            removableKeys.removeFirst()
            accessOrder.removeAll { $0 == key }
            entries[key] = nil
        }
    }
}
