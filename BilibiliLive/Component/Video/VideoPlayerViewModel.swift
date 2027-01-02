//
//  VideoPlayerViewModel.swift
//  BilibiliLive
//
//  Created by yicheng on 2024/5/23.
//

import Combine
import UIKit

struct InitialPlayerInfo {
    let aid: Int
    let cid: Int
    let info: PlayerInfo
}

struct PlayerDetailData {
    let aid: Int
    let cid: Int
    let epid: Int? // 港澳台解锁需要
    let seasonId: Int? // 番剧 season_id
    let subType: Int? // 0: 普通视频 1：番剧 2：电影 3：纪录片 4：国创 5：电视剧 7：综艺

    var playerStartPos: Int?
    var detail: VideoDetail?
    var clips: [VideoPlayURLInfo.ClipInfo]?
    var playerInfo: PlayerInfo?
    var videoPlayURLInfo: VideoPlayURLInfo
    var playURLFetchedAt: Date = Date()
    var playURLFetchedUptime: TimeInterval = ProcessInfo.processInfo.systemUptime

    var isBangumi: Bool {
        return epid ?? 0 > 0 || seasonId ?? 0 > 0
    }
}

@MainActor
class VideoPlayerViewModel {
    let loadResult = PassthroughSubject<Result<[CommonPlayerPlugin], String>, Never>()
    var onExit: (() -> Void)?
    var onPlayInfoChanged: ((PlayInfo) -> Void)?
    var onShowDetail: ((PlayInfo) -> Void)?
    var onOpenUpSpace: ((Int) -> Void)?
    var sequenceProvider: VideoSequenceProvider?

    private var playInfo: PlayInfo
    private let playMode: VideoPlayerMode
    private let playContextCache: PlayContextCache?
    private let mediaWarmupManager: PlayerMediaWarmupManager?
    private let previewMuted: Bool
    private var startTimeOverride: Int?
    private let startTimeOverrideContentIdentity: String
    private var videoDetail: VideoDetail?
    private var initialPlayerInfo: InitialPlayerInfo?
    private var cancellable = Set<AnyCancellable>()
    private var loadTask: Task<Void, Never>?
    private var danmuLoadTask: Task<Void, Never>?
    private weak var activePlaylist: VideoPlayListPlugin?
    private var loadGeneration = 0

    init(playInfo: PlayInfo,
         initialPlayerInfo: InitialPlayerInfo? = nil,
         playMode: VideoPlayerMode = .regular,
         playContextCache: PlayContextCache? = nil,
         mediaWarmupManager: PlayerMediaWarmupManager? = nil,
         previewMuted: Bool = true,
         startTimeOverride: Int? = nil)
    {
        self.playInfo = playInfo
        self.initialPlayerInfo = initialPlayerInfo
        self.playMode = playMode
        self.playContextCache = playContextCache
        self.mediaWarmupManager = mediaWarmupManager
        self.previewMuted = previewMuted
        self.startTimeOverride = startTimeOverride
        startTimeOverrideContentIdentity = playInfo.contentIdentity
    }

    var currentPlayInfo: PlayInfo {
        playInfo
    }

    deinit {
        loadTask?.cancel()
        danmuLoadTask?.cancel()
    }

    func useInitialVideoDetail(_ detail: VideoDetail?) {
        guard loadTask == nil, detail?.View.aid == playInfo.aid else { return }
        videoDetail = detail
    }

    func load() {
        startLoad(for: playInfo)
    }

    func cancelLoading() {
        activePlaylist?.stopAdvancing()
        cancellable.removeAll()
        danmuLoadTask?.cancel()
        danmuLoadTask = nil
        loadTask?.cancel()
        loadTask = nil
        loadGeneration += 1
    }

    private func startLoad(for requestedPlayInfo: PlayInfo) {
        activePlaylist?.stopAdvancing()
        danmuLoadTask?.cancel()
        danmuLoadTask = nil
        loadTask?.cancel()
        loadGeneration += 1
        let generation = loadGeneration
        let task = Task { [weak self] in
            guard let self else { return }
            await performLoad(for: requestedPlayInfo, generation: generation)
        }
        loadTask = task
    }

