//
//  CinemaStyle.swift
//  BilibiliLive
//

import UIKit

/// The cinema hall keeps its own dark palette so artwork reads the same in both app themes.
enum CinemaStyle {
    static let base = UIColor(hex: 0x07070A)
    static let placeholder = UIColor(hex: 0x1A1A20)
    static let textPrimary = UIColor(hex: 0xF5F5F7)
    static let textSecondary = UIColor(white: 1.0, alpha: 0.74)
    static let textTertiary = UIColor(white: 1.0, alpha: 0.58)
    static let textOnFocus = UIColor(hex: 0x0E0E12)
    static let rating = UIColor(hex: 0xFFC857)
    static let hairline = UIColor(white: 1.0, alpha: 0.12)

    static let margin: CGFloat = 90
    static let pillHeight: CGFloat = 66
    static let actionHeight: CGFloat = 72

    static var glow: UIColor {
        switch Settings.themeAccentStyle {
        case .pink:
            return BLTheme.brandPink
        case .blue:
            return BLTheme.brandBlue
        case .white:
            return .white
        }
    }

    /// Preserve the original image path, query and encoding.
    static func imageURL(_ raw: String?) -> URL? {
        guard var text = raw else { return nil }
        if text.hasPrefix("//") {
            text = "https:" + text
        } else if text.hasPrefix("http://") {
            text = "https://" + String(text.dropFirst("http://".count))
        }
        guard let url = URL(string: text), url.scheme == "https", url.host?.isEmpty == false else { return nil }
        return url
    }
}

extension CinemaSeason {
    func cinemaMeta(font: UIFont, showsSubtitle: Bool) -> NSAttributedString {
        let result = NSMutableAttributedString()
        if let rating {
            result.append(NSAttributedString(string: rating, attributes: [
                .font: font,
                .foregroundColor: CinemaStyle.rating,
            ]))
        }
        let detail = showsSubtitle ? subtitle ?? episodeInfo : episodeInfo ?? subtitle
        if let text = detail ?? badge {
            let prefix = result.length > 0 ? " · " : ""
            result.append(NSAttributedString(string: prefix + text, attributes: [
                .font: font,
                .foregroundColor: CinemaStyle.textSecondary,
            ]))
        }
        return result
    }
}
