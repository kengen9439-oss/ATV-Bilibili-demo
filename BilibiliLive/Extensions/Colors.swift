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
    static let canvasBase = UIColor(hex: 0x0A0A0D)
    static let canvasMid = UIColor(hex: 0x111116)
    static let canvasDeep = UIColor(hex: 0x060608)
    static let accentPink = UIColor(hex: 0xFB7299)
    static let accentCyan = UIColor(hex: 0x38BDF8)
    static let textPrimary = UIColor(hex: 0xF5F5F7)
    static let textSecondary = UIColor(white: 1.0, alpha: 0.66)
    static let textMuted = UIColor(white: 1.0, alpha: 0.45)
    static let textOnLight = UIColor(hex: 0x0E0E12)
    static let glassSurface = UIColor(white: 1.0, alpha: 0.06)
    static let glassSurfaceHover = UIColor(white: 1.0, alpha: 0.12)
    static let sidebarPanelFill = UIColor(hex: 0x121216, alpha: 0.72)
    static let hairlineBorder = UIColor(white: 1.0, alpha: 0.10)
    static let focusSurface = UIColor(white: 1.0, alpha: 0.96)
    static let selectedTintFill = UIColor(white: 1.0, alpha: 0.13)
    static let selectedTintBorder = UIColor(white: 1.0, alpha: 0.18)
    static let cardPlaceholder = UIColor(hex: 0x18181E)

    static func installBackdrop(on view: UIView) {
        guard !view.subviews.contains(where: { $0 is BLAmbientBackdropView }) else { return }
        let backdrop = BLAmbientBackdropView(frame: view.bounds)
        backdrop.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.insertSubview(backdrop, at: 0)
    }
}

final class BLAmbientBackdropView: UIView {
    private let baseGradient = CAGradientLayer()
    private let topGlow = CAGradientLayer()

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
            UIColor(hex: 0x131318).cgColor,
            UIColor(hex: 0x0B0B0F).cgColor,
            UIColor(hex: 0x060608).cgColor,
        ]
        baseGradient.locations = [0.0, 0.5, 1.0]
        baseGradient.startPoint = CGPoint(x: 0.0, y: 0.0)
        baseGradient.endPoint = CGPoint(x: 1.0, y: 1.0)
        layer.addSublayer(baseGradient)

        topGlow.type = .radial
        topGlow.colors = [
            UIColor(white: 1.0, alpha: 0.035).cgColor,
            UIColor(white: 1.0, alpha: 0.0).cgColor,
        ]
        topGlow.startPoint = CGPoint(x: 0.5, y: 0.0)
        topGlow.endPoint = CGPoint(x: 0.5, y: 0.65)
        layer.addSublayer(topGlow)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        baseGradient.frame = bounds
        topGlow.frame = bounds
        CATransaction.commit()
    }
}
