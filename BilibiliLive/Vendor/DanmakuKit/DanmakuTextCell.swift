//
//  DanmakuTextCell.swift
//  DanmakuKit_Example
//
//  Created by Q YiZhong on 2020/8/29.
//  Copyright © 2020 CocoaPods. All rights reserved.
//

import UIKit

class DanmakuTextCell: DanmakuCell {
    required init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        (layer as? DanmakuAsyncLayer)?.makeDisplayTask = { [weak self] in
            guard let model = self?.model as? DanmakuTextCellModel else { return nil }
            // Snapshot the model and preferences before the cell can be recycled.
            let text = NSString(string: model.text)
            let font = model.font
            let color = model.color
            let alpha = CGFloat(Settings.danmuAlpha.rawValue)
            let strokeWidth = CGFloat(Settings.danmuStrokeWidth.rawValue)
            let strokeAlpha = CGFloat(Settings.danmuStrokeAlpha.rawValue)

            return { context, _, isCancelled in
                guard !isCancelled() else { return }
                let origin = CGPoint(x: 3, y: 2)
                context.setAlpha(alpha)
                if strokeWidth > 0, strokeAlpha > 0 {
                    context.saveGState()
                    context.setLineWidth(strokeWidth)
                    context.setLineJoin(.round)
                    context.setTextDrawingMode(.stroke)
                    let strokeColor = UIColor(red: 0.2, green: 0.2, blue: 0.2, alpha: strokeAlpha)
                    context.setStrokeColor(strokeColor.cgColor)
                    text.draw(at: origin, withAttributes: [.font: font, .foregroundColor: strokeColor])
                    context.restoreGState()
                }
                guard !isCancelled() else { return }
                context.setTextDrawingMode(.fill)
                text.draw(at: origin, withAttributes: [.font: font, .foregroundColor: color])
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}
