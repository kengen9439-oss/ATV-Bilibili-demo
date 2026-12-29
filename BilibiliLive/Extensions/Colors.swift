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

extension ThemeAppearanceMode {
    var uiInterfaceStyle: UIUserInterfaceStyle {
        switch self {
        case .dark:
            return .dark
        case .light:
            return .light
        case .system:
            return .unspecified
        }
    }
}

enum BLTheme {
    static var isLightMode: Bool {
        switch Settings.themeAppearanceMode {
        case .dark:
            return false
        case .light:
            return true
        case .system:
            return UIScreen.main.traitCollection.userInterfaceStyle == .light
        }
    }

    static var glassBlurStyle: UIBlurEffect.Style {
        isLightMode ? .light : .dark
    }

    static var canvasBase: UIColor { isLightMode ? UIColor(hex: 0xF2F4F8) : UIColor(hex: 0x0A0A0D) }
    static var canvasMid: UIColor { isLightMode ? UIColor(hex: 0xE8ECF4) : UIColor(hex: 0x111116) }
    static var canvasDeep: UIColor { isLightMode ? UIColor(hex: 0xDDE3EE) : UIColor(hex: 0x060608) }
    static let brandPink = UIColor(hex: 0xFB7299)
    static let brandBlue = UIColor(hex: 0x00AEEC)
    static var accentCyan: UIColor { isLightMode ? UIColor(hex: 0x0284C7) : UIColor(hex: 0x38BDF8) }

    static var accentColor: UIColor {
        switch Settings.themeAccentStyle {
        case .pink:
            return brandPink
        case .blue:
            return brandBlue
        case .white:
            return isLightMode ? UIColor(hex: 0x1C1C24) : .white
        }
    }

    static var accentPink: UIColor { accentColor }
    static var textPrimary: UIColor { isLightMode ? UIColor(hex: 0x14141A) : UIColor(hex: 0xF5F5F7) }
    static var textSecondary: UIColor { isLightMode ? UIColor(hex: 0x14141A, alpha: 0.68) : UIColor(white: 1.0, alpha: 0.66) }
    static var textMuted: UIColor { isLightMode ? UIColor(hex: 0x14141A, alpha: 0.46) : UIColor(white: 1.0, alpha: 0.45) }
    static let textOnLight = UIColor(hex: 0x0E0E12)
    static var glassSurface: UIColor { isLightMode ? UIColor(white: 1.0, alpha: 0.56) : UIColor(white: 1.0, alpha: 0.06) }
    static var glassSurfaceHover: UIColor { isLightMode ? UIColor(white: 1.0, alpha: 0.78) : UIColor(white: 1.0, alpha: 0.12) }
    static var sidebarPanelFill: UIColor { isLightMode ? UIColor(white: 1.0, alpha: 0.64) : UIColor(hex: 0x121216, alpha: 0.72) }
    static var hairlineBorder: UIColor { isLightMode ? UIColor.black.withAlphaComponent(0.09) : UIColor(white: 1.0, alpha: 0.10) }
    static var focusSurface: UIColor {
        switch Settings.themeAccentStyle {
        case .pink:
            return brandPink.withAlphaComponent(0.92)
        case .blue:
            return brandBlue.withAlphaComponent(0.92)
        case .white:
            return isLightMode ? UIColor(hex: 0x1C1C24, alpha: 0.94) : UIColor(white: 1.0, alpha: 0.95)
        }
    }

    static var focusForeground: UIColor {
        switch Settings.themeAccentStyle {
        case .pink, .blue:
            return .white
        case .white:
            return isLightMode ? .white : textOnLight
        }
    }

    static var focusSecondaryForeground: UIColor {
        switch Settings.themeAccentStyle {
        case .pink, .blue:
            return UIColor(white: 1.0, alpha: 0.88)
        case .white:
            return isLightMode ? UIColor(white: 1.0, alpha: 0.84) : UIColor(hex: 0x33333D)
        }
    }

    static var badgeTextColor: UIColor {
        (Settings.themeAccentStyle == .white && !isLightMode) ? textOnLight : .white
    }

    static var selectedTintFill: UIColor {
        if Settings.themeAccentStyle == .white {
            return isLightMode ? UIColor.black.withAlphaComponent(0.08) : UIColor(white: 1.0, alpha: 0.14)
        }
        return accentColor.withAlphaComponent(isLightMode ? 0.14 : 0.18)
    }

    static var selectedTintBorder: UIColor {
        if Settings.themeAccentStyle == .white {
            return isLightMode ? UIColor.black.withAlphaComponent(0.24) : UIColor(white: 1.0, alpha: 0.30)
        }
        return accentColor.withAlphaComponent(0.65)
    }

