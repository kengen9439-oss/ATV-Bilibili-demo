//
//  CommonPlayerViewController.swift
//  BilibiliLive
//
//  Created by yicheng on 2024/5/23.
//

import AVKit
import SnapKit
import UIKit

class CommonPlayerViewController: UIViewController {
    private let playerVC = AVPlayerViewController()
    private var activePlugins = [CommonPlayerPlugin]()
    private var observations = Set<NSKeyValueObservation>()
    private var rateObserver: NSKeyValueObservation?
    private var statusObserver: NSKeyValueObservation?
    private var readyHandledItemID: ObjectIdentifier?
    private var failedHandledItemID: ObjectIdentifier?
    private var didNotifyPlaying = false
    private var timeControlStatusObserver: NSKeyValueObservation?
    private var playToEndObserver: Any?
    private var playbackStalledObserver: Any?
    private var hasShownFirstPlayback = false
    private var initialLoadingOverlay: UIView?
    private var initialLoadingSpinner: UIActivityIndicatorView?
    private var isEnd = false
    private var isRestoringFromPip = false
    private var isTransportBarVisible = false
    private var compositorKeepAliveView: UIVisualEffectView?
    private var compositorKeepAliveLabel: UILabel?
    private var compositorKeepAliveTimer: Timer?
    private var compositorKeepAliveTick = false

    var isPictureInPictureRunning: Bool {
        PipRecorder.shared.playingPipViewController.contains { $0 === self }
    }

    var isPlayingWithHiddenTransportBar: Bool {
        playerVC.player?.timeControlStatus == .playing &&
            !isTransportBarVisible &&
            !isPictureInPictureRunning
    }

    /// 新 AVPlayerItem ready 后是否自动 play。换 CDN host 等场景可临时关掉，由调用方按用户暂停状态决定是否续播。
    var autoPlayWhenReady = true
    private(set) var isPlaybackSuspended = false
    var showsPlaybackControls = true
    var allowsPictureInPicturePlayback = true

    deinit {
        if let playToEndObserver { NotificationCenter.default.removeObserver(playToEndObserver) }
        if let playbackStalledObserver { NotificationCenter.default.removeObserver(playbackStalledObserver) }
        // The last owner can be a background task. Never capture a deinitializing controller.
        let keepAliveTimer = compositorKeepAliveTimer
        let keepAliveView = compositorKeepAliveView
        MainActor.callSafely { [playerVC, activePlugins, keepAliveTimer, keepAliveView] in
            keepAliveTimer?.invalidate()
            keepAliveView?.removeFromSuperview()
            let player = playerVC.player
            player?.pause()
            activePlugins.forEach { $0.playerWillCleanUp(playerVC: playerVC) }
            if let player {
                activePlugins.forEach { $0.playerDidCleanUp(player: player) }
                player.replaceCurrentItem(with: nil)
            }
            playerVC.player = nil
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        addChild(playerVC)
        view.addSubview(playerVC.view)
        playerVC.didMove(toParent: self)
        playerVC.view.snp.makeConstraints { $0.edges.equalToSuperview() }
        playerVC.showsPlaybackControls = showsPlaybackControls
        playerVC.allowsPictureInPicturePlayback = allowsPictureInPicturePlayback
        playerVC.delegate = self

        if showsPlaybackControls {
            setupInitialLoadingOverlay()
        }

        let playerObservation = playerVC.observe(\.player, options: [.old, .new]) { [weak self] vc, obs in
            Logger.debug("player changed: \(String(describing: obs.oldValue)) -> \(String(describing: obs.newValue))")
            if let oldPlayer = obs.oldValue, let oldPlayer {
                self?.activePlugins.forEach { $0.playerDidCleanUp(player: oldPlayer) }
            }
            self?.playerDidChange(player: vc.player)
        }
        observations.insert(playerObservation)
        activePlugins.forEach { $0.playerDidLoad(playerVC: playerVC) }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        activePlugins.forEach { $0.playerDidDismiss(playerVC: playerVC) }
        cleanUpPlayerOnExit()
    }

    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        return [playerVC.view]
    }

