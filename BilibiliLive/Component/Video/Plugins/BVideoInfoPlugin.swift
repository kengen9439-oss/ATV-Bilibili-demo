//
//  BVideoInfoPlugin.swift
//  BilibiliLive
//
//  Created by yicheng on 2024/5/25.
//

import AVKit
import Kingfisher

class BVideoInfoPlugin: NSObject, CommonPlayerPlugin {
    let title: String?
    let subTitle: String?
    let desp: String?
    let pic: URL?
    let viewPoints: [PlayerInfo.ViewPoint]?
    private var qualityBadge: String?
    private weak var currentPlayer: AVPlayer?
    private var metadataTask: Task<Void, Never>?
    private var chaptersTask: Task<Void, Never>?

    deinit {
        metadataTask?.cancel()
        chaptersTask?.cancel()
    }

    private var composedSubTitle: String? {
        guard let badge = qualityBadge, !badge.isEmpty else { return subTitle }
        if let subTitle, !subTitle.isEmpty {
            return "\(subTitle) · \(badge)"
        }
        return badge
    }

    init(title: String?,
         subTitle: String?,
         desp: String?,
         pic: URL?,
         viewPoints: [PlayerInfo.ViewPoint]?,
         qualityBadge: String? = nil)
    {
        self.title = title
        self.subTitle = subTitle
        self.desp = desp
        self.pic = pic
        self.viewPoints = viewPoints
        self.qualityBadge = qualityBadge
    }

    func updateQualityBadge(_ badge: String?) {
        guard badge != qualityBadge else { return }
        qualityBadge = badge
        guard let player = currentPlayer else { return }
        updateMetadata(player: player)
    }

    private func updateMetadata(player: AVPlayer) {
        metadataTask?.cancel()
        let updatedSubTitle = composedSubTitle
        metadataTask = Task { [title, desp, pic] in
            guard !Task.isCancelled else { return }
            await AVPlayerMetaUtils.setPlayerInfo(title: title, subTitle: updatedSubTitle, desp: desp, pic: pic, player: player)
        }
    }

    func playerWillStart(player: AVPlayer) {
        currentPlayer = player
        updateMetadata(player: player)
        chaptersTask?.cancel()
        guard let viewPoints, !viewPoints.isEmpty, let item = player.currentItem else { return }
        chaptersTask = Task { [weak player, weak item] in
            let metas = await Self.chapterMetadata(viewPoints: viewPoints)
            guard !Task.isCancelled, let player, let item else { return }
            await MainActor.run {
                guard !Task.isCancelled, player.currentItem === item else { return }
                item.navigationMarkerGroups = [AVNavigationMarkersGroup(title: nil, timedNavigationMarkers: metas)]
            }
        }
    }

    func playerDidCleanUp(player: AVPlayer) {
        guard currentPlayer === player else { return }
        metadataTask?.cancel()
        chaptersTask?.cancel()
        currentPlayer = nil
    }

    // PlayerInfo is shared with the context cache. Keep chapter artwork local
    // to this item, with at most four image decodes in flight.
    private static func chapterMetadata(viewPoints: [PlayerInfo.ViewPoint]) async -> [AVTimedMetadataGroup] {
        var images = [Int: Data]()
        await withTaskGroup(of: (Int, Data?).self) { group in
            var pending = 0
            for (index, point) in viewPoints.enumerated() {
                guard !Task.isCancelled else { return }
                guard let pic = point.imgUrl?.addSchemeIfNeed() else { continue }
                if pending == 4, let (finished, data) = await group.next() {
                    images[finished] = data
                    pending -= 1
                }
                pending += 1
                group.addTask {
                    guard !Task.isCancelled else { return (index, nil) }
                    let result = try? await KingfisherManager.shared.retrieveImage(
                        with: Kingfisher.KF.ImageResource(downloadURL: pic),
                        options: [
                            .onlyLoadFirstFrame,
                            .processor(DownsamplingImageProcessor(size: CGSize(width: 320, height: 180))),
                        ]
                    )
                    return (index, Task.isCancelled ? nil : result?.image.pngData())
                }
            }
            for await (index, data) in group {
                images[index] = data
            }
        }

        guard !Task.isCancelled else { return [] }
        return viewPoints.enumerated().compactMap { index, point in
            convertTimedMetadataGroup(viewPoint: point, imageData: images[index])
        }
    }

    private static func convertTimedMetadataGroup(viewPoint: PlayerInfo.ViewPoint, imageData: Data?) -> AVTimedMetadataGroup? {
        let mapping: [AVMetadataIdentifier: Any?] = [
            .commonIdentifierTitle: viewPoint.content,
        ]
        var metadatas = mapping.compactMap { AVPlayerMetaUtils.createMetadataItem(for: $0, value: $1) }
        let timescale: Int32 = 600
        let cmStartTime = CMTimeMakeWithSeconds(viewPoint.from, preferredTimescale: timescale)
        let cmEndTime = CMTimeMakeWithSeconds(viewPoint.to, preferredTimescale: timescale)
        guard cmStartTime.isNumeric, cmEndTime.isNumeric, cmStartTime >= .zero, cmEndTime > cmStartTime else { return nil }
        let timeRange = CMTimeRangeFromTimeToTime(start: cmStartTime, end: cmEndTime)
        if let imageData,
           let item = AVPlayerMetaUtils.createMetadataItem(for: .commonIdentifierArtwork, value: imageData)
        {
            metadatas.append(item)
        }

        return AVTimedMetadataGroup(items: metadatas, timeRange: timeRange)
    }
}

extension KingfisherManager {
    func retrieveImage(with resource: Resource,
                       options: KingfisherOptionsInfo? = nil) async throws -> RetrieveImageResult
    {
        try await withCheckedThrowingContinuation { conf in
            retrieveImage(with: resource, options: options) { result in
                switch result {
                case let .success(result):
                    conf.resume(returning: result)
                case let .failure(err):
                    conf.resume(throwing: err)
                }
            }
        }
    }
}