    static var cardPlaceholder: UIColor { isLightMode ? UIColor(hex: 0xE2E6F0) : UIColor(hex: 0x18181E) }
    static var glassTintSubtle: UIColor { isLightMode ? UIColor(white: 1.0, alpha: 0.62) : UIColor(hex: 0x16161C, alpha: 0.20) }
    static var glassTintElevated: UIColor { isLightMode ? UIColor(white: 1.0, alpha: 0.84) : UIColor(white: 1.0, alpha: 0.12) }
    static let glassTintHUD = UIColor(hex: 0x101015, alpha: 0.28)
    static var detailOverlayTint: UIColor { isLightMode ? UIColor(hex: 0xF4F6FA, alpha: 0.72) : UIColor(hex: 0x0B0B0E, alpha: 0.34) }
    static var cardSurface: UIColor { isLightMode ? UIColor(white: 1.0, alpha: 0.84) : UIColor(hex: 0x18181E, alpha: 0.72) }
    static var glassRim: UIColor { isLightMode ? UIColor.black.withAlphaComponent(0.09) : UIColor(white: 1.0, alpha: 0.15) }
    static var glassRimStrong: UIColor { isLightMode ? UIColor.black.withAlphaComponent(0.18) : UIColor(white: 1.0, alpha: 0.28) }
    static var focusBorder: UIColor {
        accentColor.withAlphaComponent(0.96)
    }

    static var focusGlowColor: UIColor {
        accentColor
    }

    static var focusShadowOpacity: Float {
        if isLightMode {
            return Settings.themeAccentStyle == .white ? 0.28 : 0.45
        }
        return Settings.themeAccentStyle == .white ? 0.38 : 0.62
    }

