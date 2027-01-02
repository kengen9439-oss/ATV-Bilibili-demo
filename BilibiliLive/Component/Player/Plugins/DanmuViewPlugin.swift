//
//  DanmuViewPlugin.swift
//  BilibiliLive
//
//  Created by yicheng on 2024/5/23.
//

import AVKit
import Combine
import SnapKit
import UIKit

protocol DanmuProviderProtocol {
    var observerPlayerTime: Bool { get }
    var onSendTextModel: PassthroughSubject<DanmakuTextCellModel, Never> { get }
    var onSendTextModels: PassthroughSubject<[DanmakuTextCellModel], Never>? { get }
    func playerTimeChange(time: TimeInterval)
}

extension DanmuProviderProtocol {
    var onSendTextModels: PassthroughSubject<[DanmakuTextCellModel], Never>? { nil }
}

class DanmuViewPlugin: NSObject {
    let danMuView = DanmakuView()

    func setHighResolutionMode(_ isHighRes: Bool) {
        danMuView.maxActiveDanmakuCount = isHighRes ? 24 : 36
    }

    init(provider: DanmuProviderProtocol) {
        danmuProvider = provider
        super.init()
    }

    private func bindOverlay() {
        guard cancellable.isEmpty else { return }
        danMuView.isHidden = !Defaults.shared.showDanmu
        if let batches = danmuProvider.onSendTextModels {
            batches.receive(on: DispatchQueue.main)
                .sink { [weak self] models in
                    guard let self, !self.danMuView.isHidden else { return }
                    for model in models { self.shoot(model) }
                }.store(in: &cancellable)
        } else {
            danmuProvider.onSendTextModel
                .receive(on: DispatchQueue.main)
                .sink { [weak self] in self?.shoot($0) }
                .store(in: &cancellable)
        }

        Defaults.shared.$showDanmu
            .receive(on: DispatchQueue.main)
            .sink { [weak self] enabled in
                guard let self else { return }
                self.danMuView.isHidden = !enabled
                if enabled {
                    self.installTimeObserverIfNeeded()
                    if (self.currentPlayer?.rate ?? 0) > 0 { self.danMuView.play() }
                } else {
                    self.removeTimeObserver()
                    self.danMuView.pause()
                    self.danMuView.clean()
                    self.danMuView.purgePool()
                    self.danMuView.layer.mask = nil
                }
            }.store(in: &cancellable)
    }

    private let danmuProvider: DanmuProviderProtocol
    private let timeObserverQueue = DispatchQueue(label: "com.bilibililive.danmu.time", qos: .utility)
    private var timeObserver: Any?
    private var readyForObservation = false
    private weak var currentPlayer: AVPlayer? // 保存当前 player 的弱引用
    private weak var playerVC: AVPlayerViewController?
    private weak var containerView: UIView?
    private var toastView: UIVisualEffectView?
    private var toastLabel: UILabel?
    private var toastHideWorkItem: DispatchWorkItem?
    private var cancellable = Set<AnyCancellable>()

    private func shoot(_ model: DanmakuCellModel) {
        guard !danMuView.isHidden else { return }
        // 当显示区域小于1时,将底部弹幕转为浮动弹幕
        if danMuView.displayArea < 1, model.type == .bottom {
            if let shootModel = model as? DanmakuTextCellModel {
                shootModel.type = .floating
                danMuView.shoot(danmaku: shootModel)
                return
            }
        }

        danMuView.shoot(danmaku: model)
    }
}

extension DanmuViewPlugin: CommonPlayerPlugin {
    func playerDidChange(player: AVPlayer) {
        removeTimeObserver()
        readyForObservation = false
        currentPlayer = player
        // A quality or CDN change replaces the player but reuses the plugin.
        if danMuView.superview == nil, let container = playerVC?.contentOverlayView {
            addViewToPlayerOverlay(container: container)
        }
        danMuView.clean()
        danMuView.layer.mask = nil
    }

    func playerWillStart(player: AVPlayer) {
        removeTimeObserver()
        currentPlayer = player
        readyForObservation = true
        installTimeObserverIfNeeded()
    }

    private func removeTimeObserver() {
        if let timeObserver { currentPlayer?.removeTimeObserver(timeObserver) }
        timeObserver = nil
    }

