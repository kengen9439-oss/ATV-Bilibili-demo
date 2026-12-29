//
//  Replys+AttritubedString.swift
//  BilibiliLive
//
//  Created by yicheng on 9/11/2024.
//

import Kingfisher
import UIKit

extension Replys.Reply {
    @MainActor func createAttributedString(displayView: UIView) -> NSAttributedString? {
        guard let emote = content.emote, !emote.isEmpty else {
            return nil
        }
        let attr = NSMutableAttributedString(string: content.message)
        for (tag, emote) in emote {
            guard !tag.isEmpty, let url = URL(string: emote.url) else { continue }
            let text = attr.string
            let ranges = text.ranges(of: tag).map { NSRange($0, in: text) }
            let descender: CGFloat
            if let label = displayView as? UILabel {
                descender = label.font.descender
            } else {
                descender = -5
            }
            let emoteSize = 36.0
            for range in ranges.reversed() {
                let textAttachment = NSTextAttachment()
                let textAttachmentString = NSMutableAttributedString(attachment: textAttachment)
                textAttachmentString.append(NSAttributedString(string: " ", attributes: [.font: UIFont.systemFont(ofSize: 10)]))
                attr.replaceCharacters(in: range, with: textAttachmentString)
                KF.url(url)
                    .resizing(referenceSize: CGSize(width: emoteSize, height: emoteSize))
                    .onSuccess { [weak textAttachment] res in
                        guard let textAttachment = textAttachment else { return }
                        textAttachment.bounds = CGRect(x: 0, y: descender, width: emoteSize, height: emoteSize)
                    }
                    .set(to: textAttachment, attributedView: displayView)
            }
        }
        return attr
    }
}
