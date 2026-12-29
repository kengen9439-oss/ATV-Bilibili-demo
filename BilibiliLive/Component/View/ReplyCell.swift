//
// Created by Yam on 2024/6/9.
//

import Kingfisher
import UIKit

class ReplyCell: UICollectionViewCell {
    class var identifier: String {
        return String(describing: Self.self)
    }

    @IBOutlet var avatarImageView: UIImageView!
    @IBOutlet var userNameLabel: UILabel!
    @IBOutlet var contenLabel: UILabel!

    override func awakeFromNib() {
        super.awakeFromNib()
        userNameLabel.textColor = BLTheme.textPrimary
        userNameLabel.font = .systemFont(ofSize: 28, weight: .semibold)
        contenLabel.textColor = BLTheme.textSecondary
        contenLabel.textAlignment = .left
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        avatarImageView.kf.cancelDownloadTask()
        avatarImageView.image = nil
        userNameLabel.text = nil
        contenLabel.attributedText = nil
        contenLabel.text = nil
    }

    func config(replay: Replys.Reply) {
        avatarImageView.kf.cancelDownloadTask()
        let processor = DownsamplingImageProcessor(size: CGSize(width: 80, height: 80))
            |> RoundCornerImageProcessor(radius: .widthFraction(0.5))
        avatarImageView.kf.setImage(
            with: URL(string: replay.member.avatar),
            options: [
                .processor(processor),
                .cacheSerializer(FormatIndicatedCacheSerializer.png),
            ]
        )
        userNameLabel.text = replay.member.uname
        if let attr = replay.createAttributedString(displayView: contenLabel) {
            contenLabel.attributedText = attr
        } else {
            contenLabel.text = replay.content.message
        }
    }
}