    func addPlugin(plugin: CommonPlayerPlugin) {
        if activePlugins.contains(where: { $0 == plugin }) {
            return
        }
        playerVC.loadViewIfNeeded()
        if let overlay = playerVC.contentOverlayView {
            plugin.addViewToPlayerOverlay(container: overlay)
            if let keepAlive = compositorKeepAliveView, keepAlive.superview === overlay {
                overlay.bringSubviewToFront(keepAlive)
            }
        }
        activePlugins.append(plugin)
        plugin.playerDidLoad(playerVC: playerVC)
        if playerVC.transportBarCustomMenuItems.isEmpty == false {
            updateMenus()
        }
    }

    func removePlugin(plugin: CommonPlayerPlugin) {
        let removingPlugins = activePlugins.filter { $0 == plugin }
        removingPlugins.forEach { $0.playerWillCleanUp(playerVC: playerVC) }
        if let player = playerVC.player {
            removingPlugins.forEach { $0.playerDidCleanUp(player: player) }
        }
        activePlugins.removeAll { $0 == plugin }
    }

    func removeAllPlugins() {
        guard !activePlugins.isEmpty else { return }
        cleanUpObserver()
        activePlugins.forEach { $0.playerWillCleanUp(playerVC: playerVC) }
        if let player = playerVC.player {
            Logger.debug("removeAllPlugins: clean up player: \(player)")
            activePlugins.forEach { $0.playerDidCleanUp(player: player) }
        }
        activePlugins.removeAll()
        // Detach before installing the next video's plugins. They must never
        // receive cleanup (or save progress) for the previous video.
        playerVC.player = nil
    }

    func playerWillStart(player: AVPlayer) {}
    func playerDidStart(player: AVPlayer) {}
    func playerDidEnd(player: AVPlayer) {}
    func playerDidStall(player: AVPlayer) {}
    func playerDidFail(player: AVPlayer) {}

    func showErrorAlertAndExit(title: String = "播放失败", message: String = "未知错误") {
        hideInitialLoadingOverlay()
        let alertController = UIAlertController(title: title, message: message, preferredStyle: .alert)
        let actionOk = UIAlertAction(title: "OK", style: .default) {
            [weak self] _ in
            self?.dismiss(animated: true, completion: nil)
        }
        alertController.addAction(actionOk)
        present(alertController, animated: true, completion: nil)
    }

    func updateMenus() {
        var menus = [UIMenuElement]()
        for activePlugin in activePlugins {
            let newMenus = activePlugin.addMenuItems(current: &menus)
            menus.append(contentsOf: newMenus)
        }
        playerVC.transportBarCustomMenuItems = menus
    }

    var isPlaybackReady: Bool {
        hasShownFirstPlayback
    }

    func pausePlayback() {
        isPlaybackSuspended = true
        playerVC.player?.pause()
        playerVC.player?.isMuted = true
        updateCompositorKeepAlive()
    }

    func resumePlayback(muted: Bool = false) {
        isPlaybackSuspended = false
        playerVC.player?.isMuted = muted
        if autoPlayWhenReady, let item = playerVC.player?.currentItem,
           readyHandledItemID == ObjectIdentifier(item) {
            playerVC.player?.play()
        }
        updateCompositorKeepAlive()
    }

    func stopPlayback() {
        cleanUpPlayerOnExit(force: true)
    }

    func currentPlaybackTimeInSeconds() -> Int? {
        guard let seconds = playerVC.player?.currentTime().seconds,
              seconds.isFinite,
              seconds > 0
        else {
            return nil
        }
        return Int(seconds.rounded(.down))
    }

    private func cleanUpPlayerOnExit(force: Bool = false) {
        let shouldCleanUp = force || ((isBeingDismissed || isMovingFromParent || navigationController?.isBeingDismissed == true) && !isPictureInPictureRunning)
        guard shouldCleanUp else { return }

        cleanUpObserver()
        stopCompositorKeepAlive()

        let player = playerVC.player
        player?.pause()
        // Plugins may still be preparing the first AVPlayer. Always run their
        // cleanup hook even when playerVC.player has not been installed yet.
        removeAllPlugins()
        player?.replaceCurrentItem(with: nil)
        playerVC.player = nil
    }

