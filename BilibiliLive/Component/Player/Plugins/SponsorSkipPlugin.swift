//
//  SponsorSkipPlugin.swift
//  BilibiliLive
//
//  Created by yicheng on 2/11/2024.
//

import AVKit

class SponsorSkipPlugin: NSObject, CommonPlayerPlugin {
    private var clipInfos: [SponsorBlockRequest.SkipSegment]?
    private let bvid: String
    private let duration: Double
    private var observers = [Any]()
    private weak var playerVC: AVPlayerViewController?

    private weak var observedPlayer: AVPlayer?
    private var loadTask: Task<Void, Never>?
    private var generation = 0

    init(bvid: String, duration: Int) {
        self.bvid = bvid
        self.duration = Double(duration)
    }

    private func loadClipsIfNeeded() {
        guard loadTask == nil, clipInfos == nil else { return }
        let requestGeneration = generation
        loadTask = Task { @MainActor [weak self, bvid] in
            do {
                let clips = try await SponsorBlockRequest.getSkipSegments(bvid: bvid)
                guard let self, !Task.isCancelled, self.generation == requestGeneration else { return }
                self.loadTask = nil
                self.clipInfos = clips.filter { abs(self.duration - $0.videoDuration) < 4 }
                if let player = self.observedPlayer, self.playerVC?.player === player {
                    self.sendClipToPlayer(player: player)
                }
            } catch {
                guard let self, !Task.isCancelled, self.generation == requestGeneration else { return }
                self.loadTask = nil
                Logger.debug("[SponsorBlockRequest] \(error.localizedDescription)")
            }
        }
    }

    private func sendClipToPlayer(player: AVPlayer) {
        removeObservers()
        observedPlayer = player
        guard let clipInfos else { return }
        let currentGeneration = generation
        for clip in clipInfos {
            let start: CMTime
            let end: CMTime

            let buttonText: String
            let autoSkip = Settings.enableSponsorBlock == .jump
            if autoSkip {
                start = CMTime(seconds: clip.start - 5, preferredTimescale: 1)
                end = CMTime(seconds: clip.start, preferredTimescale: 1)
                buttonText = "取消跳过广告"
            } else {
                start = CMTime(seconds: clip.start, preferredTimescale: 1)
                end = CMTime(seconds: clip.end - 1, preferredTimescale: 1)
                buttonText = "跳过广告"
            }

            let skipAction = { [weak player, weak self] in
                guard let self, let player, self.generation == currentGeneration, self.observedPlayer === player else { return }
                let tolerance = CMTime(seconds: 1, preferredTimescale: 1)
                player.seek(to: CMTime(seconds: Double(clip.end), preferredTimescale: 1), toleranceBefore: tolerance, toleranceAfter: tolerance)
                self.playerVC?.contextualActions = []
            }

            let startObserver = player.addBoundaryTimeObserver(forTimes: [NSValue(time: start)], queue: .main) {
                [weak self, weak player] in
                guard let self, let player, self.generation == currentGeneration, self.observedPlayer === player else { return }
                let action: UIAction
                let identifier = UIAction.Identifier(clip.UUID)
                if autoSkip {
                    action = UIAction(title: buttonText, identifier: identifier) { [weak self, weak player] _ in
                        guard let self, let player, self.generation == currentGeneration, self.observedPlayer === player else { return }
                        self.playerVC?.contextualActions = []
                    }
                } else {
                    action = UIAction(title: buttonText, identifier: identifier) { _ in skipAction() }
                }
                playerVC?.contextualActions = [action]
            }
            observers.append(startObserver)

            let endObserver = player.addBoundaryTimeObserver(forTimes: [NSValue(time: end)], queue: .main) {
                [weak self, weak player] in
                guard let self, let player, self.generation == currentGeneration, self.observedPlayer === player,
                      self.playerVC?.contextualActions.first?.identifier.rawValue == clip.UUID else { return }
                if autoSkip { skipAction() }
                playerVC?.contextualActions = []
            }
            observers.append(endObserver)
        }
    }

    func playerDidLoad(playerVC: AVPlayerViewController) {
        self.playerVC = playerVC
        loadClipsIfNeeded()
    }

    func playerWillStart(player: AVPlayer) {
        sendClipToPlayer(player: player)
        loadClipsIfNeeded()
    }

    private func removeObservers() {
        for observer in observers {
            observedPlayer?.removeTimeObserver(observer)
        }
        observers.removeAll()
        observedPlayer = nil
        if let id = playerVC?.contextualActions.first?.identifier.rawValue,
           clipInfos?.contains(where: { $0.UUID == id }) == true {
            playerVC?.contextualActions = []
        }
    }

    private func cleanUp() {
        generation &+= 1
        loadTask?.cancel()
        loadTask = nil
        removeObservers()
    }

    func playerWillCleanUp(playerVC: AVPlayerViewController) {
        cleanUp()
        self.playerVC = nil
    }

    func playerDidCleanUp(player: AVPlayer) {
        cleanUp()
    }
}
