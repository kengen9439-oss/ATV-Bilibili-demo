//
//  BVideoQualityPlugin.swift
//  BilibiliLive
//

import AVKit

class BVideoQualityPlugin: NSObject, CommonPlayerPlugin {
    private weak var playerVC: AVPlayerViewController?
    private var playData: PlayerDetailData
    private var availableQualities: [QualityOption] = []
    private var currentStreamIndex: Int? // 当前正在播放或锁定的流索引
    private var isQualityLocked: Bool = false // 是否手动锁定了具体流
    private var accessLogObserver: NSObjectProtocol?
    private var onQualityChange: ((Int, Int?) -> Void)? // (qualityId, streamIndex)
    var onActiveQualityBadgeChanged: ((String?) -> Void)?

    var currentQualityBadge: String? {
        let streams = playData.videoPlayURLInfo.dash.video
        guard let idx = currentStreamIndex, streams.indices.contains(idx) else { return nil }
        return Self.shortQualityBadge(for: streams[idx])
    }

    private var currentIconBadgeText: String {
        let streams = playData.videoPlayURLInfo.dash.video
        guard let idx = currentStreamIndex, streams.indices.contains(idx) else { return "HD" }
        return Self.iconBadgeText(for: streams[idx])
    }

    static func iconBadgeText(for stream: VideoPlayURLInfo.DashInfo.DashMediaInfo) -> String {
        let is4K = (stream.height ?? 0) >= 2160 || (stream.width ?? 0) >= 3800
        if is4K || stream.id == 120 {
            return "4K"
        }
        switch stream.id {
        case 126:
            return "DV"
        case 125:
            return "HDR"
        case 116, 112, 80:
            return "1080"
        case 64:
            return "720"
        default:
            if let height = stream.height, height >= 480 {
                return "\(height)"
            }
            return "HD"
        }
    }

    static func shortQualityBadge(for stream: VideoPlayURLInfo.DashInfo.DashMediaInfo) -> String {
        let is4K = (stream.height ?? 0) >= 2160 || (stream.width ?? 0) >= 3800
        switch stream.id {
        case 126:
            return is4K ? "4K 杜比视界" : "杜比视界"
        case 125:
            return is4K ? "4K HDR" : "HDR"
        case 120:
            return "4K"
        case 116:
            return "1080P 60帧"
        case 112:
            return "1080P+"
        case 80:
            return "1080P"
        case 64:
            return "720P"
        default:
            if let height = stream.height, height > 0 {
                return "\(height)P"
            }
            return "Q\(stream.id)"
        }
    }

    struct QualityOption {
        let id: Int
        let title: String
        let groupTitle: String
        let streamIndex: Int // 在 dash.video 数组中的索引（用于精确定位流）
    }

    init(detailData: PlayerDetailData, onQualityChange: @escaping (Int, Int?) -> Void) {
        playData = detailData
        self.onQualityChange = onQualityChange
        super.init()

        // 从 VideoPlayURLInfo 中提取可用画质及默认起播流索引
        extractAvailableQualities()
    }

    deinit {
        removeAccessLogObserver()
    }

    func playerDidLoad(playerVC: AVPlayerViewController) {
        self.playerVC = playerVC
        if let player = playerVC.player {
            observeAccessLog(for: player)
        }
    }

    func playerDidChange(player: AVPlayer) {
        observeAccessLog(for: player)
    }

    func playerDidCleanUp(player _: AVPlayer) {
        removeAccessLogObserver()
    }

    func playerWillCleanUp(playerVC: AVPlayerViewController) {
        removeAccessLogObserver()
        self.playerVC = nil
    }

    func updatePlayURLInfo(_ urlInfo: VideoPlayURLInfo, activeStreamIndex: Int?) {
        playData.videoPlayURLInfo = urlInfo
        extractAvailableQualities()
        if let index = activeStreamIndex, urlInfo.dash.video.indices.contains(index) {
            currentStreamIndex = index
        }
        (playerVC?.parent as? CommonPlayerViewController)?.updateMenus()
        onActiveQualityBadgeChanged?(currentQualityBadge)
    }

    private func extractAvailableQualities() {
        let supportFormats = playData.videoPlayURLInfo.support_formats
        let videoStreams = playData.videoPlayURLInfo.dash.video
        let preferAvc = Settings.preferAvc

        let candidates = videoStreams.enumerated().map { index, stream in
            let format = supportFormats.first { $0.quality == stream.id }
            let fallbackDesc = [format?.new_description, format?.display_desc]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty }
            return VODStreamCandidate(
                id: stream.id,
                width: stream.width,
                height: stream.height,
                frameRate: stream.frame_rate,
                codecs: stream.codecs,
                bandwidth: stream.bandwidth,
                fallbackDescription: fallbackDesc,
                streamIndex: index
            )
        }

        availableQualities = StreamMenuFormatting.sortVODStreams(candidates, preferAvc: preferAvc).map { candidate in
            let groupTitle = candidate.fallbackDescription ?? "画质 \(candidate.id)"
            return QualityOption(
                id: candidate.id,
                title: StreamMenuFormatting.formatVODStreamTitle(candidate),
                groupTitle: groupTitle,
                streamIndex: candidate.streamIndex
            )
        }

