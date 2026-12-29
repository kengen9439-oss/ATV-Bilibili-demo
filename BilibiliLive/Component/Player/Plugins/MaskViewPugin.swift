//
//  MaskViewPugin.swift
//  BilibiliLive
//
//  Created by yicheng on 2024/5/25.
//

import AVKit
import UIKit

// Playback needs an explicit "no frame" result so the previous mask can be removed.
protocol PlaybackMaskProvider: MaskProvider {
    func getMaskIfAvailable(for time: CMTime, frame: CGRect, onGet: @escaping (CALayer?) -> Void)
    func cancel()
}

extension PlaybackMaskProvider {
    func getMask(for time: CMTime, frame: CGRect, onGet: @escaping (CALayer) -> Void) {
        getMaskIfAvailable(for: time, frame: frame) { layer in
            if let layer { onGet(layer) }
        }
    }
}

class MaskViewPugin: NSObject, CommonPlayerPlugin {
    private weak var maskView: UIView?
    private let maskProvider: PlaybackMaskProvider
    private weak var observedPlayer: AVPlayer?
    private weak var outputItem: AVPlayerItem?
    private var observer: Any?
    private var videoOutput: AVPlayerItemVideoOutput?

    init(maskView: UIView, maskProvider: PlaybackMaskProvider) {
        self.maskView = maskView
        self.maskProvider = maskProvider
    }

    func playerDidLoad(playerVC: AVPlayerViewController) {
        // Live plugins can be installed after playback has already started.
        if let player = playerVC.player { playerDidChange(player: player) }
    }

    private func shouldMask(_ view: UIView) -> Bool {
        Settings.danmuMask && Defaults.shared.showDanmu && !view.isHidden &&
            !view.bounds.isEmpty && (view as? DanmakuView)?.activeDanmakuCount != 0
    }

    func playerDidChange(player: AVPlayer) {
        cleanUp()
        observedPlayer = player
        let timePerFrame = CMTime(value: 1, timescale: CMTimeScale(maskProvider.preferFPS()))
        observer = player.addPeriodicTimeObserver(forInterval: timePerFrame, queue: .main) {
            [weak self, weak player] time in
            guard let self, let player, self.observedPlayer === player, let maskView = self.maskView else { return }
            guard self.shouldMask(maskView) else {
                if maskView.layer.mask != nil { maskView.layer.mask = nil }
                if self.videoOutput != nil { self.removeOutput() }
                return
            }
            if self.maskProvider.needVideoOutput() {
                self.setUpOutput(player: player)
            }
            self.maskProvider.getMaskIfAvailable(for: time, frame: maskView.bounds) {
                [weak self, weak maskView, weak player] maskLayer in
                guard let self, let player, self.observedPlayer === player, let maskView else { return }
                // Vision may finish after a seek, a toggle, or the last cell's exit.
                let stale = self.maskProvider.needVideoOutput() && abs(player.currentTime().seconds - time.seconds) > 1
                let layer = !stale && self.shouldMask(maskView) ? maskLayer : nil
                if maskView.layer.mask !== layer {
                    maskView.layer.mask = layer
                }
            }
        }
    }

    func playerWillCleanUp(playerVC: AVPlayerViewController) {
        cleanUp()
    }

    func playerDidCleanUp(player: AVPlayer) {
        cleanUp()
    }

    private func cleanUp() {
        if let observer { observedPlayer?.removeTimeObserver(observer) }
        observer = nil
        observedPlayer = nil
        removeOutput()
        maskView?.layer.mask = nil
        maskProvider.cancel()
    }

    private func removeOutput() {
        if let videoOutput, let outputItem, outputItem.outputs.contains(videoOutput) {
            outputItem.remove(videoOutput)
        }
        outputItem = nil
        videoOutput = nil
    }

    private func setUpOutput(player: AVPlayer) {
        guard let videoItem = player.currentItem, videoItem !== outputItem else { return }
        removeOutput()
        let pixelBuffAttributes = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        ]
        let videoOutput = AVPlayerItemVideoOutput(pixelBufferAttributes: pixelBuffAttributes)
        videoItem.add(videoOutput)
        outputItem = videoItem
        self.videoOutput = videoOutput
        maskProvider.setVideoOutout(ouput: videoOutput)
    }
}