    private func setupInitialLoadingOverlay() {
        guard initialLoadingOverlay == nil else { return }
        let blurView = BLTheme.makeGlassView(cornerRadius: 22,
                                             tint: BLTheme.glassTintHUD,
                                             borderColor: UIColor(white: 1.0, alpha: 0.24),
                                             forceDark: true)
        blurView.isUserInteractionEnabled = false

        let spinner = UIActivityIndicatorView(style: .large)
        spinner.color = BLTheme.accentPink
        spinner.startAnimating()

        let label = UILabel()
        label.text = "正在加载视频..."
        label.font = .systemFont(ofSize: 28, weight: .medium)
        label.textColor = .white

        let stack = UIStackView(arrangedSubviews: [spinner, label])
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 18

        blurView.contentView.addSubview(stack)
        stack.snp.makeConstraints { make in
            make.edges.equalToSuperview().inset(UIEdgeInsets(top: 22, left: 32, bottom: 22, right: 32))
        }

        view.addSubview(blurView)
        blurView.snp.makeConstraints { make in
            make.center.equalToSuperview()
        }

        initialLoadingOverlay = blurView
        initialLoadingSpinner = spinner
    }

    private func hideInitialLoadingOverlay() {
        guard let overlay = initialLoadingOverlay, overlay.alpha > 0 else { return }
        initialLoadingSpinner?.stopAnimating()
        UIView.animate(withDuration: 0.2, animations: {
            overlay.alpha = 0
        }, completion: { [weak self] _ in
            overlay.removeFromSuperview()
            guard let self, self.initialLoadingOverlay === overlay else { return }
            self.initialLoadingOverlay = nil
            self.initialLoadingSpinner = nil
        })
    }

    private var shouldKeepCompositorAlive: Bool {
        guard showsPlaybackControls,
              Settings.compositorKeepAliveEnabled,
              !isPictureInPictureRunning,
              !isPlaybackSuspended,
              !isEnd,
              let player = playerVC.player,
              player.currentItem != nil
        else {
            return false
        }
        return player.timeControlStatus == .playing ||
            (didNotifyPlaying && player.timeControlStatus == .waitingToPlayAtSpecifiedRate)
    }

    private func makeCompositorKeepAliveMaskView(size: CGSize) -> UIImageView {
        let format = UIGraphicsImageRendererFormat()
        format.opaque = false
        format.scale = 1.0
        let maskImage = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            UIColor.black.withAlphaComponent(0.015).setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
        }
        let maskView = UIImageView(frame: CGRect(origin: .zero, size: size))
        maskView.image = maskImage
        return maskView
    }

    private func startCompositorKeepAlive() {
        guard let container = playerVC.contentOverlayView else { return }
        let keepAliveSize = CGSize(width: 2, height: 2)
        if compositorKeepAliveView == nil {
            let glass = UIVisualEffectView(effect: UIBlurEffect(style: .dark))
            glass.frame = CGRect(origin: .zero, size: keepAliveSize)
            glass.isUserInteractionEnabled = false
            glass.accessibilityElementsHidden = true
            glass.clipsToBounds = true
            glass.alpha = 1.0
            glass.contentView.backgroundColor = .clear
            glass.mask = makeCompositorKeepAliveMaskView(size: keepAliveSize)

            let label = UILabel()
            label.isUserInteractionEnabled = false
            label.backgroundColor = .clear
            label.textColor = UIColor(white: 1.0, alpha: 0.25)
            label.font = UIFont.monospacedSystemFont(ofSize: 1.5, weight: .regular)
            label.textAlignment = .center
            label.text = "."

            glass.contentView.addSubview(label)
            label.snp.makeConstraints { make in
                make.edges.equalToSuperview()
            }

            container.addSubview(glass)
            glass.snp.makeConstraints { make in
                make.top.equalToSuperview()
                make.right.equalToSuperview()
                make.width.height.equalTo(keepAliveSize.width)
            }
            compositorKeepAliveView = glass
            compositorKeepAliveLabel = label
        } else if let glass = compositorKeepAliveView, glass.superview !== container {
            container.addSubview(glass)
            glass.frame = CGRect(origin: .zero, size: keepAliveSize)
            glass.mask = makeCompositorKeepAliveMaskView(size: keepAliveSize)
            glass.snp.remakeConstraints { make in
                make.top.equalToSuperview()
                make.right.equalToSuperview()
                make.width.height.equalTo(keepAliveSize.width)
            }
        }
        if let glass = compositorKeepAliveView {
            container.bringSubviewToFront(glass)
        }
        if compositorKeepAliveTimer == nil {
            let timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
                guard let self else { return }
                guard self.shouldKeepCompositorAlive else {
                    self.stopCompositorKeepAlive()
                    return
                }
                self.compositorKeepAliveTick.toggle()
                self.compositorKeepAliveLabel?.text = self.compositorKeepAliveTick ? ":" : "."
            }
            timer.tolerance = 0.1
            RunLoop.main.add(timer, forMode: .common)
            compositorKeepAliveTimer = timer
        }
    }

    private func stopCompositorKeepAlive() {
        compositorKeepAliveTimer?.invalidate()
        compositorKeepAliveTimer = nil
        compositorKeepAliveView?.removeFromSuperview()
        compositorKeepAliveView = nil
        compositorKeepAliveLabel = nil
    }

    private func updateCompositorKeepAlive() {
        if shouldKeepCompositorAlive {
            startCompositorKeepAlive()
        } else {
            stopCompositorKeepAlive()
        }
    }

    private func cleanUpObserver() {
        readyHandledItemID = nil
        failedHandledItemID = nil
        didNotifyPlaying = false
        rateObserver = nil
        statusObserver = nil
        timeControlStatusObserver = nil
        if let playToEndObserver {
            NotificationCenter.default.removeObserver(playToEndObserver)
        }
        playToEndObserver = nil
        if let playbackStalledObserver {
            NotificationCenter.default.removeObserver(playbackStalledObserver)
        }
        playbackStalledObserver = nil
    }
}