        // 初始选中与播放器起播规则一致的首选流（优先排除当前设备不支持的 AV1 / 8K 流）
        let deviceSupported = candidates.filter {
            StreamMenuFormatting.isDeviceSupportedVODStream(id: $0.id, width: $0.width, height: $0.height, codecs: $0.codecs)
        }
        let initialPool = deviceSupported.isEmpty ? candidates : deviceSupported
        currentStreamIndex = StreamMenuFormatting.initialVODStreamIndex(
            streams: initialPool,
            qualityLimit: Settings.mediaQuality.qn,
            preferAvc: preferAvc
        )
    }

    private func observeAccessLog(for player: AVPlayer) {
        removeAccessLogObserver()
        _ = syncActiveStreamFromAccessLog(player: player)
        guard let item = player.currentItem else { return }
        accessLogObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemNewAccessLogEntry,
            object: item,
            queue: .main
        ) { [weak self, weak player, weak item] _ in
            guard let self, let player, let item, self.playerVC?.player === player,
                  player.currentItem === item, !self.isQualityLocked else { return }
            if self.syncActiveStreamFromAccessLog(player: player) {
                (self.playerVC?.parent as? CommonPlayerViewController)?.updateMenus()
                self.onActiveQualityBadgeChanged?(self.currentQualityBadge)
            }
        }
    }

    private func removeAccessLogObserver() {
        if let accessLogObserver {
            NotificationCenter.default.removeObserver(accessLogObserver)
        }
        accessLogObserver = nil
    }

    @discardableResult
    private func syncActiveStreamFromAccessLog(player: AVPlayer) -> Bool {
        guard !isQualityLocked,
              let uri = player.currentItem?.accessLog()?.events.last?.uri,
              let detectedIndex = StreamMenuFormatting.parseDashStreamIndex(fromURI: uri),
              availableQualities.contains(where: { $0.streamIndex == detectedIndex }),
              detectedIndex != currentStreamIndex
        else {
            return false
        }
        currentStreamIndex = detectedIndex
        return true
    }

    func addMenuItems(current _: inout [UIMenuElement]) -> [UIMenuElement] {
        guard !availableQualities.isEmpty else { return [] }

        if let player = playerVC?.player {
            _ = syncActiveStreamFromAccessLog(player: player)
        }

        let qualityImage = BLPlayerIconFactory.resolutionBadge(text: currentIconBadgeText)

        // 按画质 ID 分组，并在组内保持编码优先级与码率降序
        let groupedQualities = Dictionary(grouping: availableQualities, by: { $0.id })
        let sortedQualityIds = groupedQualities.keys.sorted(by: >)

        // 为每个画质档位创建内联分组，每条流直接显示完整规格（分辨率、帧率、HDR/杜比视界、编码与码率）
        let qualitySubmenus = sortedQualityIds.map { qualityId -> UIMenu in
            let streams = groupedQualities[qualityId] ?? []
            let menuTitle = streams.first?.groupTitle ?? "画质 \(qualityId)"

            let streamActions = streams.map { quality -> UIAction in
                let isCurrentStream = quality.streamIndex == currentStreamIndex
                return UIAction(
                    title: quality.title,
                    state: isCurrentStream ? .on : .off
                ) { [weak self] _ in
                    self?.switchQuality(to: quality)
                }
            }

            return UIMenu(
                title: menuTitle,
                options: [.displayInline],
                children: streamActions
            )
        }

        let defaultQualityActions = MediaQualityEnum.allCases.map { option in
            UIAction(
                title: option.desp,
                state: option == Settings.mediaQuality ? .on : .off
            ) { [weak self] _ in
                Settings.mediaQuality = option
                (self?.playerVC?.parent as? CommonPlayerViewController)?.updateMenus()
            }
        }
        let defaultQualityMenu = UIMenu(
            title: "默认画质：\(Settings.mediaQuality.desp)",
            image: UIImage(systemName: "star.circle.fill"),
            children: defaultQualityActions
        )

        let qualityMenu = UIMenu(
            title: "清晰度",
            subtitle: currentQualityBadge,
            image: qualityImage,
            identifier: UIMenu.Identifier(rawValue: "quality"),
            children: qualitySubmenus + [defaultQualityMenu]
        )

        return [qualityMenu]
    }

    func syncExternalStreamIndex(_ streamIndex: Int?) {
        guard let streamIndex, availableQualities.contains(where: { $0.streamIndex == streamIndex }) else { return }
        isQualityLocked = true
        currentStreamIndex = streamIndex
        (playerVC?.parent as? CommonPlayerViewController)?.updateMenus()
        onActiveQualityBadgeChanged?(currentQualityBadge)
    }

    private func switchQuality(to quality: QualityOption) {
        // 更新状态：标记为手动锁定并立即刷新菜单勾选
        isQualityLocked = true
        currentStreamIndex = quality.streamIndex
        (playerVC?.parent as? CommonPlayerViewController)?.updateMenus()
        onActiveQualityBadgeChanged?(currentQualityBadge)

        // 触发画质切换
        onQualityChange?(quality.id, quality.streamIndex)
    }
}
