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

    func playerWillStart(player: AVPlayer) {
        guard let playerVC else { return }
        var actions = playerVC.infoViewActions.filter {
            !$0.identifier.rawValue.hasPrefix(nextActionIdentifierPrefix) &&
                $0.identifier.rawValue != detailActionIdentifier &&
                $0.identifier.rawValue != upSpaceActionIdentifier
        }

        if let sequenceProvider {
            let next = MainActor.assumeIsolated { () -> PlayInfo? in
                guard sequenceProvider.count > 0 else { return nil }
                return sequenceProvider.peekNext()
            }
            if let next {
                let nextAction = UIAction(title: "下一条",
                                          image: UIImage(systemName: "forward.end.fill"),
                                          identifier: .init(rawValue: "\(nextActionIdentifierPrefix).\(next.sequenceKey)"))
                { [weak self] _ in
                    Task { [weak self] in
                        _ = await self?.playNext()
                    }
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
            let upTitle = (ownerName?.isEmpty == false) ? "博主：\(ownerName!)" : "博主主页"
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
            let upTitle = (ownerName?.isEmpty == false) ? "进入博主主页（\(ownerName!)）" : "进入博主主页"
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
        Task { [weak self] in
            guard let self else { return }
            if !(await playNext()) {
                if Settings.loopPlay {
                    await MainActor.run {
                        self.sequenceProvider?.reset()
                    }
                    if !(await playNext()) {
                        player.currentItem?.seek(to: .zero, completionHandler: nil)
                        player.play()
                    }
                    return
                }
                await MainActor.run { [weak self] in
                    self?.onPlayEnd?()
                }
            }
        }
    }

    @discardableResult
    private func playNext() async -> Bool {
        if let next = await sequenceProvider?.moveNext() {
            await MainActor.run { [weak self] in
                self?.onPlayNextWithInfo?(next)
            }
            return true
        }
        return false
    }
}
