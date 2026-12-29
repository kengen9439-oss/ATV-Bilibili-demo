//
//  SpeedChangerPlugin.swift
//  BilibiliLive
//
//  Created by yicheng on 2024/5/25.
//

import AVKit
import Combine
import SnapKit

class SpeedChangerPlugin: NSObject, CommonPlayerPlugin {
    private var notifyContainer: UIVisualEffectView?
    private var notifyView: UILabel?
    private weak var containerView: UIView?
    private weak var player: AVPlayer?
    private weak var playerVC: AVPlayerViewController?
    private var hasShownSpeedNotification = false

    @Published private(set) var currentPlaySpeed: PlaySpeed = .default

    func addViewToPlayerOverlay(container: UIView) {
        containerView = container
    }

    private func fadeOutNotifyView() {
        guard let glass = notifyContainer else { return }
        UIView.animate(withDuration: 1.0, animations: {
            glass.alpha = 0
        }) { [weak self] _ in
            glass.removeFromSuperview()
            guard let self, self.notifyContainer === glass else { return }
            self.notifyContainer = nil
            self.notifyView = nil
        }
    }

    private func clearNotification() {
        notifyContainer?.layer.removeAllAnimations()
        notifyContainer?.removeFromSuperview()
        notifyContainer = nil
        notifyView = nil
    }

    func playerDidCleanUp(player: AVPlayer) {
        clearNotification()
        self.player = nil
    }

    func playerWillCleanUp(playerVC: AVPlayerViewController) {
        clearNotification()
        self.playerVC = nil
        containerView = nil
        hasShownSpeedNotification = false
    }

    func playerDidLoad(playerVC: AVPlayerViewController) {
        self.playerVC = playerVC

        currentPlaySpeed = Settings.mediaPlayerSpeed
    }

    func playerDidChange(player: AVPlayer) {
        self.player = player
    }

    func playerWillStart(player: AVPlayer) {
        playerVC?.selectSpeed(AVPlaybackSpeed(rate: currentPlaySpeed.value, localizedName: currentPlaySpeed.name))
    }

    func playerDidStart(player: AVPlayer) {
        guard !hasShownSpeedNotification else { return }
        hasShownSpeedNotification = true

        // 只有在速度不为默认值1时才显示提示
        guard currentPlaySpeed != .default, let containerView else { return }

        if notifyContainer == nil {
            let glass = BLTheme.makeGlassView(cornerRadius: 18,
                                              tint: BLTheme.glassTintHUD,
                                              borderColor: UIColor(white: 1.0, alpha: 0.24),
                                              forceDark: true)
            glass.isUserInteractionEnabled = false
            let label = UILabel()
            label.backgroundColor = .clear
            label.textColor = .white
            label.numberOfLines = 0
            label.font = UIFont.systemFont(ofSize: 26, weight: .medium)
            label.textAlignment = .center
            glass.contentView.addSubview(label)
            label.snp.makeConstraints { make in
                make.edges.equalToSuperview().inset(UIEdgeInsets(top: 16, left: 32, bottom: 16, right: 32))
            }
            containerView.addSubview(glass)
            glass.snp.makeConstraints { make in
                make.center.equalToSuperview()
            }
            notifyContainer = glass
            notifyView = label
        }
        notifyContainer?.alpha = 1.0
        notifyContainer?.isHidden = false
        notifyView?.text = "播放速度设置为 \(currentPlaySpeed.name)"

        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self, weak glass = notifyContainer] in
            guard let self, let glass, self.notifyContainer === glass else { return }
            self.fadeOutNotifyView()
        }
    }

    func addMenuItems(current: inout [UIMenuElement]) -> [UIMenuElement] {
        let gearImage = UIImage(systemName: "gearshape")

        let speedActions = PlaySpeed.blDefaults.map { playSpeed in
            UIAction(title: playSpeed.name, state: currentPlaySpeed == playSpeed ? .on : .off) {
                [weak self] _ in
                guard let self else { return }
                player?.currentItem?.audioTimePitchAlgorithm = .timeDomain
                playerVC?.selectSpeed(AVPlaybackSpeed(rate: playSpeed.value, localizedName: playSpeed.name))
                currentPlaySpeed = playSpeed
            }
        }
        let playSpeedMenu = UIMenu(title: "播放速度", options: [.displayInline, .singleSelection], children: speedActions)
        let menu = UIMenu(title: "播放设置", image: gearImage, identifier: UIMenu.Identifier(rawValue: "setting"), children: [playSpeedMenu])
        return [menu]
    }
}

struct PlaySpeed: Codable {
    var name: String
    var value: Float
}

extension PlaySpeed: Equatable {
    static let `default` = PlaySpeed(name: "1X", value: 1)

    static let blDefaults = [
        PlaySpeed(name: "0.5X", value: 0.5),
        PlaySpeed(name: "0.75X", value: 0.75),
        PlaySpeed(name: "1X", value: 1),
        PlaySpeed(name: "1.25X", value: 1.25),
        PlaySpeed(name: "1.5X", value: 1.5),
        PlaySpeed(name: "1.75X", value: 1.75),
        PlaySpeed(name: "2X", value: 2),
    ]
}