extension CommonPlayerViewController {
    private func playerDidChange(player: AVPlayer?) {
        cleanUpObserver()
        if let player {
            activePlugins.forEach { $0.playerDidChange(player: player) }
            rateObserver = player.observe(\.rate, options: [.new]) {
                [weak self] observedPlayer, _ in
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.playerVC.player === observedPlayer else { return }
                    self.playerRateDidChange(player: observedPlayer)
                }
            }
            timeControlStatusObserver = player.observe(\.timeControlStatus, options: [.initial, .new]) {
                [weak self] observedPlayer, _ in
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.playerVC.player === observedPlayer else { return }
                    if observedPlayer.timeControlStatus == .playing {
                        self.playerRateDidChange(player: observedPlayer)
                    }
                    self.updateCompositorKeepAlive()
                }
            }
            if let playItem = player.currentItem {
                observePlayerItem(playItem)
            }
            updateMenus()
        }
        updateCompositorKeepAlive()
    }

    private func playerRateDidChange(player: AVPlayer) {
        // A requested rate can be nonzero while AVPlayer is still buffering.
        // Only actual playback may disarm a startup watchdog.
        if player.timeControlStatus == .playing {
            guard !didNotifyPlaying else { return }
            didNotifyPlaying = true
            hasShownFirstPlayback = true
            hideInitialLoadingOverlay()
            updateCompositorKeepAlive()
            activePlugins.forEach { $0.playerDidStart(player: player) }
            playerDidStart(player: player)
        } else if player.rate == 0 {
            didNotifyPlaying = false
            updateCompositorKeepAlive()
            if !isEnd {
                activePlugins.forEach { $0.playerDidPause(player: player) }
            }
        }
    }

    private func observePlayerItem(_ playerItem: AVPlayerItem) {
        readyHandledItemID = nil
        failedHandledItemID = nil
        // An item can already be ready when its player is installed (for example,
        // after preroll). Observe its current state as well as later changes.
        statusObserver = playerItem.observe(\.status, options: [.initial, .new, .old]) {
            [weak self] item, _ in
            let handleStatus = { [weak self] in
                guard let self, let player = self.playerVC.player, player.currentItem === item else { return }
                let vod = self.activePlugins.compactMap { $0 as? BVideoPlayPlugin }.first
                guard vod?.isReplacingPlayer != true else { return }
                let id = ObjectIdentifier(item)
                switch item.status {
                case .readyToPlay:
                    guard self.readyHandledItemID != id else { return }
                    self.readyHandledItemID = id
                    self.isEnd = false
                    self.activePlugins.forEach { $0.playerWillStart(player: player) }
                    self.playerWillStart(player: player)
                    if self.autoPlayWhenReady, !self.isPlaybackSuspended,
                       self.playerVC.player === player, player.currentItem === item {
                        player.play()
                    }
                case .failed:
                    guard self.failedHandledItemID != id else { return }
                    self.failedHandledItemID = id
                    self.hideInitialLoadingOverlay()
                    self.activePlugins.forEach { $0.playerDidFail(player: player) }
                    // VOD reports terminal errors via onLoadFailure. A simultaneous
                    // feed retry would discard the plugin's CDN/codec recovery.
                    if vod == nil {
                        self.playerDidFail(player: player)
                    }
                default:
                    break
                }
            }
            if Thread.isMainThread {
                handleStatus()
            } else {
                DispatchQueue.main.async(execute: handleStatus)
            }
        }
        if let playToEndObserver {
            NotificationCenter.default.removeObserver(playToEndObserver)
        }
        playToEndObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: playerItem, queue: .main) { [weak self] note in
            guard let self, let item = note.object as? AVPlayerItem,
                  let player = playerVC.player, player.currentItem === item else { return }
            isEnd = true
            stopCompositorKeepAlive()
            activePlugins.forEach { $0.playerDidEnd(player: player) }
            playerDidEnd(player: player)
        }
        if let playbackStalledObserver {
            NotificationCenter.default.removeObserver(playbackStalledObserver)
        }
        playbackStalledObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemPlaybackStalled, object: playerItem, queue: .main) { [weak self] note in
            guard let self, let item = note.object as? AVPlayerItem,
                  let player = playerVC.player, player.currentItem === item else { return }
            activePlugins.forEach { $0.playerDidStall(player: player) }
            guard !activePlugins.contains(where: { ($0 as? BVideoPlayPlugin)?.isStartingPlayback == true }) else { return }
            playerDidStall(player: player)
        }
    }
}