    private func performLoad(for requestedPlayInfo: PlayInfo, generation: Int) async {
        defer {
            if loadGeneration == generation {
                loadTask = nil
            }
        }
        do {
            let (resolvedPlayInfo, data) = try await loadVideoInfo(for: requestedPlayInfo)
            guard !Task.isCancelled, loadGeneration == generation else { return }

            let danmuProvider = VideoDanmuProvider(enableDanmuFilter: Settings.enableDanmuFilter,
                                                   enableDanmuRemoveDup: Settings.enableDanmuRemoveDup)
            // Previews do not install a danmaku plugin. For other modes, install
            // an initialized provider without blocking media setup on its requests.
            if playMode != .preview {
                let startPos = data.playerStartPos ?? 0
                danmuProvider.prepareVideo(cid: data.cid, startPos: startPos)
                danmuLoadTask = Task {
                    await danmuProvider.loadInitialDanmu(startPos: startPos)
                }
            }
            guard !Task.isCancelled, loadGeneration == generation else { return }

            playInfo = resolvedPlayInfo
            videoDetail = data.detail
            BiliBiliUpnpDMR.shared.sendVideoSwitch(aid: resolvedPlayInfo.aid, cid: data.cid)
            cancellable.removeAll()
            let plugins = generatePlayerPlugin(data,
                                               playInfo: resolvedPlayInfo,
                                               danmuProvider: danmuProvider)
            guard !Task.isCancelled, loadGeneration == generation else { return }
            loadResult.send(.success(plugins))
        } catch let err {
            // A shared cache request can be evicted independently of this player.
            // Only a cancelled or superseded player may silently drop the error.
            guard !Task.isCancelled, loadGeneration == generation else { return }
            loadResult.send(.failure(err.localizedDescription))
        }
    }

    private func loadVideoInfo(for playInfo: PlayInfo) async throws -> (PlayInfo, PlayerDetailData) {
        let resolvedPlayInfo = try await PlayInfoResolver.resolve(playInfo)
        try Task.checkCancellation()
        let data = try await fetchVideoData(for: resolvedPlayInfo)
        try Task.checkCancellation()
        return (resolvedPlayInfo, data)
    }

    private func fetchVideoDetail(aid: Int, existing: VideoDetail?) async -> VideoDetail? {
        if let existing { return existing }
        return try? await WebRequest.requestDetailVideo(aid: aid)
    }

    private func fetchPlayerInfo(aid: Int, cid: Int, existing: PlayerInfo?) async -> PlayerInfo? {
        if let existing { return existing }
        return try? await WebRequest.requestPlayerInfo(aid: aid, cid: cid)
    }

    private func takeInitialPlayerInfo(for playInfo: PlayInfo) -> PlayerInfo? {
        guard let initial = initialPlayerInfo.take(), !playInfo.isBangumi,
              initial.aid == playInfo.aid, initial.cid == playInfo.cid else { return nil }
        return initial.info
    }

    private func requestVideoPlayURL(for playInfo: PlayInfo, cid: Int) async throws -> VideoPlayURLInfo {
        let options = playContextMode.requestOptions
        guard playInfo.isBangumi else {
            return try await WebRequest.requestPlayUrl(aid: playInfo.aid, cid: cid, options: options)
        }
        do {
            return try await WebRequest.requestPcgPlayUrl(aid: playInfo.aid, cid: cid, epid: playInfo.epid, options: options)
        } catch let err as RequestError {
            guard case let .statusFail(code, _) = err, code == -404 || code == -10403,
                  let data = try await fetchAreaLimitPcgVideoData(for: playInfo) else { throw err }
            return data
        }
    }

    private func refreshPlayURL(for playInfo: PlayInfo) async throws -> (VideoPlayURLInfo, Date, TimeInterval) {
        guard let cid = playInfo.cid, cid > 0 else { throw ValidationError.argumentInvalid(message: "未找到可播放的分集") }
        await mediaWarmupManager?.invalidate(for: playInfo)
        if let playContextCache {
            await playContextCache.invalidate(for: playInfo)
            try Task.checkCancellation()
            do {
                let snapshot = try await playContextCache.context(for: playInfo, mode: playContextMode, forceRefresh: true)
                return (snapshot.videoPlayURLInfo, snapshot.fetchedAt, snapshot.fetchedUptime)
            } catch let err as RequestError {
                guard playInfo.isBangumi, Settings.areaLimitUnlock,
                      case let .statusFail(code, _) = err, code == -404 || code == -10403 else { throw err }
            }
        }
        try Task.checkCancellation()
        let info = try await requestVideoPlayURL(for: playInfo, cid: cid)
        return (info, Date(), ProcessInfo.processInfo.systemUptime)
    }

