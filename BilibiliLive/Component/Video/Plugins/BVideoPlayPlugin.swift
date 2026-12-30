//
//  BVideoPlayPlugin.swift
//  BilibiliLive
//
//  Created by yicheng on 2024/5/24.
//

import AVKit
import CoreMedia
import SnapKit
import UIKit

class BVideoPlayPlugin: NSObject, CommonPlayerPlugin {
    var onLoadFailure: ((String) -> Void)?
    var onCompatibilityFallback: ((Int?) -> Void)?

    private weak var playerVC: AVPlayerViewController?
    private weak var containerView: UIView?
    private var playerDelegate: BilibiliVideoResourceLoaderDelegate?
    private var startupWatchdogTask: Task<Void, Never>?
    private var hasStartedCurrentLoad = false
    private var installedGeneration: Int?
    private var initialSeekFallback: DispatchWorkItem?
    private var startupPosition: Double = 0
    var isReplacingPlayer: Bool { installedGeneration != loadGeneration }
    var isStartingPlayback: Bool { !hasStartedCurrentLoad || isReplacingPlayer }
    private var fallbackToastView: UIVisualEffectView?
    private var fallbackToastHideWorkItem: DispatchWorkItem?
    private let playInfo: PlayInfo
    private var playData: PlayerDetailData
    var onRefreshPlayURL: (@MainActor () async throws -> (VideoPlayURLInfo, Date, TimeInterval))?
    var onPlayURLRefreshed: ((VideoPlayURLInfo, Int?) -> Void)?
    private var urlRefreshTimestamps = [TimeInterval]()
    private var urlRefreshTask: Task<Void, Never>?
    private var isRefreshingPlayURL = false
    private var errorLogObserver: NSObjectProtocol?
    private var checkedErrorCount = 0
    private var keepPausedAfterRefresh = false
    private var preciseResume = false
    private var lastPlaybackPosition: Double?
    private let reportWatchHistory: Bool
    private let minimizeStalling: Bool
    private let isMuted: Bool
    private let mediaWarmupManager: PlayerMediaWarmupManager?
    private let preferredForwardBufferDuration: TimeInterval
    private let enableIFrameThumbnails: Bool
    private var currentQualityId: Int?
    /// 首次起播若有历史续播位置，先门控 autoPlayWhenReady，待 seek 完成后再正式开播，避免白下/闪播 0:00 片头
    private var pendingInitialSeekPos: Double?
    private enum RecoveryStage {
        case initial
        case hdrRawCompat
        case cdnRetry
        case compatibilityFallback
    }

    private var recoveryStage: RecoveryStage = .initial
    private var triedCDNHosts = Set<String>()
    private var cdnRetryAttempts = 0
    private let maxCDNRetryAttempts = 4
    private var didRefreshURLForSlowCDN = false
    private var hdrRecoveryNotes = [String]()
    private var didManuallyApplyDisplayCriteria = false
    private var installedDisplayCriteria: AVDisplayCriteria?
    private var displayMatchDebugStatus = ""
    private var isShowingTransientToast = false
    // 记录最近一次实际用于加载的 maxQuality/streamIndex，host 切换时原样复用，
    // 不去动用户当前的画质模式（自动多档 fallback 还是手动锁定某一档）
    private var lastMaxQuality: Int?
    private var lastStreamIndex: Int?
    private var preparingCandidates: [String]?
    private var preparingHost: String?

    private var networkLogTimer: Timer?
    private var lastStalls = 0
    private var lastDroppedFrames = 0
    private var lastPersistedSecond = -1
    private var lastReportedSecond = -1
    private var cdnProbeReport = ""
    private var isProbingCDN = false
    /// 当前会话实际传输模式（创建播放资源时快照；设置只影响新建会话）。
    private var transportMode: MediaTransportMode = .direct
    /// 加速不可恢复时的播放器级直连恢复次数（有界，避免无限重试）。
    private var acceleratedRecoveryAttempts = 0
    private let maxAcceleratedRecoveries = 1
    /// 单调时钟记录的连续等待起点（systemUptime 秒）。nil 表示当前不在等待。
    /// 日志周期 5s 且需两次不健康采样才计数一次，周期计数实际对应约 120s；
    /// 以单调时长为准，60s 到即回退，不依赖双层计数。
    private var acceleratedWaitingSince: TimeInterval?

    /// 加速等待看门狗：isWaiting 为真且非用户暂停时累计单调时长，
    /// 满 60s 触发一次有界直连恢复；任何进展（或用户暂停）即清零。
    /// 由 checkStallHealth 与无 access log 的起播阶段共同驱动。
    private func noteAcceleratedWaiting(isWaiting: Bool) {
        guard transportMode == .accelerated else {
            acceleratedWaitingSince = nil
            return
        }
        guard isWaiting, !isUserPaused else {
            acceleratedWaitingSince = nil
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        if let since = acceleratedWaitingSince {
            if now - since >= 60 {
                acceleratedWaitingSince = nil
                Logger.info("[cdn] 加速模式持续等待超 60s，尝试直连恢复")
                Task { @MainActor [weak self] in
                    await self?.recoverAcceleratedToDirect()
                }
            }
        } else {
            acceleratedWaitingSince = now
        }
    }

    // 运行时 CDN 健康检测：只在真实卡顿时换 host，不用 observed/indicated 比特率比
    // （indicated 常是峰值 BANDWIDTH，播放流畅时 observed 低于它完全正常）
    private var stallUnhealthyStreak = 0
    private var isEvaluatingHostSwitch = false
    private var lastHostSwitchAt: Date?
    /// 连续几次处于卡顿/等待缓冲才触发，避免单次抖动
    private let stallTriggerCount = 2
    /// 换完 host 后的冷静期，避免连续误触发
    private let hostSwitchCooldown: TimeInterval = 30
    private let networkLogInterval: TimeInterval = 5
    private var loadTask: Task<Void, Never>?
    private var loadGeneration = 0

    init(playInfo: PlayInfo,
         detailData: PlayerDetailData,
         reportWatchHistory: Bool = true,
         minimizeStalling: Bool = true,
         isMuted: Bool = false,
         mediaWarmupManager: PlayerMediaWarmupManager? = nil,
         preferredForwardBufferDuration: TimeInterval = 8,
         enableIFrameThumbnails: Bool = true)
    {
        self.playInfo = playInfo
        playData = detailData
        self.reportWatchHistory = reportWatchHistory
        self.minimizeStalling = minimizeStalling
        self.isMuted = isMuted
        self.mediaWarmupManager = mediaWarmupManager
        self.preferredForwardBufferDuration = preferredForwardBufferDuration
        self.enableIFrameThumbnails = enableIFrameThumbnails
        currentQualityId = playData.videoPlayURLInfo.quality
        if let startPos = detailData.playerStartPos, startPos > 0 {
            pendingInitialSeekPos = Double(startPos)
        }
    }

    deinit {
        cancelURLRefresh()
        initialSeekFallback?.cancel()
        networkLogTimer?.invalidate()
        startupWatchdogTask?.cancel()
        fallbackToastHideWorkItem?.cancel()
    }

    func addViewToPlayerOverlay(container: UIView) {
        containerView = container
    }

    private func showFallbackToast(_ text: String, duration: TimeInterval = 3.2, isTransient: Bool = false) {
        guard let containerView else { return }
        if fallbackToastView == nil {
            let glass = BLTheme.makeGlassView(cornerRadius: 18,
                                              tint: BLTheme.glassTintHUD,
                                              borderColor: BLTheme.accentColor.withAlphaComponent(0.65),
                                              forceDark: true)
            glass.isUserInteractionEnabled = false
            glass.alpha = 0
            let label = UILabel()
            label.font = .systemFont(ofSize: 25, weight: .semibold)
            label.textColor = .white
            label.textAlignment = .center
            label.numberOfLines = 2
            label.tag = 9001
            glass.contentView.addSubview(label)
            label.snp.makeConstraints { make in
                make.edges.equalToSuperview().inset(UIEdgeInsets(top: 14, left: 28, bottom: 14, right: 28))
            }
            containerView.addSubview(glass)
            glass.snp.makeConstraints { make in
                make.centerX.equalToSuperview()
                make.top.equalToSuperview().offset(48)
                make.left.greaterThanOrEqualToSuperview().offset(80)
                make.right.lessThanOrEqualToSuperview().offset(-80)
            }
            fallbackToastView = glass
        }

        fallbackToastHideWorkItem?.cancel()
        isShowingTransientToast = isTransient
        fallbackToastView?.layer.borderColor = BLTheme.accentColor.withAlphaComponent(0.65).cgColor
        (fallbackToastView?.contentView.viewWithTag(9001) as? UILabel)?.text = text
        fallbackToastView?.isHidden = false
        UIView.animate(withDuration: 0.18) {
            self.fallbackToastView?.alpha = 1
        }

        let workItem = DispatchWorkItem { [weak self] in
            self?.hideFallbackToast()
        }
        fallbackToastHideWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: workItem)
    }

    private func hideFallbackToast(animated: Bool = true) {
        fallbackToastHideWorkItem?.cancel()
        fallbackToastHideWorkItem = nil
        isShowingTransientToast = false
        guard let toast = fallbackToastView else { return }
        fallbackToastView = nil
        if animated {
            UIView.animate(withDuration: 0.2, animations: {
                toast.alpha = 0
            }, completion: { _ in
                toast.removeFromSuperview()
            })
        } else {
            toast.removeFromSuperview()
        }
    }

