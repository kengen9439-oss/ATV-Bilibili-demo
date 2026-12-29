//
//  BUpnpPlugin.swift
//  BilibiliLive
//
//  Created by yicheng on 2024/5/25.
//

import AVKit
import Foundation

class BUpnpPlugin: NSObject, CommonPlayerPlugin {
    let duration: Int?
    private let progressQueue = DispatchQueue(label: "com.bilibililive.upnp.progress", qos: .utility)
    private weak var observedPlayer: AVPlayer?
    private var progressObserver: Any?

    init(duration: Int?) {
        self.duration = duration
    }

    func pause() {
        observedPlayer?.pause()
    }

    func resume() {
        observedPlayer?.play()
    }

    func seek(to time: TimeInterval) {
        observedPlayer?.seek(to: CMTime(seconds: time, preferredTimescale: 1), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func playerWillStart(player: AVPlayer) {
        removeProgressObserver()
        BiliBiliUpnpDMR.shared.currentPlugin = self
        observedPlayer = player
        guard let duration else { return }
        progressObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 5, preferredTimescale: 1), queue: progressQueue) { [weak self, weak player] time in
            guard time.seconds.isFinite else { return }
            DispatchQueue.main.async { [weak self, weak player] in
                guard let self, let player, self.observedPlayer === player, BiliBiliUpnpDMR.shared.currentPlugin === self else { return }
                BiliBiliUpnpDMR.shared.sendProgress(duration: duration, current: Int(time.seconds))
            }
        }
    }

    func playerDidStart(player: AVPlayer) {
        DispatchQueue.main.async {
            BiliBiliUpnpDMR.shared.sendStatus(status: .playing)
        }
    }

    func playerDidPause(player: AVPlayer) {
        DispatchQueue.main.async {
            BiliBiliUpnpDMR.shared.sendStatus(status: .paused)
        }
    }

    func playerDidEnd(player: AVPlayer) {
        DispatchQueue.main.async {
            BiliBiliUpnpDMR.shared.sendStatus(status: .end)
        }
    }

    func playerDidFail(player: AVPlayer) {
        DispatchQueue.main.async {
            BiliBiliUpnpDMR.shared.sendStatus(status: .stop)
        }
    }

    private func removeProgressObserver() {
        if let progressObserver {
            observedPlayer?.removeTimeObserver(progressObserver)
        }
        progressObserver = nil
        observedPlayer = nil
    }

    private func cleanUp() {
        removeProgressObserver()
        guard BiliBiliUpnpDMR.shared.currentPlugin === self else { return }
        BiliBiliUpnpDMR.shared.currentPlugin = nil
        DispatchQueue.main.async {
            guard BiliBiliUpnpDMR.shared.currentPlugin == nil else { return }
            BiliBiliUpnpDMR.shared.sendStatus(status: .stop)
        }
    }

    func playerWillCleanUp(playerVC: AVPlayerViewController) {
        cleanUp()
    }

    func playerDidCleanUp(player: AVPlayer) {
        cleanUp()
    }
}