    private func fetchVideoData(for playInfo: PlayInfo) async throws -> PlayerDetailData {
        guard let cid = playInfo.cid, cid > 0 else {
            throw ValidationError.argumentInvalid(message: "未找到可播放的分集")
        }
        let existingVideoDetail = videoDetail?.View.aid == playInfo.aid ? videoDetail : nil
        let initialInfo = takeInitialPlayerInfo(for: playInfo)
        if let playContextCache {
            do {
                let cached = try await playContextCache.context(for: playInfo, mode: playContextMode)
                try Task.checkCancellation()
                let resolvedDetail = existingVideoDetail ?? cached.detail
                let playerInfo = cached.playerInfo ?? (cached.cid == cid && playMode != .preview ? initialInfo : nil)

                var detail = PlayerDetailData(aid: playInfo.aid,
                                              cid: cached.cid,
                                              epid: playInfo.epid,
                                              seasonId: playInfo.seasonId,
                                              subType: playInfo.subType,
                                              detail: resolvedDetail,
                                              clips: playInfo.isBangumi ? cached.videoPlayURLInfo.clip_info_list : nil,
                                              playerInfo: playerInfo,
                                              videoPlayURLInfo: cached.videoPlayURLInfo,
                                              playURLFetchedAt: cached.fetchedAt,
                                              playURLFetchedUptime: cached.fetchedUptime)

                let lastPlayCid = playInfo.lastPlayCid ?? playerInfo?.last_play_cid ?? 0
                let playTimeInSecond = playInfo.playTimeInSecond ?? playerInfo?.playTimeInSecond ?? 0
                detail.playerStartPos = resolvedPlayerStartPos(cid: cached.cid,
                                                               duration: cached.videoPlayURLInfo.dash.duration,
                                                               lastPlayCid: lastPlayCid,
                                                               playTimeInSecond: playTimeInSecond,
                                                               playInfo: playInfo)
                return detail
            } catch let err as RequestError {
                if playInfo.isBangumi,
                   Settings.areaLimitUnlock,
                   case let .statusFail(code, _) = err,
                   code == -404 || code == -10403
                {
                    // 港澳台受限番剧走下方解锁兜底链路
                } else {
                    throw err
                }
            }
        }

        let aid = playInfo.aid
        async let detailReq = fetchVideoDetail(aid: aid, existing: existingVideoDetail)
        async let playerInfoReq = fetchPlayerInfo(aid: aid, cid: cid, existing: initialInfo)
        let playData: VideoPlayURLInfo
        do {
            playData = try await requestVideoPlayURL(for: playInfo, cid: cid)
        } catch let err {
            let fallbackInfo = await playerInfoReq
            if case let .statusFail(code, message) = err as? RequestError {
                throw "\(code) \(message)，可能需要大会员"
            } else if fallbackInfo?.is_upower_exclusive == true {
                throw "该视频为充电专属视频 \(err)"
            } else {
                throw err
            }
        }

        try Task.checkCancellation()
        let fetchedAt = Date()
        let fetchedUptime = ProcessInfo.processInfo.systemUptime
        let info = await playerInfoReq

        var detail = PlayerDetailData(aid: aid, cid: cid, epid: playInfo.epid,
                                      seasonId: playInfo.seasonId, subType: playInfo.subType,
                                      detail: await detailReq, clips: playInfo.isBangumi ? playData.clip_info_list : nil,
                                      playerInfo: info, videoPlayURLInfo: playData,
                                      playURLFetchedAt: fetchedAt, playURLFetchedUptime: fetchedUptime)
        detail.playerStartPos = resolvedPlayerStartPos(cid: cid,
                                                       duration: playData.dash.duration,
                                                       lastPlayCid: playInfo.lastPlayCid ?? info?.last_play_cid ?? 0,
                                                       playTimeInSecond: playInfo.playTimeInSecond ?? info?.playTimeInSecond ?? 0,
                                                       playInfo: playInfo)
        return detail
    }

