//
//  DebugPlugin.swift
//  BilibiliLive
//
//  Created by yicheng on 2024/5/25.
//

import AVKit
import SnapKit
import UIKit

class DebugPlugin: NSObject, CommonPlayerPlugin {
    private var debugContainer: UIVisualEffectView?
    private var debugView: UILabel?
    private weak var containerView: UIView?
    private var debugTimer: Timer?
    private weak var player: AVPlayer?
    private var debugEnable: Bool { debugTimer?.isValid ?? false }

    var customInfo: String = ""
    var additionDebugInfo: (() -> String)?

    func addViewToPlayerOverlay(container: UIView) {
        containerView = container
    }

    func playerDidChange(player: AVPlayer) {
        self.player = player
    }

    func playerWillCleanUp(playerVC: AVPlayerViewController) {
        stopDebug()
        player = nil
        containerView = nil
    }

    func playerDidCleanUp(player: AVPlayer) {
        stopDebug()
        self.player = nil
    }

    func addMenuItems(current: inout [UIMenuElement]) -> [UIMenuElement] {
        let debugEnableImage = UIImage(systemName: "terminal.fill")
        let debugDisableImage = UIImage(systemName: "terminal")
        let debugAction = UIAction(title: "Debug", image: debugEnable ? debugEnableImage : debugDisableImage) {
            [weak self] action in
            guard let self = self else { return }
            if self.debugEnable {
                self.stopDebug()
                action.image = debugDisableImage
            } else {
                action.image = debugEnableImage
                self.startDebug()
            }
        }
        if let setting = current.compactMap({ $0 as? UIMenu })
            .first(where: { $0.identifier == UIMenu.Identifier(rawValue: "setting") })
        {
            var child = setting.children
            child.append(debugAction)
            if let index = current.firstIndex(of: setting) {
                current[index] = setting.replacingChildren(child)
            }
            return []
        }
        return [debugAction]
    }

    deinit {
        debugTimer?.invalidate()
    }

    private func startDebug() {
        guard let containerView else { return }
        if debugContainer == nil {
            let glass = BLTheme.makeGlassView(cornerRadius: 16,
                                              tint: BLTheme.glassTintHUD,
                                              borderColor: UIColor(white: 1.0, alpha: 0.20),
                                              forceDark: true)
            glass.isUserInteractionEnabled = false
            let label = UILabel()
            label.backgroundColor = .clear
            label.textColor = .white
            label.numberOfLines = 0
            label.font = UIFont.monospacedSystemFont(ofSize: 22, weight: .regular)
            glass.contentView.addSubview(label)
            label.snp.makeConstraints { make in
                make.edges.equalToSuperview().inset(18)
            }
            containerView.addSubview(glass)
            glass.snp.makeConstraints { make in
                make.top.equalToSuperview().offset(18)
                make.right.equalToSuperview().offset(-18)
                make.width.equalTo(800)
            }
            debugContainer = glass
            debugView = label
        }
        debugTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            let info = self?.fetchDebugInfo()
            self?.debugView?.text = info
        }
    }

    private func stopDebug() {
        debugTimer?.invalidate()
        debugTimer = nil
        debugContainer?.removeFromSuperview()
        debugContainer = nil
        debugView = nil
    }

    private func fetchDebugInfo() -> String {
        let bitrateStr: (Double) -> String = {
            bit in
            String(format: "%.2fMbps", bit / 1024.0 / 1024.0)
        }
        guard let player else { return "Player no init" }

        var logs = """
        time control status: \(player.timeControlStatus.rawValue) \(player.reasonForWaitingToPlay?.rawValue ?? "")
        player status:\(player.status.rawValue)
        """

        if let log = player.currentItem?.accessLog(), let item = log.events.last {
            // 完整 uri 有几百字符，会把浮层其他信息挤掉，只显示 host（完整地址在日志里）
            let host = URLComponents(string: item.uri ?? "")?.host ?? "-"
            let addr = item.serverAddress ?? ""
            let changes = item.numberOfServerAddressChanges
            let dropped = item.numberOfDroppedVideoFrames
            let stalls = item.numberOfStalls
            let averageAudioBitrate = item.averageAudioBitrate
            let averageVideoBitrate = item.averageVideoBitrate
            let indicatedBitrate = item.indicatedBitrate
            let observedBitrate = item.observedBitrate
            logs += "\n" + """
            host:\(host), ip:\(addr), change:\(changes)
            drop:\(dropped) stalls:\(stalls)
            bitrate audio:\(bitrateStr(averageAudioBitrate)), video: \(bitrateStr(averageVideoBitrate))
            observedBitrate:\(bitrateStr(observedBitrate))
            indicatedAverageBitrate:\(bitrateStr(indicatedBitrate))
            """
        }
        if let errEvent = player.currentItem?.errorLog()?.events.last {
            let errComment = errEvent.errorComment ?? ""
            logs += "\nerrorLog: \(errEvent.errorStatusCode) \(errEvent.errorDomain) \(errComment)"
        } else if let err = player.currentItem?.error as NSError? {
            logs += "\nitemError: \(err.domain)(\(err.code)) \(err.localizedDescription)"
        }

        if let additionDebugInfo = additionDebugInfo?(), !additionDebugInfo.isEmpty {
            logs = additionDebugInfo + "\n" + logs
        }
        if customInfo.isEmpty == false {
            logs = logs + "\n" + customInfo
        }
        return logs
    }
}