extension CommonPlayerViewController: AVPlayerViewControllerDelegate {
    func playerViewController(_ playerViewController: AVPlayerViewController,
                              willTransitionToVisibilityOfTransportBar visible: Bool,
                              with coordinator: any AVPlayerViewControllerAnimationCoordinator)
    {
        isTransportBarVisible = visible
    }

    @objc func playerViewControllerShouldDismiss(_ playerViewController: AVPlayerViewController) -> Bool {
        if let presentedViewController = UIViewController.topMostViewController() as? CommonPlayerViewController,
           presentedViewController.playerVC == playerViewController
        {
            dismiss(animated: true)
            return false
        }
        return false
    }

    @objc func playerViewControllerShouldAutomaticallyDismissAtPictureInPictureStart(_: AVPlayerViewController) -> Bool {
        return true
    }

    func playerViewControllerWillStartPictureInPicture(_ playerViewController: AVPlayerViewController) {
        isRestoringFromPip = false
        PipRecorder.shared.playingPipViewController.append(self)
        stopCompositorKeepAlive()
    }

    func playerViewControllerDidStopPictureInPicture(_ playerViewController: AVPlayerViewController) {
        PipRecorder.shared.playingPipViewController.removeAll { $0.playerVC == playerViewController }
        if !isRestoringFromPip {
            // 用户点 ✕ 关闭 PiP，清理资源
            stopPlayback()
        }
        isRestoringFromPip = false
        updateCompositorKeepAlive()
    }

    @objc func playerViewController(_ playerViewController: AVPlayerViewController,
                                    restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void)
    {
        guard let presentedViewController = UIViewController.topMostViewController(),
              presentedViewController.viewIfLoaded?.window != nil,
              !presentedViewController.isBeingDismissed, !presentedViewController.isBeingPresented,
              let containerPlayer = PipRecorder.shared.playingPipViewController.first(where: { $0.playerVC == playerViewController }) else {
            isRestoringFromPip = false
            completionHandler(false)
            return
        }
        isRestoringFromPip = true
        if presentedViewController === containerPlayer {
            completionHandler(true)
        } else if presentedViewController is CommonPlayerViewController {
            guard let parent = presentedViewController.presentingViewController else {
                isRestoringFromPip = false
                completionHandler(false)
                return
            }
            presentedViewController.dismiss(animated: false) {
                guard parent.viewIfLoaded?.window != nil, parent.presentedViewController == nil else {
                    self.isRestoringFromPip = false
                    completionHandler(false)
                    return
                }
                parent.present(containerPlayer, animated: false) { completionHandler(true) }
            }
        } else {
            presentedViewController.present(containerPlayer, animated: false) {
                completionHandler(true)
            }
        }
    }

    class PipRecorder {
        static let shared = PipRecorder()
        var playingPipViewController = [CommonPlayerViewController]()
    }
}