    private func updatePlayInfo(_ newPlayInfo: PlayInfo) {
        if playInfo.sequenceKey != newPlayInfo.sequenceKey { startTimeOverride = nil }
        playInfo = newPlayInfo
        onPlayInfoChanged?(newPlayInfo)
        startLoad(for: newPlayInfo)
    }

    private func resolvedPlayerStartPos(cid: Int,
                                        duration: Int,
                                        lastPlayCid: Int,
                                        playTimeInSecond: Int,
                                        playInfo: PlayInfo) -> Int?
    {
        if let startTimeOverride, startTimeOverride >= 0, duration > startTimeOverride,
           startTimeOverrideContentIdentity == playInfo.contentIdentity,
           duration - startTimeOverride > 5
        {
            return startTimeOverride
        }
        return LocalWatchProgressStore.shared.resolvedResumeSeconds(cid: cid,
                                                                    serverCid: lastPlayCid,
                                                                    serverSeconds: playTimeInSecond,
                                                                    duration: duration)
    }

    func didStartPlayback() {
        // The preview position only applies to the first successful handoff.
        startTimeOverride = nil
    }

    func retryCurrent() {
        load()
    }

    func playNextFromSequence() async -> Bool {
        let generation = loadGeneration
        guard let next = await sequenceProvider?.moveNext(), !Task.isCancelled,
              loadGeneration == generation, sequenceProvider?.current() == next else { return false }
        updatePlayInfo(next)
        return true
    }

    func playPreviousFromSequence() async -> Bool {
        guard let previous = sequenceProvider?.movePrevious() else { return false }
        updatePlayInfo(previous)
        return true
    }

    func playTemporaryOverride(_ temporaryPlayInfo: PlayInfo) {
        guard temporaryPlayInfo.sequenceKey != currentPlayInfo.sequenceKey else { return }
        sequenceProvider.map { provider in
            MainActor.assumeIsolated {
                provider.pushTemporary(temporaryPlayInfo)
            }
        }
        updatePlayInfo(temporaryPlayInfo)
    }

    func preloadNeighborsIfNeeded() async {
        guard playMode == .feedFlow, let playContextCache, let sequenceProvider else { return }
        let current = sequenceProvider.current() ?? currentPlayInfo
        let priority = [current,
                        sequenceProvider.peekNext(),
                        sequenceProvider.peekPrevious()].compactMap { $0 }.uniqued()
        for info in priority {
            guard !Task.isCancelled else { return }
            await playContextCache.preload(playInfo: info, mode: .regular)
        }
        guard !Task.isCancelled else { return }
        await playContextCache.trim(keeping: priority)
        for info in priority {
            guard !Task.isCancelled else { return }
            await mediaWarmupManager?.preload(playInfo: info)
        }
    }

