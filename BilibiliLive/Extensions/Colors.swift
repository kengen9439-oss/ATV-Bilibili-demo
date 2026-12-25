//
//  Colors.swift
//  BilibiliLive
//
//  Created by whw on 2022/10/21.
//

import UIKit

extension UIColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1.0) {
        let r = CGFloat((hex & 0x00FF0000) >> 16) / 255.0
        let g = CGFloat((hex & 0x0000FF00) >> 8) / 255.0
        let b = CGFloat(hex & 0x000000FF) / 255.0
        self.init(red: r, green: g, blue: b, alpha: alpha)
    }

    static var biliblue: UIColor {
        UIColor(hex: 0x00aeec)
    }

    static var bilipink: UIColor {
        UIColor(hex: 0xff6699)
    }
}

enum BLTheme {
    static let canvasBase = UIColor(hex: 0x090C14)
    static let canvasMid = UIColor(hex: 0x0F1422)
    static let canvasDeep = UIColor(hex: 0x07090F)
    static let accentPink = UIColor(hex: 0xFB7299)
    static let accentCyan = UIColor(hex: 0x23ADE5)
    static let textPrimary = UIColor(hex: 0xF5F7FA)
    static let textSecondary = UIColor(hex: 0xCBD5E1, alpha: 0.72)
    static let textMuted = UIColor(hex: 0x94A3B8, alpha: 0.62)
    static let textOnLight = UIColor(hex: 0x0E1118)
    static let glassSurface = UIColor(hex: 0xFFFFFF, alpha: 0.065)
    static let glassSurfaceHover = UIColor(hex: 0xFFFFFF, alpha: 0.12)
    static let sidebarPanelFill = UIColor(hex: 0x121726, alpha: 0.68)
    static let hairlineBorder = UIColor(hex: 0xFFFFFF, alpha: 0.11)
    static let focusSurface = UIColor(hex: 0xFFFFFF, alpha: 0.95)
    static let selectedTintFill = UIColor(hex: 0xFB7299, alpha: 0.22)
    static let selectedTintBorder = UIColor(hex: 0xFB7299, alpha: 0.55)
    static let cardPlaceholder = UIColor(hex: 0x161C2C)

    static func installBackdrop(on view: UIView) {
        guard !view.subviews.contains(where: { $0 is BLAmbientBackdropView }) else { return }
        let backdrop = BLAmbientBackdropView(frame: view.bounds)
        backdrop.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.insertSubview(backdrop, at: 0)
    }
}

final class BLAmbientBackdropView: UIView {
    private let baseGradient = CAGradientLayer()
    private let pinkGlow = CAGradientLayer()
    private let cyanGlow = CAGradientLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        isUserInteractionEnabled = false
        backgroundColor = BLTheme.canvasBase

        baseGradient.colors = [
            UIColor(hex: 0x0B0F1A).cgColor,
            UIColor(hex: 0x0F1424).cgColor,
            UIColor(hex: 0x070910).cgColor,
        ]
        baseGradient.locations = [0.0, 0.5, 1.0]
        baseGradient.startPoint = CGPoint(x: 0.0, y: 0.0)
        baseGradient.endPoint = CGPoint(x: 1.0, y: 1.0)
        layer.addSublayer(baseGradient)

        pinkGlow.type = .radial
        pinkGlow.colors = [
            UIColor(hex: 0xFB7299, alpha: 0.08).cgColor,
            UIColor(hex: 0xFB7299, alpha: 0.0).cgColor,
        ]
        pinkGlow.startPoint = CGPoint(x: 0.88, y: 0.12)
        pinkGlow.endPoint = CGPoint(x: 0.25, y: 0.72)
        layer.addSublayer(pinkGlow)

        cyanGlow.type = .radial
        cyanGlow.colors = [
            UIColor(hex: 0x23ADE5, alpha: 0.06).cgColor,
            UIColor(hex: 0x23ADE5, alpha: 0.0).cgColor,
        ]
        cyanGlow.startPoint = CGPoint(x: 0.12, y: 0.88)
        cyanGlow.endPoint = CGPoint(x: 0.72, y: 0.28)
        layer.addSublayer(cyanGlow)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        baseGradient.frame = bounds
        pinkGlow.frame = bounds
        cyanGlow.frame = bounds
        CATransaction.commit()
    }
}
