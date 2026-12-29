//
//  DanmakuTextCellModel.swift
//  DanmakuKit_Example
//
//  Created by Q YiZhong on 2020/8/29.
//  Copyright © 2020 CocoaPods. All rights reserved.
//

import Foundation
import SwiftyJSON
import UIKit

class DanmakuTextCellModel: DanmakuCellModel, Equatable {
    var identifier = ""

    var text = ""
    var color: UIColor = .white
    var font = UIFont.systemFont(ofSize: Settings.danmuSize.size)

    var cellClass: DanmakuCell.Type {
        return DanmakuTextCell.self
    }

    var size: CGSize = .zero

    var track: UInt?

    var displayTime: Double = Settings.danmuDuration

    var type: DanmakuCellType = .floating

    var isPause = false

    func calculateSize() {
        // Live and VOD share the same bitmap renderer. Reject oversized input
        // before shaping text and skip cells that would need huge backing stores.
        guard !text.isEmpty, text.utf8.count <= 4096 else {
            size = .zero
            return
        }
        let limit = CGSize(width: CGFloat.greatestFiniteMagnitude, height: ceil(font.lineHeight * 1.5))
        let rect = NSString(string: text).boundingRect(with: limit, options: [.usesFontLeading, .usesLineFragmentOrigin],
                                                      attributes: [.font: font], context: nil)
        let measured = CGSize(width: ceil(rect.width) + 6, height: ceil(max(rect.height, font.lineHeight)) + 4)
        size = measured.width <= 8192 && measured.height <= 512 ? measured : .zero
    }

    static func == (lhs: DanmakuTextCellModel, rhs: DanmakuTextCellModel) -> Bool {
        return lhs.identifier == rhs.identifier
    }

    func isEqual(to cellModel: DanmakuCellModel) -> Bool {
        return identifier == cellModel.identifier
    }

    init(str: String) {
        text = str
        type = .floating
        calculateSize()
    }

    init(dm: Danmu) {
        text = dm.isUp ? "up: " + dm.text : dm.text // TODO: UP主弹幕样式
        color = UIColor(hex: dm.color)

        switch dm.mode {
        case 4:
            type = .bottom
        case 5:
            type = .top
        default:
            type = .floating
        }

        calculateSize()
    }
}