    private func generatePlayerPlugin(_ data: PlayerDetailData,
                                      playInfo: PlayInfo,
                                      danmuProvider: VideoDanmuProvider) -> [CommonPlayerPlugin]
    {
        let playplugin = BVideoPlayPlugin(playInfo: playInfo,
                                          detailData: data,
                                          reportWatchHistory: playMode != .preview,
                                          minimizeStalling: playMode != .preview,
                                          isMuted: playMode == .preview && previewMuted,
                                          mediaWarmupManager: playMode != .preview ? mediaWarmupManager : nil,
                                          preferredForwardBufferDuration: playMode == .preview ? 2.5 : 8,
                                          enableIFrameThumbnails: playMode != .preview && Settings.scrubThumbnailEnabled)
        let generation = loadGeneration
        playplugin.onRefreshPlayURL = { [weak self] in
            guard let self, self.loadGeneration == generation else { throw CancellationError() }
            let result = try await self.refreshPlayURL(for: playInfo)
            guard self.loadGeneration == generation else { throw CancellationError() }
            return result
        }
        playplugin.onLoadFailure = { [weak self] message in
            guard let self, self.loadGeneration == generation else { return }
            self.loadResult.send(.failure(message))
        }

        if playMode == .preview {
            return [playplugin]
        }

        let danmu = DanmuViewPlugin(provider: danmuProvider)
        let initialStream = BilibiliVideoResourceLoaderDelegate.primaryStream(from: data.videoPlayURLInfo, maxQuality: nil, streamIndex: nil)
        danmu.setHighResolutionMode(Self.isHighResolutionStream(initialStream))
        let upnp = BUpnpPlugin(duration: data.detail?.View.duration)
        let debug = DebugPlugin()
        debug.additionDebugInfo = { [weak playplugin] in
            playplugin?.networkDebugInfo ?? ""
        }
        let playSpeed = SpeedChangerPlugin()
        playSpeed.$currentPlaySpeed.sink { [weak danmu] speed in
            danmu?.danMuView.playingSpeed = speed.value
        }.store(in: &cancellable)

        let playlist = VideoPlayListPlugin(sequenceProvider: sequenceProvider,
                                           fallbackPlayInfo: playInfo,
                                           ownerMid: data.detail?.View.owner.mid,
                                           ownerName: data.detail?.View.owner.name)
        activePlaylist = playlist
        playlist.onPlayEnd = { [weak self] in
            guard self?.playMode == .regular, self?.loadGeneration == generation else { return }
            self?.onExit?()
        }
        playlist.onPlayNextWithInfo = {
            [weak self] info in
            guard let self, self.loadGeneration == generation else { return }
            updatePlayInfo(info)
        }
        playlist.onShowCurrentDetail = { [weak self] info in
            self?.onShowDetail?(info)
        }
        playlist.onOpenUpSpace = { [weak self] mid in
            self?.onOpenUpSpace?(mid)
        }

        // SpeedChangerPlugin creates the shared settings menu that later plugins extend.
        var plugins: [CommonPlayerPlugin] = [playSpeed, playplugin, danmu, upnp, debug, playlist]

        if !data.isBangumi, let detail = data.detail {
            let infoTabs = VideoPlayerInfoTabsPlugin(detail: detail,
                                                     currentPlayInfo: playInfo,
                                                     sequenceProvider: sequenceProvider)
            infoTabs.onSelectDiscovery = { [weak self] info in
                guard let self, self.loadGeneration == generation else { return }
                self.playTemporaryOverride(info)
            }
            infoTabs.onOpenUpSpace = { [weak self] mid in
                self?.onOpenUpSpace?(mid)
            }
            infoTabs.onOpenDetail = { [weak self] in
                self?.onShowDetail?(playInfo)
            }
            plugins.append(infoTabs)
        }

        // 添加画质选择器插件
        let qualitySelector = BVideoQualityPlugin(detailData: data) { [weak playplugin, weak danmu] qualityId, streamIndex in
            let selectedStream = streamIndex.flatMap { data.videoPlayURLInfo.dash.video.indices.contains($0) ? data.videoPlayURLInfo.dash.video[$0] : nil }
            danmu?.setHighResolutionMode(qualityId >= 120 || Self.isHighResolutionStream(selectedStream))
            Task { @MainActor in
                await playplugin?.switchQuality(to: qualityId, streamIndex: streamIndex)
            }
        }
        playplugin.onPlayURLRefreshed = { [weak self, weak qualitySelector, weak danmu] info, index in
            guard self?.loadGeneration == generation else { return }
            qualitySelector?.updatePlayURLInfo(info, activeStreamIndex: index)
            let refreshedStream = BilibiliVideoResourceLoaderDelegate.primaryStream(from: info, maxQuality: nil, streamIndex: index)
            danmu?.setHighResolutionMode(Self.isHighResolutionStream(refreshedStream))
        }
        playplugin.onCompatibilityFallback = { [weak qualitySelector, weak danmu] streamIndex in
            qualitySelector?.syncExternalStreamIndex(streamIndex)
            let fallbackStream = streamIndex.flatMap { data.videoPlayURLInfo.dash.video.indices.contains($0) ? data.videoPlayURLInfo.dash.video[$0] : nil }
            danmu?.setHighResolutionMode(Self.isHighResolutionStream(fallbackStream))
        }

        plugins.append(qualitySelector)

        if let clips = data.clips {
            let clip = BVideoClipsPlugin(clipInfos: clips)
            plugins.append(clip)
        }

        if Settings.enableSponsorBlock != .none, let bvid = data.detail?.View.bvid, let duration = data.detail?.View.duration {
            let sponsor = SponsorSkipPlugin(bvid: bvid, duration: duration)
            plugins.append(sponsor)
        }

        if Settings.danmuMask {
            if let mask = data.playerInfo?.dm_mask,
               let video = data.videoPlayURLInfo.dash.video.first,
               mask.fps > 0
            {
                let maskProvider = BMaskProvider(info: mask, videoSize: CGSize(width: video.width ?? 0, height: video.height ?? 0))
                plugins.append(MaskViewPugin(maskView: danmu.danMuView, maskProvider: maskProvider))
            } else if Settings.vnMask {
                let maskProvider = VMaskProvider()
                plugins.append(MaskViewPugin(maskView: danmu.danMuView, maskProvider: maskProvider))
            }
        }

        // 默认视频标题作主标题 up主用户名作副标题
        if let detail = data.detail {
            var title = detail.title
            var subTitle = detail.ownerName
            // 分页播放时则以分页标题作主标题 up主用户名+视频标题作副标题
            let pages = detail.View.pages ?? []
            if pages.count > 1, let index = pages.firstIndex(where: { $0.cid == playInfo.cid }) {
                let page = pages[index]
                title = page.part
                subTitle += "·\(detail.title)"
            }
            let infoPlugin = BVideoInfoPlugin(title: title,
                                              subTitle: subTitle,
                                              desp: detail.View.desc,
                                              pic: detail.pic,
                                              viewPoints: data.playerInfo?.view_points,
                                              qualityBadge: qualitySelector.currentQualityBadge)
            qualitySelector.onActiveQualityBadgeChanged = { [weak infoPlugin] badge in
                infoPlugin?.updateQualityBadge(badge)
            }
            plugins.append(infoPlugin)
            Logger.debug("updateInfoPlugin: title: \(title) subTitle: \(subTitle)")
        }

        return plugins
    }

