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

    /// Asks the image CDN for a size that fits the slot instead of decoding the full original.
    static func imageURL(_ raw: String?, width: Int, height: Int) -> URL? {
        guard let raw, !raw.isEmpty else { return nil }
        var text = raw
        if text.hasPrefix("//") {
            text = "https:" + text
        } else if text.hasPrefix("http://") {
            text = "https://" + String(text.dropFirst("http://".count))
        }
        if text.contains(".hdslb.com/"), !text.contains("@") {
            text += "@\(width)w_\(height)h_1c.jpg"
        }
        return URL(string: text)
    }
}

extension CinemaSeason {
    private var ratingText: String? {
        guard let rating, !rating.isEmpty else { return nil }
        return rating
    }

    var cinemaPosterURL: URL? {
        CinemaStyle.imageURL(cover.absoluteString, width: 480, height: 640)
    }

    var cinemaHeroURL: URL? {
        let wide = [ss_horizontal_cover, new_ep.cover].compactMap { $0 }.first { !$0.isEmpty }
        return CinemaStyle.imageURL(wide ?? cover.absoluteString, width: 1920, height: 1080)
    }

    /// "9.6分 · 电影 · 大会员 · 更新至第12话", with the score highlighted.
    func cinemaMeta(font: UIFont, category: String? = nil, includesBadge: Bool = false) -> NSAttributedString {
        let result = NSMutableAttributedString()
        if let ratingText {
            result.append(NSAttributedString(string: ratingText, attributes: [
                .font: font,
                .foregroundColor: CinemaStyle.rating,
            ]))
        }
        let details = [category, includesBadge ? badge : nil, new_ep.index_show]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
        if !details.isEmpty {
            let prefix = result.length > 0 ? " · " : ""
            result.append(NSAttributedString(string: prefix + details, attributes: [
                .font: font,
                .foregroundColor: CinemaStyle.textSecondary,
            ]))
        }
        return result
    }
}