    private var primaryStream: VideoPlayURLInfo.DashInfo.DashMediaInfo? {
        BilibiliVideoResourceLoaderDelegate.primaryStream(from: playData.videoPlayURLInfo,
                                                          maxQuality: lastMaxQuality,
                                                          streamIndex: lastStreamIndex)
    }

    private var startupIsHDR: Bool {
        if let playerDelegate { return playerDelegate.isHDR }
        guard let id = primaryStream?.id else { return false }
        return id == 125 || id == MediaQualityEnum.quality_hdr_dolby.qn
    }

    private func hasStartupProgress(_ player: AVPlayer) -> Bool {
        // A resume seek to (say) 12:34 is not 754 seconds of playback.
        let elapsed = player.currentTime().seconds - startupPosition
        return hasStartedCurrentLoad || player.timeControlStatus == .playing ||
            (initialSeekFallback == nil && elapsed.isFinite && elapsed > 0.2)
    }

    private func startStartupWatchdog(generation: Int, preparing: Bool = false, preparingHDR: Bool? = nil) {
        startupWatchdogTask?.cancel()
        guard reportWatchHistory else { return }
        let timeout: UInt64 = (preparingHDR ?? startupIsHDR) ? 10_000_000_000 : 6_000_000_000
        startupWatchdogTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: timeout)
            guard let self, !Task.isCancelled, self.loadGeneration == generation,
                  self.playerVC != nil else { return }
            if preparing {
                // Asset loading and SIDX warmup can block before an AVPlayer exists.
                self.queueRecovery(reason: "准备播放资源超时", shortCode: "超时", isTimeout: true)
                return
            }
            guard let player = self.playerVC?.player, !self.hasStartupProgress(player) else { return }
            if let item = player.currentItem,
               item.status == .readyToPlay,
               player.timeControlStatus == .waitingToPlayAtSpecifiedRate {
                var lastBuffered = self.bufferedSeconds(of: item)
                if lastBuffered >= 0.5 {
                    for _ in 0..<2 {
                        try? await Task.sleep(nanoseconds: 3_500_000_000)
                        guard !Task.isCancelled, self.loadGeneration == generation,
                              self.playerVC?.player === player, !self.hasStartupProgress(player) else { return }
                        let nowBuffered = self.bufferedSeconds(of: item)
                        if nowBuffered < lastBuffered + 0.8 { break }
                        lastBuffered = nowBuffered
                    }
                }
            }
            let statusVal = player.currentItem?.status.rawValue ?? -1
            let buffered = player.currentItem.map { self.bufferedSeconds(of: $0) } ?? 0
            let waiting = player.reasonForWaitingToPlay?.rawValue ?? "-"
            let reason = "status=\(statusVal) buf=\(String(format: "%.1fs", buffered)) wait=\(waiting)"
            Logger.warn("[player] 起播超时未出画面: \(reason)")
            self.queueRecovery(reason: "起播超时 \(reason)", shortCode: "超时", isTimeout: true)
        }
    }

    /// 供 DebugPlugin 浮层显示的网络诊断信息
    var networkDebugInfo: String {
        var lines = [String]()
        if let summary = playerDelegate?.primaryVideoCodecSummary, !summary.isEmpty {
            lines.append("stream: \(summary)")
        }
        if let hdrInit = playerDelegate?.hdrInitDiagnostic, !hdrInit.isEmpty {
            lines.append("hdr init: \(hdrInit)")
        }
        if !hdrRecoveryNotes.isEmpty {
            lines.append("hdr notes: \(hdrRecoveryNotes.joined(separator: " | "))")
        }
        if !displayMatchDebugStatus.isEmpty {
            lines.append("display: \(displayMatchDebugStatus)")
        }
        if let mode = playerDelegate?.effectiveTransportMode, mode != .direct {
            lines.append("transport: \(mode == .accelerated ? "accel" : "proxy")")
        }
        if let host = playerDelegate?.currentSegmentHost {
            lines.append("segment host: \(host)")
        }
        if let accel = playerDelegate?.accelerationDebugInfo, !accel.isEmpty {
            lines.append(accel)
        }
        if !cdnProbeReport.isEmpty {
            lines.append(cdnProbeReport)
        }
        return lines.joined(separator: "\n")
    }

    private func canAttemptPlayURLRefresh() -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        urlRefreshTimestamps.removeAll { now - $0 >= 600 }
        return urlRefreshTimestamps.count < 2 && (urlRefreshTimestamps.last.map { now - $0 >= 60 } ?? true)
    }

    private var playURLNearExpiry: Bool {
        playData.videoPlayURLInfo.isPlayURLStale(fetchedAt: playData.playURLFetchedAt,
                                                 fetchedUptime: playData.playURLFetchedUptime, leeway: 60)
    }

    private func isForbiddenErrorEvent(_ event: AVPlayerItemErrorLogEvent) -> Bool {
        [-12660, 403, -1102].contains(event.errorStatusCode) ||
            event.errorComment?.localizedCaseInsensitiveContains("403") == true ||
            event.errorComment?.localizedCaseInsensitiveContains("forbidden") == true
    }

    private func isForbiddenOrExpiredFailure(item: AVPlayerItem?, reason: String) -> Bool {
        if let error = item?.error as NSError?,
           (error.domain == NSURLErrorDomain && error.code == NSURLErrorNoPermissionsToReadFile) ||
           (error.domain == "CoreMediaErrorDomain" && error.code == -12660) { return true }
        return item?.errorLog()?.events.last.map(isForbiddenErrorEvent) == true ||
            playerDelegate?.didEncounterForbiddenError == true ||
            reason.contains("-12660") || reason.contains("HTTP 403") || reason.contains("(-1102)") ||
            playURLNearExpiry
    }

    private typealias Stream = VideoPlayURLInfo.DashInfo.DashMediaInfo

    private func remapStreamIndex(from oldStreams: [Stream], oldIndex: Int?, to newStreams: [Stream]) -> Int? {
        guard let index = oldIndex, oldStreams.indices.contains(index) else { return nil }
        let old = oldStreams[index]
        func family(_ codec: String) -> String {
            let prefix = String(codec.lowercased().prefix(3))
            return prefix == "hev" ? "hvc" : prefix
        }
        return newStreams.firstIndex { $0.id == old.id && $0.codecs == old.codecs }
            ?? newStreams.firstIndex { $0.id == old.id && family($0.codecs) == family(old.codecs) }
            ?? newStreams.firstIndex { $0.id == old.id }
    }

    // 自动选档时也核对主视频，避免新线路缺少原画质时静默选到低档。
    private func retainsQuality(_ info: VideoPlayURLInfo, index: Int?) -> Bool {
        guard let current = primaryStream else { return false }
        let refreshed = BilibiliVideoResourceLoaderDelegate.primaryStream(from: info,
                                                                          maxQuality: lastMaxQuality,
                                                                          streamIndex: index)
        return refreshed?.id == current.id
    }

    private func captureResumePosition() {
        guard hasStartedCurrentLoad, let player = playerVC?.player else { return }
        let position = player.currentTime().seconds
        if position.isFinite && position > 0 {
            pendingInitialSeekPos = position
        } else if player.currentItem?.status == .failed {
            pendingInitialSeekPos = lastPlaybackPosition
        }
    }

    private func applyRefresh(_ fresh: (VideoPlayURLInfo, Date, TimeInterval), index: Int?) {
        playData.videoPlayURLInfo = fresh.0
        playData.playURLFetchedAt = fresh.1
        playData.playURLFetchedUptime = fresh.2
        lastStreamIndex = index
        recoveryStage = .initial
        triedCDNHosts.removeAll()
        cdnRetryAttempts = 0
        hdrRecoveryNotes.removeAll()
        acceleratedWaitingSince = nil
        stallUnhealthyStreak = 0
        preciseResume = true
        onPlayURLRefreshed?(fresh.0, index)
    }

    private func cancelURLRefresh() {
        if let errorLogObserver { NotificationCenter.default.removeObserver(errorLogObserver) }
        errorLogObserver = nil
        checkedErrorCount = 0
        urlRefreshTask?.cancel()
        urlRefreshTask = nil
        isRefreshingPlayURL = false
    }

    private func observeErrors(for item: AVPlayerItem) {
        if let errorLogObserver { NotificationCenter.default.removeObserver(errorLogObserver) }
        errorLogObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemNewErrorLogEntry, object: item, queue: .main
        ) { [weak self, weak item] _ in
            guard let self, let item, self.playerVC?.player?.currentItem === item,
                  let event = item.errorLog()?.events.last, self.isForbiddenErrorEvent(event) else { return }
            self.startBackgroundRefresh(for: item)
        }
    }

    private func startBackgroundRefresh(for item: AVPlayerItem, toastText: String = "播放链接已自动续期", requireSameQuality: Bool = false) {
        guard hasStartedCurrentLoad, !isReplacingPlayer, !isRefreshingPlayURL,
              let refresh = onRefreshPlayURL, canAttemptPlayURLRefresh() else { return }
        let expected = loadGeneration
        isRefreshingPlayURL = true
        urlRefreshTimestamps.append(ProcessInfo.processInfo.systemUptime)
        urlRefreshTask = Task { @MainActor [weak self, weak item] in
            guard let self, let item, !Task.isCancelled else { return }
            defer {
                if self.loadGeneration == expected {
                    self.isRefreshingPlayURL = false
                    self.urlRefreshTask = nil
                }
            }
            do {
                let fresh = try await refresh()
                _ = try self.ensureActiveLoad(expected)
                let index = self.remapStreamIndex(from: self.playData.videoPlayURLInfo.dash.video,
                                                  oldIndex: self.lastStreamIndex, to: fresh.0.dash.video)
                if requireSameQuality && !self.retainsQuality(fresh.0, index: index) {
                    Logger.warn("[cdn] 刷新结果缺少当前画质，保留原线路")
                    throw URLError(.resourceUnavailable)
                }
                let media = try await PlayerMediaFactory.prepare(
                    aid: self.playData.aid, urlInfo: fresh.0, playerInfo: self.playData.playerInfo,
                    fetchedAt: fresh.1, fetchedUptime: fresh.2, maxQuality: self.lastMaxQuality,
                    streamIndex: index, transportMode: self.transportMode, epid: self.playData.epid,
                    enableIFrameThumbnails: self.enableIFrameThumbnails, hdrStrategy: .patchedHvc1
                )
                let vc = try self.ensureActiveLoad(expected)
                guard vc.player?.currentItem === item else { return }
                // Keep the current HDMI mode for a renewal of the same HDR format.
                if self.playerDelegate?.isHDR != media.delegate.isHDR ||
                    self.playerDelegate?.isDolbyVision != media.delegate.isDolbyVision {
                    await self.preSwitchHDRDisplayIfNeeded(asset: media.asset, delegate: media.delegate,
                                                            playerVC: vc, generation: expected)
                }
                _ = try self.ensureActiveLoad(expected)
                guard vc.player?.currentItem === item else { return }
                // A failed item also reports .paused, without a user pause.
                let shouldKeepPaused = self.isUserPaused && item.status != .failed &&
                    (vc.parent as? CommonPlayerViewController)?.isPlaybackSuspended != true
                self.captureResumePosition()
                self.applyRefresh(fresh, index: index)
                self.urlRefreshTask = nil
                self.stopNetworkLogging()
                let generation = self.beginLoadGeneration()
                self.keepPausedAfterRefresh = shouldKeepPaused
                self.install(media, generation: generation, maxQuality: self.lastMaxQuality, streamIndex: index)
                self.showFallbackToast(toastText, duration: 2.2, isTransient: true)
            } catch {
                guard !Task.isCancelled, self.loadGeneration == expected else { return }
                Logger.warn("[player] 后台续期失败: \(error.localizedDescription)")
                if item.status == .failed, self.playerVC?.player?.currentItem === item {
                    self.queueRecovery(reason: self.formatFailureReason(from: item),
                                       shortCode: self.shortFailureCode(from: item), isTimeout: false)
                }
            }
        }
    }

    func playerDidFail(player: AVPlayer) {
        guard playerVC?.player === player, installedGeneration == loadGeneration else { return }
        let reason = formatFailureReason(from: player.currentItem)
        let shortCode = shortFailureCode(from: player.currentItem)
        Logger.warn("[player] AVPlayerItem failed: \(reason)")

        // A live renewal already owns this failure. Its catch resumes recovery if needed.
        if isRefreshingPlayURL { return }
        if !isForbiddenOrExpiredFailure(item: player.currentItem, reason: reason),
           hasStartedCurrentLoad, !isUserPaused, transportMode == .accelerated,
           acceleratedRecoveryAttempts < maxAcceleratedRecoveries {
            let generation = loadGeneration
            Task { @MainActor [weak self] in
                guard let self, self.loadGeneration == generation else { return }
                await self.recoverAcceleratedToDirect()
            }
            return
        }
        queueRecovery(reason: reason, shortCode: shortCode, isTimeout: false)
    }

    private func isLikelyNetworkFailure(item: AVPlayerItem?, reason: String, isTimeout: Bool) -> Bool {
        if isTimeout { return true }
        if let error = item?.error as NSError?,
           error.domain == NSURLErrorDomain || (error.domain == "CoreMediaErrorDomain" && error.code == -12660) {
            return true
        }
        if let code = item?.errorLog()?.events.last?.errorStatusCode,
           (400...599).contains(code) || [-12660, -12661, -12666, -1001, -1005, -1009, -1102].contains(code) {
            return true
        }
        return reason.contains("NSURLErrorDomain") || reason.contains("准备播放资源超时") ||
            reason.contains("起播超时") || reason.contains("HTTP ")
    }

    // Invalidate the failed generation before yielding. A simultaneous KVO
    // failure and watchdog timeout must not consume two recovery stages.
    private func queueRecovery(reason: String, shortCode: String, isTimeout: Bool) {
        let forbidden = isForbiddenOrExpiredFailure(item: playerVC?.player?.currentItem, reason: reason)
        let networkFailure = isLikelyNetworkFailure(item: playerVC?.player?.currentItem, reason: reason, isTimeout: isTimeout)
        var buffered = 0.0
        if isTimeout, preparingCandidates == nil, let item = playerVC?.player?.currentItem {
            buffered = bufferedSeconds(of: item)
        }
        if !isTimeout && (forbidden || networkFailure) { captureResumePosition() }
        let generation = beginLoadGeneration()
        stopNetworkLogging()
        loadTask = Task { @MainActor [weak self, buffered] in
            guard let self, !Task.isCancelled, self.loadGeneration == generation,
                  self.playerVC != nil else { return }
            await self.handlePlaybackFailureOrTimeout(reason: reason, shortCode: shortCode, isTimeout: isTimeout,
                                                      forbidden: forbidden, isNetworkFailure: networkFailure,
                                                      bufferedAtFailure: buffered)
        }
    }

    private func nextUntriedHost(penalizeCurrent: Bool) -> String? {
        let candidates = preparingCandidates ?? playerDelegate?.cdnCandidates ?? []
        let currentHost = preparingCandidates == nil ? playerDelegate?.currentSegmentHost : preparingHost
        if let currentHost {
            triedCDNHosts.insert(currentHost.lowercased())
            if penalizeCurrent { SidxDownloader.penalizeHost(currentHost) }
        }
        for excludePenalized in [true, false] {
            for url in SidxDownloader.orderedURLs(candidates, excludePenalized: excludePenalized) {
                if let host = URLComponents(string: url)?.host, !triedCDNHosts.contains(host.lowercased()) {
                    return host
                }
            }
        }
        return nil
    }

    private func alternateHost(penalizeCurrent: Bool) -> String? {
        let candidates = preparingCandidates ?? playerDelegate?.cdnCandidates ?? []
        let currentHost = preparingCandidates == nil ? playerDelegate?.currentSegmentHost : preparingHost
        if penalizeCurrent, let currentHost { SidxDownloader.penalizeHost(currentHost) }
        return SidxDownloader.orderedURLs(candidates, excludePenalized: true)
            .compactMap { URLComponents(string: $0)?.host }
            .first { $0 != currentHost }
    }

    private func shortFailureCode(from item: AVPlayerItem?) -> String {
        if let err = item?.error as NSError? {
            return "err=\(err.code)"
        }
        if let event = item?.errorLog()?.events.last {
            return "code=\(event.errorStatusCode)"
        }
        return "未知"
    }

    @MainActor
    private func handlePlaybackFailureOrTimeout(reason: String, shortCode: String,
                                                isTimeout: Bool, forbidden: Bool,
                                                isNetworkFailure: Bool, bufferedAtFailure: Double) async {
        if !isTimeout, forbidden, let refresh = onRefreshPlayURL, canAttemptPlayURLRefresh() {
            let generation = loadGeneration
            isRefreshingPlayURL = true
            urlRefreshTimestamps.append(ProcessInfo.processInfo.systemUptime)
            defer { if loadGeneration == generation { isRefreshingPlayURL = false } }
            showFallbackToast("视频链接已过期，正在刷新续播...", duration: 2.5, isTransient: true)
            do {
                let fresh = try await refresh()
                _ = try ensureActiveLoad(generation)
                let index = remapStreamIndex(from: playData.videoPlayURLInfo.dash.video,
                                             oldIndex: lastStreamIndex, to: fresh.0.dash.video)
                applyRefresh(fresh, index: index)
                try await playmedia(urlInfo: fresh.0, playerInfo: playData.playerInfo, generation: generation,
                                    maxQuality: lastMaxQuality, streamIndex: index, isQualitySwitch: true,
                                    forceTransport: transportMode)
                return
            } catch {
                guard !Task.isCancelled, loadGeneration == generation, playerVC != nil else { return }
                Logger.warn("[player] 续期续播失败: \(error.localizedDescription)")
            }
        }

        let stageName = isTimeout ? "timeout" : "fail"
        let tryRawHDR = recoveryStage == .initial && startupIsHDR && !isNetworkFailure
        let nextHost = !tryRawHDR && cdnRetryAttempts < maxCDNRetryAttempts
            ? nextUntriedHost(penalizeCurrent: !forbidden) : nil
        let bufferedHDRTimeout = isTimeout && bufferedAtFailure >= 1.5 && startupIsHDR &&
            nextHost == nil && hdrRecoveryNotes.isEmpty
        if tryRawHDR || bufferedHDRTimeout {
            let note = "stage1(\(stageName), \(playerDelegate?.primaryVideoCodecSummary ?? "-"), \(playerDelegate?.hdrInitDiagnostic ?? "-")): \(reason)"
            hdrRecoveryNotes.append(note)
            recoveryStage = .hdrRawCompat
            Logger.info("[hdr] \(note) -> 尝试原生兼容模式")
            showFallbackToast("HDR 尝试原生兼容模式...", duration: 2.4, isTransient: true)
            await recoverWithStream(streamIndex: lastStreamIndex,
                                    maxQuality: lastMaxQuality,
                                    preferredHost: nil,
                                    hdrStrategy: .rawUpstreamCompat,
                                    forceStandardAudio: true,
                                    reason: reason,
                                    notifyQualitySync: false)
            return
        }

        if nextHost != nil || (recoveryStage == .initial && cdnRetryAttempts == 0 && !isNetworkFailure) {
            cdnRetryAttempts += 1
            recoveryStage = .cdnRetry
            Logger.info("[cdn] 同画质重试 #\(cdnRetryAttempts) host=\(nextHost ?? "auto") reason=\(reason)")
            showFallbackToast("当前线路较慢，正在切换备用线路 (\(cdnRetryAttempts))...", duration: 2.4, isTransient: true)
            await recoverWithStream(streamIndex: lastStreamIndex,
                                    maxQuality: lastMaxQuality,
                                    preferredHost: nextHost,
                                    hdrStrategy: .patchedHvc1,
                                    forceStandardAudio: true,
                                    reason: reason,
                                    notifyQualitySync: false)
            return
        }

        if isNetworkFailure, !didRefreshURLForSlowCDN, let refresh = onRefreshPlayURL, canAttemptPlayURLRefresh() {
            didRefreshURLForSlowCDN = true
            if !forbidden, let host = (preparingCandidates == nil ? playerDelegate?.currentSegmentHost : preparingHost) {
                SidxDownloader.penalizeHost(host)
            }
            let generation = loadGeneration
            isRefreshingPlayURL = true
            urlRefreshTimestamps.append(ProcessInfo.processInfo.systemUptime)
            defer { if loadGeneration == generation { isRefreshingPlayURL = false } }
            showFallbackToast("当前线路拥堵，正在重新获取线路...", duration: 2.5, isTransient: true)
            do {
                let fresh = try await refresh()
                _ = try ensureActiveLoad(generation)
                let index = remapStreamIndex(from: playData.videoPlayURLInfo.dash.video,
                                             oldIndex: lastStreamIndex, to: fresh.0.dash.video)
                guard retainsQuality(fresh.0, index: index) else { throw URLError(.resourceUnavailable) }
                applyRefresh(fresh, index: index)
                try await playmedia(urlInfo: fresh.0, playerInfo: playData.playerInfo, generation: generation,
                                    maxQuality: lastMaxQuality, streamIndex: index, isQualitySwitch: true,
                                    forceTransport: transportMode)
                return
            } catch {
                guard !Task.isCancelled, loadGeneration == generation, playerVC != nil else { return }
                startupWatchdogTask?.cancel()
                Logger.warn("[cdn] 同画质线路刷新失败: \(error.localizedDescription)")
            }
        }

        if isNetworkFailure {
            onLoadFailure?("当前清晰度的所有备用线路均超时或拥堵，未自动降级画质。请重试、稍后再看或手动切换清晰度。\n\(reason)")
            return
        }

        if recoveryStage != .compatibilityFallback {
            let failedFromHDR = (playerDelegate?.isHDR == true) || !hdrRecoveryNotes.isEmpty
            let note = "\(recoveryStage)(\(stageName), \(playerDelegate?.primaryVideoCodecSummary ?? "-")): \(reason)"
            hdrRecoveryNotes.append(note)
            let fallback = pickCompatibilityFallback(penalizeCurrent: !forbidden)
            recoveryStage = .compatibilityFallback
            let fallbackDesc = fallback.streamIndex.map(String.init) ?? "auto"
            let targetLabel: String
            if let idx = fallback.streamIndex, playData.videoPlayURLInfo.dash.video.indices.contains(idx) {
                let stream = playData.videoPlayURLInfo.dash.video[idx]
                let badge = BVideoQualityPlugin.shortQualityBadge(for: stream)
                let codec = StreamMenuFormatting.vodCodecLabel(stream.codecs)
                targetLabel = "\(badge) \(codec)"
            } else {
                targetLabel = "兼容清晰度"
            }
            Logger.info("[player] 触发兼容性自动降级 streamIndex=\(fallbackDesc) host=\(fallback.preferredHost ?? "-") target=\(targetLabel) reason=\(reason)")
            let toastText = failedFromHDR
                ? "HDR 无法播放(\(shortCode))，已切至 \(targetLabel)（Debug可看详情）"
                : "播放异常(\(shortCode))，已切换至 \(targetLabel)"
            showFallbackToast(toastText, duration: 4.5)
            await recoverWithStream(streamIndex: fallback.streamIndex,
                                    maxQuality: nil,
                                    preferredHost: fallback.preferredHost,
                                    hdrStrategy: .patchedHvc1,
                                    forceStandardAudio: true,
                                    reason: reason,
                                    notifyQualitySync: true)
            return
        }

        let details = hdrRecoveryNotes.isEmpty ? reason : "\(reason)\n\(hdrRecoveryNotes.joined(separator: "\n"))"
        onLoadFailure?("视频解码或拉流失败，请尝试切换清晰度或检查网络分流。\n\(details)")
    }

    private func formatFailureReason(from item: AVPlayerItem?) -> String {
        var parts = [String]()
        if let err = item?.error as NSError? {
            parts.append("\(err.domain)(\(err.code)): \(err.localizedDescription)")
        }
        if let event = item?.errorLog()?.events.last {
            let host = URLComponents(string: event.uri ?? "")?.host ?? "-"
            let comment = event.errorComment ?? ""
            parts.append("status=\(event.errorStatusCode) host=\(host) \(comment)".trimmingCharacters(in: .whitespaces))
        }
        return parts.isEmpty ? "未知播放错误" : parts.joined(separator: " | ")
    }

    private func pickCompatibilityFallback(penalizeCurrent: Bool) -> (streamIndex: Int?, preferredHost: String?) {
        let streams = playData.videoPlayURLInfo.dash.video
        let altHost = alternateHost(penalizeCurrent: penalizeCurrent && recoveryStage == .cdnRetry)

        let supported = streams.enumerated().filter { _, stream in
            StreamMenuFormatting.isDeviceSupportedVODStream(id: stream.id,
                                                            width: stream.width,
                                                            height: stream.height,
                                                            codecs: stream.codecs)
        }
        let sdrPool = supported.filter { _, stream in
            stream.id <= 120 && !stream.codecs.lowercased().hasPrefix("dvh")
        }
        let pool = sdrPool.isEmpty ? supported : sdrPool
        let activeIndex = lastStreamIndex ?? primaryStream.flatMap { streams.firstIndex(of: $0) }
        let activeStreamId = activeIndex.flatMap { streams.indices.contains($0) ? streams[$0].id : nil }
            ?? currentQualityId ?? Settings.mediaQuality.qn

        if (activeStreamId >= 125 || playerDelegate?.isHDR == true),
           let bestSDR = pool.sorted(by: { lhs, rhs in
               StreamMenuFormatting.isPreferredVODStream(lhsId: lhs.element.id,
                                                         lhsCodecs: lhs.element.codecs,
                                                         lhsBandwidth: lhs.element.bandwidth,
                                                         rhsId: rhs.element.id,
                                                         rhsCodecs: rhs.element.codecs,
                                                         rhsBandwidth: rhs.element.bandwidth,
                                                         preferAvc: Settings.preferAvc)
           }).first
        {
            return (bestSDR.offset, altHost)
        }

        let alternatives = pool.filter { offset, stream in
            offset != activeIndex && stream.id <= activeStreamId
        }
        let avcCandidates = alternatives.filter { $0.element.codecs.lowercased().hasPrefix("avc") }
        if let bestAVC = avcCandidates.max(by: { $0.element.id < $1.element.id }) {
            return (bestAVC.offset, altHost)
        }

        if let fallback = alternatives.max(by: { $0.element.id < $1.element.id }) {
            return (fallback.offset, altHost)
        }

        return (activeIndex, altHost)
    }

    @MainActor
    private func recoverWithStream(streamIndex: Int?,
                                   maxQuality: Int?,
                                   preferredHost: String?,
                                   hdrStrategy: HDRPlaybackStrategy,
                                   forceStandardAudio: Bool,
                                   reason: String,
                                   notifyQualitySync: Bool) async
    {
        let generation = loadGeneration
        do {
            try await playmedia(urlInfo: playData.videoPlayURLInfo,
                                playerInfo: playData.playerInfo,
                                generation: generation,
                                maxQuality: maxQuality,
                                streamIndex: streamIndex,
                                preferredHost: preferredHost,
                                isQualitySwitch: true,
                                forceTransport: .direct,
                                forceStandardAudio: forceStandardAudio,
                                hdrStrategy: hdrStrategy)
            guard loadGeneration == generation, !Task.isCancelled else { return }
            if notifyQualitySync {
                onCompatibilityFallback?(streamIndex)
            }
        } catch {
            guard loadGeneration == generation, !Task.isCancelled, playerVC != nil else { return }
            Logger.warn("[player] 恢复播放失败(hdrStrategy=\(hdrStrategy)): \(error)")
            let failure = error as NSError
            queueRecovery(reason: "\(reason) / \(failure.domain)(\(failure.code)) \(error.localizedDescription)", shortCode: "加载失败", isTimeout: false)
        }
    }

    func playerDidLoad(playerVC: AVPlayerViewController) {
        self.playerVC = playerVC
        playerVC.player = nil
        startLoad(urlInfo: playData.videoPlayURLInfo, playerInfo: playData.playerInfo)
    }

    func playerWillStart(player: AVPlayer) {
        guard let startPos = pendingInitialSeekPos, startPos > 0,
              let item = player.currentItem, item.status == .readyToPlay,
              playerVC?.player === player, installedGeneration == loadGeneration else { return }
        // Keep the requested target through failed seeks and line retries.
        // It is consumed only once actual playback has begun.
        let generation = loadGeneration
        let finish: (Bool) -> Void = { [weak self, weak player, weak item] timedOut in
            guard let self, let player, let item, self.initialSeekFallback != nil,
                  self.loadGeneration == generation, self.playerVC?.player === player,
                  player.currentItem === item, item.status == .readyToPlay else { return }
            self.initialSeekFallback?.cancel()
            self.initialSeekFallback = nil
            if timedOut { item.cancelPendingSeeks() }
            let actual = player.currentTime().seconds
            if actual.isFinite { self.startupPosition = actual }
            let commonVC = self.playerVC?.parent as? CommonPlayerViewController
            guard !self.keepPausedAfterRefresh else { return }
            commonVC?.autoPlayWhenReady = true
            if commonVC?.isPlaybackSuspended != true { player.play() }
        }
        let fallback = DispatchWorkItem { finish(true) }
        initialSeekFallback = fallback
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: fallback)
        let tolerance = preciseResume ? CMTime.zero : CMTime(seconds: 2, preferredTimescale: 1)
        let target = CMTime(seconds: startPos, preferredTimescale: 600)
        player.seek(to: target, toleranceBefore: tolerance, toleranceAfter: tolerance) { _ in
            // A failed seek must release the autoplay gate as well.
            DispatchQueue.main.async { finish(false) }
        }
    }

    func playerDidStart(player: AVPlayer) {
        guard playerVC?.player === player, installedGeneration == loadGeneration else { return }
        hasStartedCurrentLoad = true
        if keepPausedAfterRefresh {
            keepPausedAfterRefresh = false
            (playerVC?.parent as? CommonPlayerViewController)?.autoPlayWhenReady = true
        }
        preciseResume = false
        pendingInitialSeekPos = nil
        startupWatchdogTask?.cancel()
        startupWatchdogTask = nil
        if isShowingTransientToast {
            hideFallbackToast(animated: true)
        }
        startNetworkLogging()
        playerDelegate?.prewarmIFrameIndexInBackground()
    }

    func playerDidPause(player: AVPlayer) {
        persistCurrentProgress(player: player, reportToServer: true, minReportDelta: 15)
    }

    func playerDidEnd(player _: AVPlayer) {
        cancelURLRefresh()
        guard reportWatchHistory, playData.cid > 0 else { return }
        LocalWatchProgressStore.shared.markCompleted(cid: playData.cid,
                                                     duration: playData.videoPlayURLInfo.dash.duration)
        lastPersistedSecond = -1
        lastReportedSecond = -1
    }

    func playerDidCleanUp(player: AVPlayer) {
        cancelURLRefresh()
        persistCurrentProgress(player: player, reportToServer: true, minReportDelta: 1)
        installedGeneration = nil
        initialSeekFallback?.cancel()
        initialSeekFallback = nil
        startupWatchdogTask?.cancel()
        startupWatchdogTask = nil
        stopNetworkLogging()
        player.pause()
        player.replaceCurrentItem(with: nil)
    }

    private func persistCurrentProgress(player: AVPlayer?,
                                        reportToServer: Bool,
                                        minPersistDelta: Int = 1,
                                        minReportDelta: Int = 1)
    {
        guard reportWatchHistory, let player, playData.cid > 0 else { return }
        let sec = player.currentTime().seconds
        guard sec.isFinite, sec >= 3, sec < Double(Int.max) else { return }
        let intSec = Int(sec.rounded(.down))
        let duration = playData.videoPlayURLInfo.dash.duration
        if lastPersistedSecond < 0 || abs(intSec - lastPersistedSecond) >= minPersistDelta {
            lastPersistedSecond = intSec
            LocalWatchProgressStore.shared.record(cid: playData.cid, seconds: intSec, duration: duration)
        }
        if reportToServer, lastReportedSecond < 0 || abs(intSec - lastReportedSecond) >= minReportDelta {
            lastReportedSecond = intSec
            WebRequest.reportWatchHistory(aid: playData.aid,
                                          cid: playData.cid,
                                          currentTime: intSec,
                                          epid: playData.epid,
                                          seasonId: playData.seasonId,
                                          subType: playData.subType)
        }
    }

    func addMenuItems(current: inout [UIMenuElement]) -> [UIMenuElement] {
        // 挂进「播放设置」，与 Debug 并列（依赖 SpeedChangerPlugin 先创建 setting 菜单）
        let action = UIAction(title: isProbingCDN ? "CDN 测速中…" : "CDN 测速",
                              image: UIImage(systemName: "speedometer"))
        { [weak self] _ in
            self?.probeCDN()
        }
        if let setting = current.compactMap({ $0 as? UIMenu })
            .first(where: { $0.identifier == UIMenu.Identifier(rawValue: "setting") }),
            let index = current.firstIndex(of: setting)
        {
            current[index] = setting.replacingChildren(setting.children + [action])
            return []
        }
        return []
    }

    private func probeCDN() {
        guard !isProbingCDN else { return }
        let candidates = playerDelegate?.cdnCandidates ?? []
        guard !candidates.isEmpty else {
            cdnProbeReport = "无候选 CDN"
            return
        }
        let currentHost = playerDelegate?.currentSegmentHost
        isProbingCDN = true
        cdnProbeReport = "CDN 测速中…"
        Task { @MainActor [weak self] in
            let report = await CDNDiagnostics.run(urls: candidates, currentHost: currentHost)
            self?.cdnProbeReport = report
            self?.isProbingCDN = false
        }
    }

    private func startNetworkLogging() {
        guard networkLogTimer == nil else { return }
        networkLogTimer = Timer.scheduledTimer(withTimeInterval: networkLogInterval, repeats: true) { [weak self] _ in
            self?.logNetworkStatus()
        }
    }

    private func stopNetworkLogging() {
        networkLogTimer?.invalidate()
        networkLogTimer = nil
    }

    private func logNetworkStatus() {
        if let item = playerVC?.player?.currentItem, hasStartedCurrentLoad, !isReplacingPlayer {
            let position = item.currentTime().seconds
            if position.isFinite && position > 0 { lastPlaybackPosition = position }
            let events = item.errorLog()?.events ?? []
            let forbidden = events.dropFirst(checkedErrorCount).contains(where: isForbiddenErrorEvent)
            checkedErrorCount = events.count
            if !isUserPaused, isWaitingToPlay, bufferedSeconds(of: item) < 1.5,
               forbidden || playURLNearExpiry {
                startBackgroundRefresh(for: item)
            }
            if isRefreshingPlayURL { return }
        }
        guard let player = playerVC?.player,
              let item = player.currentItem,
              let event = item.accessLog()?.events.last
        else {
            // 起播尚无 access log 时 checkStallHealth 不会执行，这里的等待看门狗
            // 同样需要覆盖，否则首帧卡死时 60s 回退永远不触发。
            noteAcceleratedWaiting(isWaiting: playerVC?.player?.timeControlStatus == .waitingToPlayAtSpecifiedRate)
            return
        }
        // event.uri 是内部 variant playlist 的地址（我们用的是自定义 atv://dash/N scheme），
        // 解析出来的 host 恒为 "dash"，跟实际连的 CDN 无关；真实 host 记录在 playerDelegate 里。
        let host = playerDelegate?.currentSegmentHost ?? "-"
        let observedBps = event.observedBitrate
        let indicatedBps = event.indicatedBitrate
        let effectiveIndicated = effectiveIndicatedBitrate(from: indicatedBps)
        let observed = String(format: "%.1f", observedBps / 1_000_000)
        let indicated = String(format: "%.1f", indicatedBps / 1_000_000)
        let effective = String(format: "%.1f", effectiveIndicated / 1_000_000)
        let stalls = event.numberOfStalls
        let dropped = event.numberOfDroppedVideoFrames
        let tcs = player.timeControlStatus
        let waiting = player.reasonForWaitingToPlay?.rawValue ?? "-"
        let keepUp = item.isPlaybackLikelyToKeepUp
        let buffered = bufferedSeconds(of: item)
        let stallDelta = stalls - lastStalls
        Logger.info("playback host \(host) observed \(observed)Mbps indicated \(indicated)Mbps effective \(effective)Mbps stalls \(stalls)(+\(stallDelta)) dropped \(dropped)(+\(dropped - lastDroppedFrames)) serverChanges \(event.numberOfServerAddressChanges) tcs \(tcs.rawValue) wait \(waiting) keepUp \(keepUp) buffered \(String(format: "%.1f", buffered))s")
        lastStalls = stalls
        lastDroppedFrames = dropped
        persistCurrentProgress(player: player, reportToServer: false, minPersistDelta: 30)

        checkStallHealth(stallDelta: stallDelta, buffered: buffered, currentHost: host)
    }

    /// 用户明确暂停（.paused）。卡缓冲/断网时是 .waitingToPlayAtSpecifiedRate，仍应做健康检测。
    private var isUserPaused: Bool {
        playerVC?.player?.timeControlStatus == .paused
    }

    private var isWaitingToPlay: Bool {
        playerVC?.player?.timeControlStatus == .waitingToPlayAtSpecifiedRate
    }

    /// access log 的 indicated 在起播/loading 时常为 0 或负值；日志里的 effective 用流声明平均带宽兜底。
    private func effectiveIndicatedBitrate(from accessLogIndicated: Double) -> Double {
        if accessLogIndicated > 0 { return accessLogIndicated }
        guard let declared = playerDelegate?.primaryVideoBandwidth, declared > 0 else { return 0 }
        return Double(declared)
    }

    private func bufferedSeconds(of item: AVPlayerItem) -> Double {
        let current = item.currentTime().seconds
        guard current.isFinite else { return 0 }
        for value in item.loadedTimeRanges {
            let range = value.timeRangeValue
            let end = range.start.seconds + range.duration.seconds
            if range.start.seconds <= current, end.isFinite, end > current {
                return end - current
            }
        }
        return 0
    }

    /// 只根据真实卡顿触发换源：正在 waiting，或本周期新增了 stall。
    /// 播放流畅时仅 observed < indicated 不触发——indicated 常是峰值，低一些完全正常。
    private func checkStallHealth(stallDelta: Int, buffered: Double, currentHost: String) {
        guard reportWatchHistory else { return }
        guard !isUserPaused, !isEvaluatingHostSwitch else {
            stallUnhealthyStreak = 0
            return
        }
        if let lastSwitch = lastHostSwitchAt, Date().timeIntervalSince(lastSwitch) < hostSwitchCooldown {
            return
        }

        let monitorWaiting = transportMode == .accelerated || Settings.autoCDNProbeEnabled || buffered < 2.0
        let unhealthy = (isWaitingToPlay && monitorWaiting) || stallDelta > 0
        if unhealthy {
            stallUnhealthyStreak += 1
        } else {
            stallUnhealthyStreak = 0
            return
        }
        guard stallUnhealthyStreak >= stallTriggerCount else { return }
        stallUnhealthyStreak = 0

        // 加速模式已在下载器内做 CDN 调度、竞速和隔离，不再重复起播测速/换 host；
        // 只有整体不可恢复时才走有限的播放器级直连恢复，避免两层同时竞争控制权。
        // 因此普通 waiting/stall 一律交由下载器：长时无进展由单调时钟看门狗兜底。
        if transportMode == .accelerated {
            noteAcceleratedWaiting(isWaiting: isWaitingToPlay)
            return
        }
        let requiredMbps = Double(playerDelegate?.primaryVideoBandwidth ?? 0) / 1_000_000
        Logger.info("[cdn] 检测到卡顿 (waiting=\(isWaitingToPlay), stallDelta=\(stallDelta), buffered \(String(format: "%.1f", buffered))s)，重新测速")
        Task { @MainActor [weak self] in
            await self?.evaluateHostSwitch(currentHost: currentHost, requiredMbps: requiredMbps)
        }
    }

    @MainActor
    private func evaluateHostSwitch(currentHost: String, requiredMbps: Double) async {
        guard !isEvaluatingHostSwitch, !isStartingPlayback else { return }
        let generation = loadGeneration
        guard !isUserPaused else { return }
        let candidates = playerDelegate?.cdnCandidates ?? []
        isEvaluatingHostSwitch = true
        defer { isEvaluatingHostSwitch = false }
        CDNDiagnostics.invalidateHostCache(host: currentHost)

        var results = [CDNDiagnostics.ProbeResult]()
        if candidates.count > 1 {
            Logger.info("[cdn] \(currentHost) 因卡顿重新测速 \(candidates.count) 个候选")
            results = await CDNDiagnostics.probeAll(urls: candidates)
        }
        guard !Task.isCancelled, loadGeneration == generation, !isUserPaused, !isRefreshingPlayURL else { return }

        SidxDownloader.penalizeHost(currentHost)
        for result in results where result.mbps == nil || (result.mbps ?? 0) < requiredMbps * 0.5 {
            SidxDownloader.penalizeHost(result.host)
        }
        let ranked = results.filter { $0.mbps != nil }.sorted { ($0.mbps ?? -1) > ($1.mbps ?? -1) }
        let currentMbps = ranked.first { $0.host.lowercased() == currentHost.lowercased() }?.mbps
        if let target = ranked.first(where: { $0.host.lowercased() != currentHost.lowercased() }),
           let targetMbps = target.mbps, targetMbps >= requiredMbps * 0.5 {
            let emergency = !Settings.autoCDNProbeEnabled &&
                (currentMbps == nil || (currentMbps ?? 0) < requiredMbps * 0.5) &&
                targetMbps >= max(requiredMbps * 0.6, 2.0)
            // 当前节点已真实卡顿，短测速接近时也允许换线。
            let comparable = currentMbps.map { targetMbps >= $0 * 0.7 } ?? true
            if comparable || emergency {
                lastHostSwitchAt = Date()
                CDNDiagnostics.recordFastestHost(target.host)
                Logger.info("[cdn] 切换 host: \(currentHost) -> \(target.host) (实测\(String(format: "%.1f", targetMbps))Mbps)")
                showFallbackToast("当前线路卡顿，正在切换备用线路...", duration: 2.4, isTransient: true)
                await switchHost(to: target.host)
                return
            }
        }

        if let item = playerVC?.player?.currentItem, onRefreshPlayURL != nil, canAttemptPlayURLRefresh() {
            lastHostSwitchAt = Date()
            Logger.info("[cdn] 当前所有候选节点均拥堵，尝试重新获取同画质线路")
            startBackgroundRefresh(for: item, toastText: "当前线路拥堵，已自动切换新线路", requireSameQuality: true)
        }
    }

    @MainActor
    private func switchHost(to host: String) async {
        guard !isRefreshingPlayURL, let player = playerVC?.player else { return }
        // 必须在换源前记下播放意图：新 AVPlayer 默认就是 .paused，换源后再读 isUserPaused 会误判成用户暂停
        let shouldResume = !isUserPaused
        guard shouldResume else {
            Logger.info("[cdn] 用户已暂停，取消 host 切换")
            return
        }
        guard player.currentTime().seconds > 0 else { return }
        captureResumePosition()
        preciseResume = true
        stopNetworkLogging()
        let generation = beginLoadGeneration()
        do {
            try await playmedia(urlInfo: playData.videoPlayURLInfo,
                                playerInfo: playData.playerInfo,
                                generation: generation,
                                maxQuality: lastMaxQuality,
                                streamIndex: lastStreamIndex,
                                preferredHost: host,
                                isQualitySwitch: true)
        } catch {
            guard loadGeneration == generation, !Task.isCancelled else { return }
            pendingInitialSeekPos = nil
            preciseResume = false
            if hasStartedCurrentLoad, player.currentItem?.status == .readyToPlay {
                startNetworkLogging()
            }
            Logger.warn("[cdn] 切换 host 失败: \(error)")
            handleFailedSwitch(generation: generation, error: error)
        }
    }

    func playerDidDismiss(playerVC: AVPlayerViewController) {
        persistCurrentProgress(player: playerVC.player, reportToServer: true, minReportDelta: 1)
        resetManualDisplayCriteriaIfNeeded()
    }

    func playerWillCleanUp(playerVC: AVPlayerViewController) {
        persistCurrentProgress(player: playerVC.player, reportToServer: true, minReportDelta: 1)
        pendingInitialSeekPos = nil
        resetManualDisplayCriteriaIfNeeded()
        (playerVC.parent as? CommonPlayerViewController)?.autoPlayWhenReady = true
        invalidatePendingLoad(tearingDown: true)
    }

    private func startLoad(urlInfo: VideoPlayURLInfo,
                           playerInfo: PlayerInfo?,
                           maxQuality: Int? = nil,
                           streamIndex: Int? = nil,
                           isQualitySwitch: Bool = false)
    {
        if isQualitySwitch {
            pendingInitialSeekPos = nil
        } else {
            recoveryStage = .initial
            triedCDNHosts.removeAll()
            cdnRetryAttempts = 0
            didRefreshURLForSlowCDN = false
            hdrRecoveryNotes.removeAll()
        }
        acceleratedRecoveryAttempts = 0
        acceleratedWaitingSince = nil
        transportMode = Settings.multiCDNEnabled ? .accelerated : .direct
        let generation = beginLoadGeneration()
        loadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await self.playmedia(urlInfo: urlInfo,
                                         playerInfo: playerInfo,
                                         generation: generation,
                                         maxQuality: maxQuality,
                                         streamIndex: streamIndex,
                                         isQualitySwitch: isQualitySwitch)
            } catch {
                guard !Task.isCancelled,
                      self.loadGeneration == generation,
                      self.playerVC != nil
                else { return }
                Logger.warn("[player] Failed to prepare media: \(error)")
                let failure = error as NSError
                let reason = "\(failure.domain)(\(failure.code)) \(error.localizedDescription)"
                if self.reportWatchHistory || self.isForbiddenOrExpiredFailure(item: nil, reason: reason) {
                    self.queueRecovery(reason: reason, shortCode: "加载失败", isTimeout: false)
                } else {
                    self.onLoadFailure?(error.localizedDescription)
                }
            }
        }
    }

    private func beginLoadGeneration() -> Int {
        cancelURLRefresh()
        keepPausedAfterRefresh = false
        startupWatchdogTask?.cancel()
        startupWatchdogTask = nil
        initialSeekFallback?.cancel()
        initialSeekFallback = nil
        loadTask?.cancel()
        loadTask = nil
        loadGeneration += 1
        return loadGeneration
    }

    private func invalidatePendingLoad(tearingDown: Bool) {
        _ = beginLoadGeneration()
        playerDelegate = nil
        if tearingDown {
            hideFallbackToast(animated: false)
            playerVC = nil
        }
    }

    private func ensureActiveLoad(_ generation: Int) throws -> AVPlayerViewController {
        guard !Task.isCancelled,
              loadGeneration == generation,
              let playerVC
        else {
            throw CancellationError()
        }
        return playerVC
    }

    @MainActor
    private func playmedia(urlInfo: VideoPlayURLInfo,
                           playerInfo: PlayerInfo?,
                           generation: Int,
                           maxQuality: Int? = nil,
                           streamIndex: Int? = nil,
                           preferredHost: String? = nil,
                           isQualitySwitch: Bool = false,
                           forceTransport: MediaTransportMode? = nil,
                           forceStandardAudio: Bool = false,
                           hdrStrategy: HDRPlaybackStrategy = .patchedHvc1) async throws
    {
        _ = try ensureActiveLoad(generation)
        if reportWatchHistory && (!isQualitySwitch || forceStandardAudio || !hasStartedCurrentLoad || isRefreshingPlayURL) {
            let stream = BilibiliVideoResourceLoaderDelegate.primaryStream(from: urlInfo, maxQuality: maxQuality, streamIndex: streamIndex)
            // Snapshot the attempted route before SIDX failures reorder the list.
            let candidates = SidxDownloader.orderedURLs(stream?.playableURLs ?? [], preferredHost: preferredHost)
            preparingCandidates = candidates
            preparingHost = candidates.first.flatMap { URLComponents(string: $0)?.host }
            let hdr = stream?.id == 125 || stream?.id == MediaQualityEnum.quality_hdr_dolby.qn
            startStartupWatchdog(generation: generation, preparing: true, preparingHDR: hdr)
        }
        let prepared = try await preparedMedia(urlInfo: urlInfo,
                                               playerInfo: playerInfo,
                                               maxQuality: maxQuality,
                                               streamIndex: streamIndex,
                                               preferredHost: preferredHost,
                                               isQualitySwitch: isQualitySwitch,
                                               forceTransport: forceTransport,
                                               forceStandardAudio: forceStandardAudio,
                                               hdrStrategy: hdrStrategy)
        // The await above may finish after a newer load generation. Validate
        // before retaining its resource-loader delegate or touching the player.
        let playerVC = try ensureActiveLoad(generation)
        preparingCandidates = nil
        preparingHost = nil
        let delegate = prepared.delegate
        let asset = prepared.asset
        if delegate.isHDR {
            // Do not charge the HDMI mode switch against the network deadline.
            startStartupWatchdog(generation: generation, preparing: true, preparingHDR: true)
        }

        if delegate.isHDR && shouldApplyContentMatch(delegate: delegate) {
            playerVC.appliesPreferredDisplayCriteriaAutomatically = false
        } else {
            if didManuallyApplyDisplayCriteria {
                resetManualDisplayCriteriaIfNeeded()
            }
            // AVKit 不允许在同一场全屏播放里反复切换该属性，因此只在首次装配资源时计算一次。
            if !isQualitySwitch {
                playerVC.appliesPreferredDisplayCriteriaAutomatically = shouldApplyContentMatch(delegate: delegate)
            }
        }

        // AVAssetResourceLoader retains its delegate weakly. Keep the installed
        // one alive until the HDMI switch completes and this load still owns the player.
        await preSwitchHDRDisplayIfNeeded(asset: asset, delegate: delegate, playerVC: playerVC, generation: generation)
        _ = try ensureActiveLoad(generation)
        install(prepared, generation: generation, maxQuality: maxQuality, streamIndex: streamIndex)
    }

    @MainActor
    private func install(_ prepared: PreparedPlayerMedia, generation: Int, maxQuality: Int?, streamIndex: Int?) {
        let delegate = prepared.delegate
        installedDisplayCriteria = didManuallyApplyDisplayCriteria ? resolveDisplayManager()?.preferredDisplayCriteria : nil
        lastMaxQuality = maxQuality
        lastStreamIndex = streamIndex
        lastStalls = 0
        lastDroppedFrames = 0
        playerDelegate = delegate
        transportMode = delegate.effectiveTransportMode
        prepare(toPlay: prepared.asset, generation: generation)
    }

    @MainActor
    private func preparedMedia(urlInfo: VideoPlayURLInfo,
                               playerInfo: PlayerInfo?,
                               maxQuality: Int?,
                               streamIndex: Int?,
                               preferredHost: String?,
                               isQualitySwitch: Bool,
                               forceTransport: MediaTransportMode? = nil,
                               forceStandardAudio: Bool = false,
                               hdrStrategy: HDRPlaybackStrategy = .patchedHvc1) async throws -> PreparedPlayerMedia
    {
        // 传输模式快照：设置只影响新建播放资源，已开始的不重建
        let generation = loadGeneration
        let mode = forceTransport ?? (Settings.multiCDNEnabled ? .accelerated : .direct)
        if !isQualitySwitch,
           !forceStandardAudio,
           hdrStrategy == .patchedHvc1,
           maxQuality == nil,
           streamIndex == nil,
           preferredHost == nil,
           forceTransport == nil,
           let mediaWarmupManager
        {
            let warmed = try await mediaWarmupManager.preparedMedia(for: playInfo)
            _ = try ensureActiveLoad(generation)
            // A detail-page fallback may have supplied subtitles after warmup.
            let needsSubtitles = !(playerInfo?.subtitle?.subtitles.isEmpty ?? true)
            if warmed.delegate.hasSubtitle || !needsSubtitles {
                return warmed
            }
        }

        var resolvedHost = preferredHost
        // 加速模式使用下载器内的 CDN 动态调度；关闭内置测速时直接使用上游分流默认节点（PCDN 仍本地垫底）
        if resolvedHost == nil, mode != .accelerated, Settings.autoCDNProbeEnabled {
            let candidates = BilibiliVideoResourceLoaderDelegate.primaryCDNCandidates(from: urlInfo, maxQuality: maxQuality, streamIndex: streamIndex)
            let best = await CDNDiagnostics.pickFastestHost(urls: candidates)
            _ = try ensureActiveLoad(generation)
            if let best {
                if preparingCandidates != nil { preparingHost = best }
                resolvedHost = best
                Logger.info("[cdn] 起播选用 host: \(best)")
            }
        } else if mode == .accelerated {
            Logger.info("[cdn] 加速模式：跳过起播测速，由下载器动态调度")
        } else if resolvedHost == nil {
            Logger.info("[cdn] 已关闭内置 CDN 测速，直接使用首选常规节点")
        }

        return try await PlayerMediaFactory.prepare(aid: playData.aid,
                                                    urlInfo: urlInfo,
                                                    playerInfo: playerInfo,
                                                    fetchedAt: playData.playURLFetchedAt,
                                                    fetchedUptime: playData.playURLFetchedUptime,
                                                    maxQuality: maxQuality,
                                                    streamIndex: streamIndex,
                                                    preferredHost: resolvedHost,
                                                    transportMode: mode,
                                                    epid: playData.epid,
                                                    forceStandardAudio: forceStandardAudio,
                                                    enableIFrameThumbnails: enableIFrameThumbnails && (!forceStandardAudio || recoveryStage == .cdnRetry),
                                                    hdrStrategy: hdrStrategy)
    }

    /// 加速传输不可恢复时的有限直连恢复：记录播放时间与用户暂停意图，
    /// 取消旧会话、创建新的直连资源、恢复位置。复用 generation 与播放意图保护。
    @MainActor
    private func recoverAcceleratedToDirect() async {
        guard !isRefreshingPlayURL else { return }
        guard acceleratedRecoveryAttempts < maxAcceleratedRecoveries else {
            Logger.info("[cdn] 加速恢复次数已达上限，不再自动恢复")
            return
        }
        guard playerVC?.player != nil else { return }
        // 必须在重建前记下播放意图：新 AVPlayer 默认 .paused，之后再读会误判
        let shouldResume = !isUserPaused
        guard shouldResume else {
            Logger.info("[cdn] 用户已暂停，取消加速直连恢复")
            return
        }
        acceleratedRecoveryAttempts += 1
        Logger.info("[cdn] 加速传输不可恢复，第 \(acceleratedRecoveryAttempts) 次回退直连")
        let generation = beginLoadGeneration()
        do {
            try await playmedia(urlInfo: playData.videoPlayURLInfo,
                                playerInfo: playData.playerInfo,
                                generation: generation,
                                maxQuality: lastMaxQuality,
                                streamIndex: lastStreamIndex,
                                isQualitySwitch: true,
                                forceTransport: .direct)
        } catch {
            guard generation == loadGeneration, !Task.isCancelled else { return }
            Logger.warn("[cdn] 加速回退直连失败: \(error)")
            queueRecovery(reason: error.localizedDescription, shortCode: "加载失败", isTimeout: false)
        }
    }

    private func handleFailedSwitch(generation: Int, error: Error) {
        guard generation == loadGeneration, let player = playerVC?.player else { return }
        if hasStartedCurrentLoad, player.currentItem?.status == .readyToPlay {
            // Preparation failed before installation. The original player,
            // delegate and stream selection are still valid.
            startupWatchdogTask?.cancel()
            if didManuallyApplyDisplayCriteria || installedDisplayCriteria != nil {
                resolveDisplayManager()?.preferredDisplayCriteria = installedDisplayCriteria
                didManuallyApplyDisplayCriteria = installedDisplayCriteria != nil
            }
            installedGeneration = generation
            if let item = player.currentItem { observeErrors(for: item) }
            let streams = playData.videoPlayURLInfo.dash.video
            onCompatibilityFallback?(lastStreamIndex ?? primaryStream.flatMap { streams.firstIndex(of: $0) })
        } else {
            queueRecovery(reason: error.localizedDescription, shortCode: "加载失败", isTimeout: false)
        }
    }

    @MainActor
    func switchQuality(to qualityId: Int, streamIndex: Int?) async {
        guard playerVC?.player != nil else { return }
        let generation = beginLoadGeneration()
        do {
            try await playmedia(urlInfo: playData.videoPlayURLInfo,
                                playerInfo: playData.playerInfo,
                                generation: generation,
                                maxQuality: qualityId,
                                streamIndex: streamIndex,
                                isQualitySwitch: true)
            guard generation == loadGeneration, !Task.isCancelled else { return }
            currentQualityId = qualityId
            recoveryStage = .initial
            triedCDNHosts.removeAll()
            cdnRetryAttempts = 0
            didRefreshURLForSlowCDN = false
            hdrRecoveryNotes.removeAll()
        } catch {
            Logger.warn("[quality] Failed to switch quality: \(error)")
            handleFailedSwitch(generation: generation, error: error)
        }
    }

    private func shouldApplyContentMatch(delegate: BilibiliVideoResourceLoaderDelegate) -> Bool {
        guard Settings.contentMatch else { return false }
        guard Settings.contentMatchOnlyInHDR else { return true }
        return delegate.isHDR == true
    }

    private func resolveDisplayManager() -> AVDisplayManager? {
        if let manager = playerVC?.view.window?.avDisplayManager {
            return manager
        }
        let window = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)
        return window?.avDisplayManager
    }

    private func makeHDRDisplayCriteria(delegate: BilibiliVideoResourceLoaderDelegate) -> AVDisplayCriteria? {
        if #available(tvOS 17.0, *) {
            guard let width = Int32(exactly: delegate.primaryVideoWidth > 0 ? delegate.primaryVideoWidth : 3840),
                  let height = Int32(exactly: delegate.primaryVideoHeight > 0 ? delegate.primaryVideoHeight : 2160)
            else { return nil }
            let transfer: CFString = (delegate.primaryHDRTransfer == 18)
                ? kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG
                : kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ
            let extensions: [CFString: Any] = [
                kCMFormatDescriptionExtension_ColorPrimaries: kCMFormatDescriptionColorPrimaries_ITU_R_2020,
                kCMFormatDescriptionExtension_TransferFunction: transfer,
                kCMFormatDescriptionExtension_YCbCrMatrix: kCMFormatDescriptionYCbCrMatrix_ITU_R_2020,
            ]
            var formatDesc: CMFormatDescription?
            let status = CMVideoFormatDescriptionCreate(
                allocator: kCFAllocatorDefault,
                codecType: kCMVideoCodecType_HEVC,
                width: width,
                height: height,
                extensions: extensions as CFDictionary,
                formatDescriptionOut: &formatDesc
            )
            if status == noErr, let formatDesc {
                // For 24/25/30fps match native rate; for >30fps pass 0 so tvOS switches dynamic range
                // to HDR at the TV's current supported 4K HDR refresh rate (50Hz or 60Hz) without failing on 50Hz HDMI.
                let fps = delegate.primaryVideoFrameRate
                let targetRate: Float = (fps > 0 && fps <= 30.5) ? fps : 0
                return AVDisplayCriteria(refreshRate: targetRate, formatDescription: formatDesc)
            }
        }
        return nil
    }

    @MainActor
    private func preSwitchHDRDisplayIfNeeded(asset: AVURLAsset,
                                             delegate: BilibiliVideoResourceLoaderDelegate,
                                             playerVC: AVPlayerViewController,
                                             generation: Int) async
    {
        if !delegate.isHDR {
            if didManuallyApplyDisplayCriteria {
                resetManualDisplayCriteriaIfNeeded()
            }
            return
        }
        guard shouldApplyContentMatch(delegate: delegate) else {
            displayMatchDebugStatus = "contentMatch=off"
            return
        }
        guard let displayManager = resolveDisplayManager() else {
            displayMatchDebugStatus = "displayMgr=nil"
            return
        }
        guard displayManager.isDisplayCriteriaMatchingEnabled else {
            displayMatchDebugStatus = "matchEnabled=false"
            return
        }
        playerVC.appliesPreferredDisplayCriteriaAutomatically = false

        let criteria: AVDisplayCriteria?
        if let manual = makeHDRDisplayCriteria(delegate: delegate) {
            criteria = manual
        } else {
            criteria = try? await asset.load(.preferredDisplayCriteria)
        }
        guard !Task.isCancelled, loadGeneration == generation, let criteria else {
            displayMatchDebugStatus = "criteria=nil"
            return
        }

        displayManager.preferredDisplayCriteria = criteria
        didManuallyApplyDisplayCriteria = true
        try? await Task.sleep(nanoseconds: 250_000_000)
        guard !Task.isCancelled, loadGeneration == generation else { return }

        var waitedMs = 0
        while displayManager.isDisplayModeSwitchInProgress && waitedMs < 4500 {
            try? await Task.sleep(nanoseconds: 100_000_000)
            waitedMs += 100
            guard !Task.isCancelled, loadGeneration == generation else { return }
        }
        if waitedMs > 0 {
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard !Task.isCancelled, loadGeneration == generation else { return }
        }
        displayMatchDebugStatus = "matchEnabled=true switched=\(waitedMs)ms"
        Logger.info("[hdr] display criteria applied, switch wait=\(waitedMs)ms")
    }

    private func resetManualDisplayCriteriaIfNeeded() {
        guard didManuallyApplyDisplayCriteria else { return }
        didManuallyApplyDisplayCriteria = false
        resolveDisplayManager()?.preferredDisplayCriteria = nil
    }

    @MainActor
    private func prepare(toPlay asset: AVURLAsset, generation: Int) {
        guard loadGeneration == generation,
              !Task.isCancelled,
              let playerVC
        else { return }
        let playerItem = AVPlayerItem(asset: asset)

        // 设置 preferredPeakBitRate 为一个很高的值，让 AVPlayer 优先选择高码率流
        // 0 表示无限制，让 AVPlayer 根据网络条件自动选择最高可用码率
        playerItem.preferredPeakBitRate = 0

        // 将前向缓冲降为 8s（预览 4s），显著缩短 4K 起播与拖动进度条后等待安全缓冲填满的时间。
        playerItem.preferredForwardBufferDuration = preferredForwardBufferDuration

        let player = AVPlayer(playerItem: playerItem)
        player.automaticallyWaitsToMinimizeStalling = minimizeStalling
        player.isMuted = isMuted
        guard loadGeneration == generation, !Task.isCancelled else {
            player.pause()
            player.replaceCurrentItem(with: nil)
            return
        }
        // All reloads use the same ready-time seek. A failed replacement
        // that never advanced must retain the original resume position.
        if pendingInitialSeekPos == nil, let previous = playerVC.player {
            let position = previous.currentTime().seconds
            if position.isFinite && position > 0 {
                pendingInitialSeekPos = position
            } else if !hasStartedCurrentLoad && startupPosition > 0 {
                pendingInitialSeekPos = startupPosition
            }
        }
        playerVC.player = nil
        guard loadGeneration == generation, !Task.isCancelled else {
            player.pause()
            player.replaceCurrentItem(with: nil)
            return
        }
        hasStartedCurrentLoad = false
        lastPlaybackPosition = pendingInitialSeekPos
        startupPosition = pendingInitialSeekPos ?? 0
        installedGeneration = generation
        let commonVC = playerVC.parent as? CommonPlayerViewController
        commonVC?.autoPlayWhenReady = pendingInitialSeekPos == nil && !keepPausedAfterRefresh
        observeErrors(for: playerItem)
        playerVC.player = player
        guard loadGeneration == generation, !Task.isCancelled else { return }
        if !keepPausedAfterRefresh {
            startStartupWatchdog(generation: generation)
        } else {
            startupWatchdogTask?.cancel()
        }
    }
}
