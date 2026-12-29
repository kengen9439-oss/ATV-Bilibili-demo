//
//  BVideoClipsPlugin.swift
//  BilibiliLive
//
//  Created by yicheng on 2024/5/25.
//

import AVKit

class BVideoClipsPlugin: NSObject, CommonPlayerPlugin {
    let clipInfos: [VideoPlayURLInfo.ClipInfo]

    private var observers = [Any]()
    private weak var playerVC: AVPlayerViewController?
    private weak var observedPlayer: AVPlayer?
    private var activeActionID: UIAction.Identifier?
    private var skippedClips = Set<Int>()

    init(clipInfos: [VideoPlayURLInfo.ClipInfo]) {
        self.clipInfos = clipInfos
    }

    func playerDidLoad(playerVC: AVPlayerViewController) {
        self.playerVC = playerVC
    }

    func playerWillStart(player: AVPlayer) {
        removeObservers()
        observedPlayer = player
        for (index, clip) in clipInfos.enumerated() {
            guard clip.start.isFinite, clip.end.isFinite, clip.start >= 0, clip.end > clip.start else { continue }
            let start = CMTime(seconds: clip.start, preferredTimescale: 1)
            let end = CMTime(seconds: clip.end, preferredTimescale: 1)
            guard start.isNumeric, end.isNumeric, end > start else { continue }
            let id = UIAction.Identifier("video.clip.\(index)")
            let startObserver = player.addBoundaryTimeObserver(forTimes: [NSValue(time: start)], queue: .main) {
                [weak player, weak self] in
                guard let self, let player, self.observedPlayer === player else { return }
                let skip = { [weak self, weak player] in
                    guard let self, let player, self.observedPlayer === player else { return }
                    self.skippedClips.insert(index)
                    let tolerance = CMTime(seconds: 1, preferredTimescale: 1)
                    player.seek(to: end, toleranceBefore: tolerance, toleranceAfter: tolerance)
                    self.clearAction(id)
                }
                if !self.skippedClips.contains(index), Settings.autoSkip {
                    skip()
                } else {
                    let action = UIAction(title: clip.customText, identifier: id) { _ in skip() }
                    self.activeActionID = id
                    self.playerVC?.contextualActions = [action]
                }
            }
            observers.append(startObserver)

            let endObserver = player.addBoundaryTimeObserver(forTimes: [NSValue(time: end)], queue: .main) {
                [weak self, weak player] in
                guard let self, let player, self.observedPlayer === player else { return }
                self.clearAction(id)
            }
            observers.append(endObserver)
        }
    }

    private func clearAction(_ id: UIAction.Identifier) {
        guard activeActionID == id else { return }
        if playerVC?.contextualActions.first?.identifier == id {
            playerVC?.contextualActions = []
        }
        activeActionID = nil
    }

    private func removeObservers() {
        for observer in observers {
            observedPlayer?.removeTimeObserver(observer)
        }
        observers.removeAll()
        observedPlayer = nil
        if let activeActionID { clearAction(activeActionID) }
    }

    func playerWillCleanUp(playerVC: AVPlayerViewController) {
        removeObservers()
        self.playerVC = nil
    }

    func playerDidCleanUp(player: AVPlayer) {
        if observedPlayer === player { removeObservers() }
    }
}