    static func makeGlassView(cornerRadius: CGFloat,
                              tint: UIColor? = nil,
                              borderColor: UIColor? = nil,
                              forceDark: Bool = false) -> UIVisualEffectView
    {
        let effectStyle: UIBlurEffect.Style = forceDark ? .dark : glassBlurStyle
        let resolvedTint = tint ?? (forceDark ? glassTintHUD : glassTintSubtle)
        let resolvedBorder = borderColor ?? (forceDark ? UIColor(white: 1.0, alpha: 0.18) : glassRim)
        let view = UIVisualEffectView(effect: UIBlurEffect(style: effectStyle))
        view.contentView.backgroundColor = resolvedTint
        view.layer.cornerRadius = cornerRadius
        view.layer.cornerCurve = .continuous
        view.layer.borderWidth = 1
        view.layer.borderColor = resolvedBorder.cgColor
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
        let didDraw = bitmap.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) -> Bool in
            guard let context = CGContext(data: bytes.baseAddress,
                                          width: size,
                                          height: size,
                                          bitsPerComponent: 8,
                                          bytesPerRow: size * 4,
                                          space: colorSpace,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: size, height: size))
            return true
        }
        guard didDraw else { return nil }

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

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    private func setup() {
        isUserInteractionEnabled = false
        baseGradient.locations = [0.0, 0.52, 1.0]
        baseGradient.startPoint = CGPoint(x: 0.0, y: 0.0)
        baseGradient.endPoint = CGPoint(x: 1.0, y: 1.0)
        layer.addSublayer(baseGradient)

        topGlow.type = .radial
        topGlow.startPoint = CGPoint(x: 0.22, y: 0.12)
        topGlow.endPoint = CGPoint(x: 0.72, y: 0.72)
        layer.addSublayer(topGlow)

        bottomGlow.type = .radial
        bottomGlow.startPoint = CGPoint(x: 0.88, y: 0.90)
        bottomGlow.endPoint = CGPoint(x: 0.35, y: 0.28)
        layer.addSublayer(bottomGlow)

        applyPalette()

        NotificationCenter.default.addObserver(self,
                                               selector: #selector(handleThemeAccentChanged),
                                               name: .themeAccentDidChange,
                                               object: nil)
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.userInterfaceStyle != traitCollection.userInterfaceStyle {
            applyPalette()
        }
    }

    @objc private func handleThemeAccentChanged() {
        applyPalette()
    }

    private func applyPalette() {
        backgroundColor = BLTheme.canvasBase
        if BLTheme.isLightMode {
            baseGradient.colors = [
                UIColor(hex: 0xF7F8FC).cgColor,
                UIColor(hex: 0xEEF1F7).cgColor,
                UIColor(hex: 0xE3E8F2).cgColor,
            ]
            topGlow.colors = [
                UIColor.white.withAlphaComponent(0.75).cgColor,
                UIColor.white.withAlphaComponent(0.0).cgColor,
            ]
            let alpha: CGFloat = Settings.themeAccentStyle == .white ? 0.05 : 0.11
            bottomGlow.colors = [
                BLTheme.accentColor.withAlphaComponent(alpha).cgColor,
                BLTheme.accentColor.withAlphaComponent(0.0).cgColor,
            ]
        } else {
            baseGradient.colors = [
                UIColor(hex: 0x1B1B22).cgColor,
                UIColor(hex: 0x101015).cgColor,
                UIColor(hex: 0x07070A).cgColor,
            ]
            topGlow.colors = [
                UIColor(white: 1.0, alpha: 0.085).cgColor,
                UIColor(white: 1.0, alpha: 0.0).cgColor,
            ]
            let alpha: CGFloat = Settings.themeAccentStyle == .white ? 0.055 : 0.105
            bottomGlow.colors = [
                BLTheme.accentColor.withAlphaComponent(alpha).cgColor,
                BLTheme.accentColor.withAlphaComponent(0.0).cgColor,
            ]
        }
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
            let glowAlpha: CGFloat = BLTheme.isLightMode ? 0.14 : 0.11
            newColors = [
                color.withAlphaComponent(glowAlpha).cgColor,
                color.withAlphaComponent(0.0).cgColor,
            ]
        } else if BLTheme.isLightMode {
            newColors = [
                UIColor.white.withAlphaComponent(0.75).cgColor,
                UIColor.white.withAlphaComponent(0.0).cgColor,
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

enum BLPlayerIconFactory {
    static func danmakuIcon(enabled: Bool) -> UIImage {
        let size = CGSize(width: 42, height: 34)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2.0
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        let image = renderer.image { ctx in
            let cg = ctx.cgContext
            let rect = CGRect(x: 3, y: 3, width: size.width - 6, height: size.height - 6)
            let pillPath = UIBezierPath(roundedRect: rect, cornerRadius: 8)
            let text = "弹" as NSString
            let font = UIFont.systemFont(ofSize: 18, weight: .heavy)
            let textAttrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: UIColor.black,
            ]
            let textSize = text.size(withAttributes: textAttrs)
            let textOrigin = CGPoint(x: (size.width - textSize.width) / 2,
                                     y: (size.height - textSize.height) / 2)

            if enabled {
                UIColor.black.setFill()
                pillPath.fill()
                cg.saveGState()
                cg.setBlendMode(.clear)
                text.draw(at: textOrigin, withAttributes: textAttrs)
                cg.restoreGState()
            } else {
                UIColor.black.setStroke()
                pillPath.lineWidth = 2.4
                pillPath.stroke()
                text.draw(at: textOrigin, withAttributes: textAttrs)

                // Clear halo behind diagonal slash so the off-state is unmistakable from across the room
                let slashStart = CGPoint(x: 5, y: 3)
                let slashEnd = CGPoint(x: size.width - 5, y: size.height - 3)
                cg.saveGState()
                cg.setBlendMode(.clear)
                let halo = UIBezierPath()
                halo.move(to: slashStart)
                halo.addLine(to: slashEnd)
                halo.lineWidth = 5.4
                halo.lineCapStyle = .round
                UIColor.black.setStroke()
                halo.stroke()
                cg.restoreGState()

                let slash = UIBezierPath()
                slash.move(to: slashStart)
                slash.addLine(to: slashEnd)
                slash.lineWidth = 2.8
                slash.lineCapStyle = .round
                UIColor.black.setStroke()
                slash.stroke()
            }
        }
        return image.withRenderingMode(.alwaysTemplate)
    }

    static func resolutionBadge(text: String) -> UIImage {
        let label = text.isEmpty ? "HD" : text
        let size = CGSize(width: 46, height: 32)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2.0
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        let image = renderer.image { _ in
            let rect = CGRect(x: 2.5, y: 2.5, width: size.width - 5, height: size.height - 5)
            let border = UIBezierPath(roundedRect: rect, cornerRadius: 7)
            border.lineWidth = 2.5
            UIColor.black.setStroke()
            border.stroke()

            let fontSize: CGFloat
            switch label.count {
            case 0...2:
                fontSize = 15.5
            case 3:
                fontSize = 13.0
            default:
                fontSize = 11.5
            }
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: fontSize, weight: .heavy),
                .foregroundColor: UIColor.black,
            ]
            let nsLabel = label as NSString
            let textSize = nsLabel.size(withAttributes: attrs)
            let origin = CGPoint(x: (size.width - textSize.width) / 2,
                                 y: (size.height - textSize.height) / 2)
            nsLabel.draw(at: origin, withAttributes: attrs)
        }
        return image.withRenderingMode(.alwaysTemplate)
    }
}