    private static func isHighResolutionStream(_ stream: VideoPlayURLInfo.DashInfo.DashMediaInfo?) -> Bool {
        guard let stream else { return false }
        return stream.id >= 120 || (stream.width ?? 0) >= 3000 || (stream.height ?? 0) >= 1600
    }

    private var playContextMode: PlayContextMode {
        switch playMode {
        case .preview:
            return .preview
        case .regular, .feedFlow:
            return .regular
        }
    }
}

// 港澳台解锁
extension VideoPlayerViewModel {
    private func fetchAreaLimitPcgVideoData(for playInfo: PlayInfo) async throws -> VideoPlayURLInfo? {
        guard Settings.areaLimitUnlock else { return nil }
        guard let epid = playInfo.epid, epid > 0, let cid = playInfo.cid, cid > 0 else { return nil }

        let season = try await WebRequest.requestBangumiSeasonView(epid: epid)
        let checkTitle = season.title.contains("僅") ? season.title : season.series_title
        let checkAreaList = parseAreaByTitle(title: checkTitle)
        guard !checkAreaList.isEmpty else { return nil }

        let playData = try await requestAreaLimitPcgPlayUrl(epid: epid, cid: cid, areaList: checkAreaList)
        return playData
    }

    private func requestAreaLimitPcgPlayUrl(epid: Int, cid: Int, areaList: [String]) async throws -> VideoPlayURLInfo? {
        for area in areaList {
            try Task.checkCancellation()
            do {
                return try await WebRequest.requestAreaLimitPcgPlayUrl(epid: epid,
                                                                       cid: cid,
                                                                       area: area,
                                                                       options: playContextMode.requestOptions)
            } catch let err {
                if area == areaList.last {
                    throw err
                }
            }
        }
        return nil
    }

    private func parseAreaByTitle(title: String) -> [String] {
        if title.isMatch(pattern: "[仅|僅].*[东南亚|其他]") {
            // TODO: 未支持
            return []
        }

        var areas: [String] = []
        if title.isMatch(pattern: "僅.*台") {
            areas.append("tw")
        }
        if title.isMatch(pattern: "僅.*港") {
            areas.append("hk")
        }

        if areas.isEmpty {
            // 标题没有地区限制信息，返回尝试检测的区域
            return ["tw", "hk"]
        } else {
            return areas
        }
    }
}
