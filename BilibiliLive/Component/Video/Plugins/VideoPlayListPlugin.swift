//
//  VideoPlayListPlugin.swift
//  BilibiliLive
//
//  Created by yicheng on 2024/5/26.
//

import AVKit

class VideoPlayListPlugin: NSObject, CommonPlayerPlugin {
    private let nextActionIdentifierPrefix = "play.next"
    private let detailActionIdentifier = "video.detail"
    private let upSpaceActionIdentifier = "video.upspace"
    private weak var playerVC: AVPlayerViewController?
    private var advanceTask: Task<Void, Never>?
    private var canAdvance = true
    var onPlayEnd: (() -> Void)?
    var onPlayNextWithInfo: ((PlayInfo) -> Void)?
    var onShowCurrentDetail: ((PlayInfo) -> Void)?
    var onOpenUpSpace: ((Int) -> Void)?

    let sequenceProvider: VideoSequenceProvider?
    let fallbackPlayInfo: PlayInfo?
    let ownerMid: Int?
    let ownerName: String?

    init(sequenceProvider: VideoSequenceProvider?,
         fallbackPlayInfo: PlayInfo? = nil,
         ownerMid: Int? = nil,
         ownerName: String? = nil)
    {
        self.sequenceProvider = sequenceProvider
        self.fallbackPlayInfo = fallbackPlayInfo
        self.ownerMid = ownerMid
        self.ownerName = ownerName
    }

    func playerDidLoad(playerVC: AVPlayerViewController) {
        self.playerVC = playerVC
    }

    deinit {
        advanceTask?.cancel()
    }

    func playerDidCleanUp(player: AVPlayer) {
        advanceTask?.cancel()
        advanceTask = nil
    }

    func stopAdvancing() {
        canAdvance = false
        advanceTask?.cancel()
        advanceTask = nil
    }

    func playerWillCleanUp(playerVC: AVPlayerViewController) {
        stopAdvancing()
        playerVC.infoViewActions = otherActions(in: playerVC)
        self.playerVC = nil
    }

    private func otherActions(in playerVC: AVPlayerViewController) -> [UIAction] {
        playerVC.infoViewActions.filter {
            !$0.identifier.rawValue.hasPrefix(nextActionIdentifierPrefix) &&
                $0.identifier.rawValue != detailActionIdentifier &&
                $0.identifier.rawValue != upSpaceActionIdentifier
        }
    }

    func playerWillStart(player: AVPlayer) {
        guard let playerVC else { return }
        var actions = otherActions(in: playerVC)

        if let sequenceProvider {
            let next = MainActor.assumeIsolated { () -> PlayInfo? in
                guard sequenceProvider.count > 0 else { return nil }
                return sequenceProvider.peekNext()
            }
            if let next {
                let nextAction = UIAction(title: "下一条",
                                          image: UIImage(systemName: "forward.end.fill"),
                                          identifier: .init(rawValue: "\(nextActionIdentifierPrefix).\(next.sequenceKey)"))
                { [weak self, weak player] _ in
                    guard let player else { return }
                    self?.advance(player: player, atEnd: false)
                }
                actions.append(nextAction)
            }
        }

        if let currentInfo = resolvedCurrentPlayInfo(), let onShowCurrentDetail {
            let detailAction = UIAction(title: "评论与详情",
                                        image: UIImage(systemName: "text.bubble"),
                                        identifier: .init(rawValue: detailActionIdentifier))
            { _ in
                onShowCurrentDetail(currentInfo)
            }
            actions.append(detailAction)
        }

        if let ownerMid, ownerMid > 0, let onOpenUpSpace {
            let upTitle = ownerName.flatMap { $0.isEmpty ? nil : "博主：\($0)" } ?? "博主主页"
            let upAction = UIAction(title: upTitle,
                                    image: UIImage(systemName: "person.crop.circle"),
                                    identifier: .init(rawValue: upSpaceActionIdentifier))
            { _ in
                onOpenUpSpace(ownerMid)
            }
            actions.append(upAction)
        }

        playerVC.infoViewActions = actions
    }

    private func resolvedCurrentPlayInfo() -> PlayInfo? {
        let seqInfo = sequenceProvider.flatMap { provider in
            MainActor.assumeIsolated { provider.current() }
        }
        return seqInfo ?? fallbackPlayInfo
    }

    func addMenuItems(current: inout [UIMenuElement]) -> [UIMenuElement] {
        let loopImage = UIImage(systemName: "infinity")
        let loopAction = UIAction(title: "循环播放", image: loopImage, state: Settings.loopPlay ? .on : .off) {
            action in
            action.state = (action.state == .off) ? .on : .off
            Settings.loopPlay = action.state == .on
        }
        var actions = [UIMenuElement](arrayLiteral: loopAction)
        if let currentInfo = resolvedCurrentPlayInfo(), let onShowCurrentDetail {
            let detailAction = UIAction(title: "查看详情与评论", image: UIImage(systemName: "text.bubble")) { _ in
                onShowCurrentDetail(currentInfo)
            }
            actions.append(detailAction)
        }
        if let ownerMid, ownerMid > 0, let onOpenUpSpace {
            let upTitle = ownerName.flatMap { $0.isEmpty ? nil : "进入博主主页（\($0)）" } ?? "进入博主主页"
            let upAction = UIAction(title: upTitle, image: UIImage(systemName: "person.crop.circle")) { _ in
                onOpenUpSpace(ownerMid)
            }
            actions.append(upAction)
        }

        if let setting = current.compactMap({ $0 as? UIMenu })
            .first(where: { $0.identifier == UIMenu.Identifier(rawValue: "setting") })
        {
            var child = setting.children
            child.append(contentsOf: actions)
            if let index = current.firstIndex(of: setting) {
                current[index] = setting.replacingChildren(child)
            }
            return []
        }
        return actions
    }

    func playerDidEnd(player: AVPlayer) {
        advance(player: player, atEnd: true)
    }

    private func advance(player: AVPlayer, atEnd: Bool) {
        guard canAdvance, advanceTask == nil, playerVC?.player === player else { return }
        advanceTask = Task { @MainActor [weak self, weak player, sequenceProvider] in
            defer {
                if !Task.isCancelled { self?.advanceTask = nil }
            }
            guard !Task.isCancelled, let player, self?.playerVC?.player === player else { return }
            let previous = sequenceProvider?.current()
            let next = await sequenceProvider?.moveNext()
            guard !Task.isCancelled, let self, self.playerVC?.player === player else { return }
            if let next {
                guard sequenceProvider?.current() == next else { return }
                self.onPlayNextWithInfo?(next)
                return
            }
            guard atEnd, sequenceProvider?.current() == previous else { return }
            guard Settings.loopPlay else {
                self.onPlayEnd?()
                return
            }
            sequenceProvider?.reset()
            if let first = sequenceProvider?.current(), first != previous {
                self.onPlayNextWithInfo?(first)
            } else {
                player.currentItem?.seek(to: .zero, completionHandler: nil)
                player.play()
            }
        }
    }
}
