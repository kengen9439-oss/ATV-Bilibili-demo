//
//  URLPlayPlugin.swift
//  BilibiliLive
//
//  Created by yicheng on 2024/6/6.
//

import AVKit
import Foundation

class URLPlayPlugin: NSObject {
    var onPlayFail: (() -> Void)?
    var onCleanUp: (() -> Void)?

    private weak var playerVC: AVPlayerViewController?
    private weak var failedPlayer: AVPlayer?
    private var startupTask: Task<Void, Never>?
    private let referer: String
    private let isLive: Bool
    private var currentUrl: String?

    init(referer: String = "", isLive: Bool = false) {
        self.referer = referer
        self.isLive = isLive
    }

    func play(urlString: String) {
        startupTask?.cancel()
        currentUrl = urlString
        guard let playerVC else { return }
        guard let url = URL(string: urlString), let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http", url.host?.isEmpty == false else {
            onPlayFail?()
            return
        }
        let headers: [String: String] = [
            "User-Agent": Keys.userAgent,
            "Referer": referer,
        ]
        let asset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
        let playerItem = AVPlayerItem(asset: asset)
        let player = AVPlayer(playerItem: playerItem)
        player.automaticallyWaitsToMinimizeStalling = !isLive
        playerVC.player = player
        guard isLive else { return }
        startupTask = Task { @MainActor [weak self, weak player] in
            try? await Task.sleep(nanoseconds: 20_000_000_000)
            guard !Task.isCancelled, let player, player.timeControlStatus != .playing else { return }
            self?.playerDidFail(player: player)
        }
    }
}

extension URLPlayPlugin: CommonPlayerPlugin {
    func playerDidLoad(playerVC: AVPlayerViewController) {
        self.playerVC = playerVC
        playerVC.requiresLinearPlayback = isLive
        playerVC.player = nil
        if let currentUrl {
            play(urlString: currentUrl)
        }
    }

    func playerDidFail(player: AVPlayer) {
        guard playerVC?.player === player, failedPlayer !== player else { return }
        failedPlayer = player
        startupTask?.cancel()
        onPlayFail?()
    }

    func playerDidStart(player: AVPlayer) {
        startupTask?.cancel()
    }

    func playerDidStall(player: AVPlayer) {
        if isLive, player.timeControlStatus != .playing {
            playerDidFail(player: player)
        }
    }

    func playerDidPause(player: AVPlayer) {
        if isLive, player.currentItem?.status == .failed || player.currentItem?.isPlaybackBufferEmpty == true {
            playerDidFail(player: player)
        }
    }

    func playerDidCleanUp(player: AVPlayer) {
        startupTask?.cancel()
        startupTask = nil
    }

    func playerWillCleanUp(playerVC: AVPlayerViewController) {
        startupTask?.cancel()
        startupTask = nil
        self.playerVC = nil
        currentUrl = nil
        onCleanUp?()
    }
}
