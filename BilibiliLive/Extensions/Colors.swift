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
    static let glassTintSubtle = UIColor(hex: 0x16161C, alpha: 0.18)
    static let glassTintElevated = UIColor(white: 1.0, alpha: 0.12)
    static let glassTintHUD = UIColor(hex: 0x101015, alpha: 0.24)
    static let glassRim = UIColor(white: 1.0, alpha: 0.15)
    static let glassRimStrong = UIColor(white: 1.0, alpha: 0.28)
    static let focusBorder = UIColor(white: 1.0, alpha: 0.94)

    static func makeGlassView(cornerRadius: CGFloat,
                              tint: UIColor = glassTintSubtle,
                              borderColor: UIColor = glassRim) -> UIVisualEffectView
    {
        let view = UIVisualEffectView(effect: UIBlurEffect(style: .dark))
        view.contentView.backgroundColor = tint
        view.layer.cornerRadius = cornerRadius
        view.layer.cornerCurve = .continuous
        view.layer.borderWidth = 1
        view.layer.borderColor = borderColor.cgColor
        view.clipsToBounds = true
        return view
    }

    static func installBackdrop(on view: UIView) {
        guard !view.subviews.contains(where: { $0 is BLAmbientBackdropView }) else { return }
        let backdrop = BLAmbientBackdropView(frame: view.bounds)
        backdrop.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.insertSubview(backdrop, at: 0)
    }

    static func updateBackdropTint(_ color: UIColor?, on view: UIView?) {
        var current = view
        while let node = current {
            if let backdrop = node.subviews.first(where: { $0 is BLAmbientBackdropView }) as? BLAmbientBackdropView {
                backdrop.updateAmbientColor(color)
                return
            }
            current = node.superview
        }
        if let rootView = view?.window?.rootViewController?.view,
           let backdrop = rootView.subviews.first(where: { $0 is BLAmbientBackdropView }) as? BLAmbientBackdropView
        {
            backdrop.updateAmbientColor(color)
        }
    }
}

extension UIImage {
    func averageAmbientTint() -> UIColor? {
        guard let cgImage = cgImage else { return nil }
        let size = 4
        var bitmap = [UInt8](repeating: 0, count: size * size * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(data: &bitmap,
                                      width: size,
                                      height: size,
                                      bitsPerComponent: 8,
                                      bytesPerRow: size * 4,
                                      space: colorSpace,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else {
            return nil
        }
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: size, height: size))

        var totalR: CGFloat = 0
        var totalG: CGFloat = 0
        var totalB: CGFloat = 0
        var count: CGFloat = 0
        for i in stride(from: 0, to: bitmap.count, by: 4) {
            let a = CGFloat(bitmap[i + 3]) / 255.0
            guard a > 0.1 else { continue }
            totalR += CGFloat(bitmap[i]) / 255.0 / a
            totalG += CGFloat(bitmap[i + 1]) / 255.0 / a
            totalB += CGFloat(bitmap[i + 2]) / 255.0 / a
            count += 1
        }
        guard count > 0 else { return nil }
        let avg = UIColor(red: totalR / count, green: totalG / count, blue: totalB / count, alpha: 1.0)
        var h: CGFloat = 0
        var s: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        guard avg.getHue(&h, saturation: &s, brightness: &b, alpha: &a) else { return nil }
        let clampedS = min(s, 0.52)
        let clampedB = max(0.55, min(b, 0.85))
        return UIColor(hue: h, saturation: clampedS, brightness: clampedB, alpha: 1.0)
    }
}

final class BLAmbientBackdropView: UIView {
    private let baseGradient = CAGradientLayer()
    private let topGlow = CAGradientLayer()
    private let bottomGlow = CAGradientLayer()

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
            UIColor(hex: 0x1B1B21).cgColor,
            UIColor(hex: 0x101014).cgColor,
            UIColor(hex: 0x07070A).cgColor,
        ]
        baseGradient.locations = [0.0, 0.52, 1.0]
        baseGradient.startPoint = CGPoint(x: 0.0, y: 0.0)
        baseGradient.endPoint = CGPoint(x: 1.0, y: 1.0)
        layer.addSublayer(baseGradient)

        topGlow.type = .radial
        topGlow.colors = [
            UIColor(white: 1.0, alpha: 0.085).cgColor,
            UIColor(white: 1.0, alpha: 0.0).cgColor,
        ]
        topGlow.startPoint = CGPoint(x: 0.22, y: 0.12)
        topGlow.endPoint = CGPoint(x: 0.72, y: 0.72)
        layer.addSublayer(topGlow)

        bottomGlow.type = .radial
        bottomGlow.colors = [
            UIColor(hex: 0xFB7299, alpha: 0.045).cgColor,
            UIColor(hex: 0xFB7299, alpha: 0.0).cgColor,
        ]
        bottomGlow.startPoint = CGPoint(x: 0.88, y: 0.90)
        bottomGlow.endPoint = CGPoint(x: 0.42, y: 0.35)
        layer.addSublayer(bottomGlow)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        baseGradient.frame = bounds
        topGlow.frame = bounds
        bottomGlow.frame = bounds
        CATransaction.commit()
    }

    func updateAmbientColor(_ color: UIColor?) {
        let newColors: [CGColor]
        if let color {
            newColors = [
                color.withAlphaComponent(0.11).cgColor,
                color.withAlphaComponent(0.0).cgColor,
            ]
        } else {
            newColors = [
                UIColor(white: 1.0, alpha: 0.085).cgColor,
                UIColor(white: 1.0, alpha: 0.0).cgColor,
            ]
        }
        let fromColors = topGlow.presentation()?.colors ?? topGlow.colors
        topGlow.removeAnimation(forKey: "ambientTint")
        let animation = CABasicAnimation(keyPath: "colors")
        animation.fromValue = fromColors
        animation.toValue = newColors
        animation.duration = 0.45
        animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        topGlow.colors = newColors
        topGlow.add(animation, forKey: "ambientTint")
    }
}