    private func installTimeObserverIfNeeded() {
        guard readyForObservation, timeObserver == nil, danmuProvider.observerPlayerTime,
              !danMuView.isHidden, let player = currentPlayer else { return }
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 5),
                                                      queue: timeObserverQueue)
        { [weak self] time in
            self?.danmuProvider.playerTimeChange(time: time.seconds)
        }
    }

    func playerDidLoad(playerVC: AVPlayerViewController) {
        self.playerVC = playerVC
        // Live can finish starting before the WebSocket plugin is installed.
        if let player = playerVC.player {
            playerDidChange(player: player)
            if player.currentItem?.status == .readyToPlay { playerWillStart(player: player) }
            if player.timeControlStatus == .playing { playerDidStart(player: player) }
        }
    }

    func playerWillCleanUp(playerVC: AVPlayerViewController) {
        cleanUpOverlay()
        self.playerVC = nil
    }

    func playerDidCleanUp(player: AVPlayer) {
        cleanUpOverlay()
    }

    private func cleanUpOverlay() {
        removeTimeObserver()
        readyForObservation = false
        currentPlayer = nil
        cancellable.removeAll()
        toastHideWorkItem?.cancel()
        toastHideWorkItem = nil
        removeToast()
        danMuView.stop()
        danMuView.clean()
        danMuView.purgePool()
        danMuView.layer.mask = nil
        danMuView.removeFromSuperview()
        containerView = nil
    }

    private func removeToast() {
        toastView?.removeFromSuperview()
        toastView = nil
        toastLabel = nil
    }

    func addViewToPlayerOverlay(container: UIView) {
        bindOverlay()
        containerView = container
        container.addSubview(danMuView)
        danMuView.isUserInteractionEnabled = false
        danMuView.makeConstraintsToBindToSuperview()
        danMuView.setNeedsLayout()
        danMuView.layoutIfNeeded()
        danMuView.paddingTop = 5
        danMuView.trackHeight = 50
        danMuView.displayArea = Settings.danmuArea.percent
        danMuView.recaculateTracks()
    }

    func playerDidStart(player: AVPlayer) {
        guard !danMuView.isHidden else { return }
        danMuView.play()
    }

    func playerDidPause(player: AVPlayer) {
        danMuView.pause()
    }

    private func refreshPlayerMenus() {
        (playerVC?.parent as? CommonPlayerViewController)?.updateMenus()
    }

    private func showToast(_ text: String) {
        guard let containerView else { return }
        if toastView == nil {
            let glass = BLTheme.makeGlassView(cornerRadius: 18,
                                              tint: BLTheme.glassTintHUD,
                                              borderColor: BLTheme.accentColor.withAlphaComponent(0.65),
                                              forceDark: true)
            glass.isUserInteractionEnabled = false
            glass.alpha = 0
            let label = UILabel()
            label.font = .systemFont(ofSize: 26, weight: .semibold)
            label.textColor = .white
            label.textAlignment = .center
            glass.contentView.addSubview(label)
            label.snp.makeConstraints { make in
                make.edges.equalToSuperview().inset(UIEdgeInsets(top: 14, left: 28, bottom: 14, right: 28))
            }
            containerView.addSubview(glass)
            glass.snp.makeConstraints { make in
                make.centerX.equalToSuperview()
                make.top.equalToSuperview().offset(48)
            }
            toastView = glass
            toastLabel = label
        }

        toastHideWorkItem?.cancel()
        toastView?.layer.borderColor = BLTheme.accentColor.withAlphaComponent(0.65).cgColor
        toastLabel?.text = text
        toastView?.isHidden = false
        UIView.animate(withDuration: 0.18) {
            self.toastView?.alpha = 1
        }

        let workItem = DispatchWorkItem { [weak self] in
            guard let toast = self?.toastView else { return }
            UIView.animate(withDuration: 0.25, animations: {
                toast.alpha = 0
            }, completion: { [weak self] finished in
                guard finished, self?.toastView === toast, toast.alpha == 0 else { return }
                self?.removeToast()
                self?.toastHideWorkItem = nil
            })
        }
        toastHideWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.3, execute: workItem)
    }

    func addMenuItems(current: inout [UIMenuElement]) -> [UIMenuElement] {
        let isDanmuOn = Defaults.shared.showDanmu
        let danmuAction = UIAction(title: isDanmuOn ? "弹幕：已开" : "弹幕：已关",
                                   image: BLPlayerIconFactory.danmakuIcon(enabled: isDanmuOn),
                                   state: isDanmuOn ? .on : .off)
        { [weak self] _ in
            Defaults.shared.showDanmu.toggle()
            let nowOn = Defaults.shared.showDanmu
            self?.refreshPlayerMenus()
            self?.showToast(nowOn ? "弹幕已开启" : "弹幕已关闭")
        }

        let areaMenu = UIMenu(title: "显示区域：\(Settings.danmuArea.title)",
                              image: UIImage(systemName: "rectangle.split.1x2"),
                              children: DanmuArea.allCases.map { area in
                                  UIAction(title: area.title, state: area == Settings.danmuArea ? .on : .off) { [weak self] _ in
                                      Settings.danmuArea = area
                                      self?.danMuView.displayArea = area.percent
                                      self?.danMuView.recaculateTracks()
                                      self?.refreshPlayerMenus()
                                      self?.showToast("弹幕区域：\(area.title)")
                                  }
                              })

        let sizeMenu = UIMenu(title: "弹幕字号：\(Settings.danmuSize.title)",
                              image: UIImage(systemName: "textformat.size"),
                              children: DanmuSize.allCases.map { size in
                                  UIAction(title: size.title, state: size == Settings.danmuSize ? .on : .off) { [weak self] _ in
                                      Settings.danmuSize = size
                                      self?.refreshPlayerMenus()
                                      self?.showToast("弹幕字号：\(size.title)")
                                  }
                              })

        let alphaChoices: [DanmuAlpha] = [.alpha_10, .alpha_09, .alpha_08, .alpha_07, .alpha_05, .alpha_03]
        let currentAlphaPercent = Int((Settings.danmuAlpha.rawValue * 100).rounded())
        let alphaMenu = UIMenu(title: "透明度：\(currentAlphaPercent)%",
                               image: UIImage(systemName: "circle.lefthalf.filled"),
                               children: alphaChoices.map { alpha in
                                   let pct = Int((alpha.rawValue * 100).rounded())
                                   return UIAction(title: "\(pct)%", state: alpha == Settings.danmuAlpha ? .on : .off) { [weak self] _ in
                                       Settings.danmuAlpha = alpha
                                       self?.refreshPlayerMenus()
                                       self?.showToast("弹幕透明度：\(pct)%")
                                   }
                               })

        let speedOptions: [(Double, String)] = [(4, "快速 (4秒)"), (6, "适中 (6秒)"), (8, "慢速 (8秒)")]
        let currentSpeedTitle = speedOptions.first(where: { $0.0 == Settings.danmuDuration })?.1 ?? "\(Int(Settings.danmuDuration))秒"
        let danmuDurationMenu = UIMenu(title: "滚动速度：\(currentSpeedTitle)",
                                       image: UIImage(systemName: "speedometer"),
                                       children: speedOptions.map { dur, title in
                                           UIAction(title: title, state: dur == Settings.danmuDuration ? .on : .off) { [weak self] _ in
                                               Settings.danmuDuration = dur
                                               self?.refreshPlayerMenus()
                                               self?.showToast("弹幕速度：\(title)")
                                           }
                                       })

        let danmuAILevelMenu = UIMenu(title: "屏蔽等级：\(Settings.danmuAILevel) 级",
                                      image: UIImage(systemName: "line.3.horizontal.decrease.circle"),
                                      children: [Int32](1...10).map { level in
                                          UIAction(title: "\(level) 级", state: level == Settings.danmuAILevel ? .on : .off) { [weak self] _ in
                                              Settings.danmuAILevel = level
                                              self?.refreshPlayerMenus()
                                              self?.showToast("弹幕屏蔽等级：\(level) 级")
                                          }
                                      })

        let maskToggle = UIAction(title: "智能防挡弹幕",
                                  image: UIImage(systemName: "person.crop.rectangle"),
                                  state: Settings.danmuMask ? .on : .off)
        { [weak self] _ in
            Settings.danmuMask.toggle()
            if !Settings.danmuMask { self?.danMuView.layer.mask = nil }
            self?.refreshPlayerMenus()
            self?.showToast(Settings.danmuMask ? "防挡弹幕已开启（下个视频生效）" : "防挡弹幕已关闭")
        }

        let removeDupToggle = UIAction(title: "过滤重复弹幕",
                                       image: UIImage(systemName: "sparkles"),
                                       state: Settings.enableDanmuRemoveDup ? .on : .off)
        { [weak self] _ in
            Settings.enableDanmuRemoveDup.toggle()
            self?.refreshPlayerMenus()
            self?.showToast(Settings.enableDanmuRemoveDup ? "重复弹幕过滤已开启" : "重复弹幕过滤已关闭")
        }

        let extraToggles = UIMenu(title: "显示增强", options: [.displayInline], children: [maskToggle, removeDupToggle])
        let summarySubtitle = "\(Settings.danmuArea.title) · \(Settings.danmuSize.title) · \(currentAlphaPercent)%"
        let danmuSettingMenu = UIMenu(title: "弹幕设置",
                                      subtitle: summarySubtitle,
                                      image: UIImage(systemName: "slider.horizontal.3"),
                                      children: [areaMenu, sizeMenu, alphaMenu, danmuDurationMenu, danmuAILevelMenu, extraToggles])

        return [danmuAction, danmuSettingMenu]
    }
}
