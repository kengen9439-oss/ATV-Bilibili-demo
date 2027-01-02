//
//  CinemaPosterCell.swift
//  BilibiliLive
//

import Kingfisher
import MarqueeLabel
import SnapKit
import UIKit

/// Portrait poster with the title and score underneath.
class CinemaPosterCell: BLMotionCollectionViewCell {
    /// Height taken by the two text lines below the 3:4 poster.
    static let captionHeight: CGFloat = 84

    let posterView = UIImageView()
    private let titleLabel = MarqueeLabel()
    private let metaLabel = UILabel()
    private var posterLeading: Constraint?
    private var posterURL: URL?
    private var isPosterActive = false

    override func setup() {
        super.setup()
        scaleFactor = 1.08

        // The motion cell outlines its shadow from the first subview, so the poster goes in first.
        contentView.addSubview(posterView)
        posterView.backgroundColor = CinemaStyle.placeholder
        posterView.contentMode = .scaleAspectFill
        posterView.clipsToBounds = true
        posterView.layer.cornerRadius = 16
        posterView.layer.cornerCurve = .continuous
        posterView.layer.borderWidth = 1
        posterView.layer.borderColor = CinemaStyle.hairline.cgColor
        posterView.snp.makeConstraints { make in
            make.top.trailing.equalToSuperview()
            posterLeading = make.leading.equalToSuperview().constraint
            make.height.equalTo(posterView.snp.width).multipliedBy(4.0 / 3.0)
        }

        contentView.addSubview(titleLabel)
        titleLabel.font = .systemFont(ofSize: 28, weight: .semibold)
        titleLabel.textColor = CinemaStyle.textPrimary
        titleLabel.fadeLength = 18
        titleLabel.holdScrolling = true
        titleLabel.snp.makeConstraints { make in
            make.top.equalTo(posterView.snp.bottom).offset(14)
            make.leading.trailing.equalTo(posterView)
            make.height.equalTo(36)
        }

        contentView.addSubview(metaLabel)
        metaLabel.lineBreakMode = .byTruncatingTail
        metaLabel.snp.makeConstraints { make in
            make.top.equalTo(titleLabel.snp.bottom).offset(4)
            make.leading.trailing.equalTo(posterView)
            make.height.equalTo(28)
        }

        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    func setPosterInset(_ inset: CGFloat) {
        posterLeading?.update(offset: inset)
    }

    func configure(season: CinemaSeason) {
        titleLabel.text = season.title
        let meta = season.cinemaMeta(font: .systemFont(ofSize: 22, weight: .medium))
        metaLabel.attributedText = meta
        accessibilityLabel = season.title + "，" + meta.string
        setPosterActive(false)
        posterURL = season.cinemaPosterURL
    }

    /// Offscreen posters drop their bitmap so a hundred-item wall stays light on memory.
    func setPosterActive(_ active: Bool) {
        guard active != isPosterActive else { return }
        isPosterActive = active
        if active {
            posterView.kf.setImage(with: posterURL, options: [
                .processor(DownsamplingImageProcessor(size: CGSize(width: 480, height: 640))),
                .transition(.fade(0.2)),
            ])
        } else {
            posterView.kf.cancelDownloadTask()
            posterView.kf.setImage(with: nil as URL?)
        }
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        coordinator.addCoordinatedAnimations {
            self.applyFocusAppearance()
        }
        if isFocused {
            titleLabel.holdScrolling = false
            titleLabel.restartLabel()
        } else {
            stopMarquee()
        }
    }

    func applyFocusAppearance() {
        posterView.layer.borderWidth = isFocused ? 4 : 1
        posterView.layer.borderColor = isFocused ? UIColor.white.cgColor : CinemaStyle.hairline.cgColor
        layer.shadowColor = isFocused ? CinemaStyle.glow.cgColor : UIColor.black.cgColor
        layer.shadowOpacity = isFocused ? 0.45 : 0
        layer.shadowRadius = isFocused ? 26 : 0
    }

    private func stopMarquee() {
        titleLabel.shutdownLabel()
        titleLabel.holdScrolling = true
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        setPosterActive(false)
        posterURL = nil
        stopMarquee()
        applyFocusAppearance()
    }
}

/// Chart card: an oversized rank numeral tucked behind the poster's left edge.
final class CinemaRankCell: CinemaPosterCell {
    static let posterWidth: CGFloat = 264
    static let cellHeight: CGFloat = posterWidth * 4 / 3 + CinemaPosterCell.captionHeight

    private static let overlap: CGFloat = 30
    private let rankLabel = UILabel()

    private static func numeralInset(rank: Int) -> CGFloat {
        rank >= 10 ? 270 : 150
    }

    static func cellWidth(rank: Int) -> CGFloat {
        numeralInset(rank: rank) + posterWidth
    }

    override func setup() {
        super.setup()
        contentView.addSubview(rankLabel)
        rankLabel.layer.zPosition = -1
        rankLabel.isAccessibilityElement = false
        rankLabel.textAlignment = .right
        rankLabel.snp.makeConstraints { make in
            make.trailing.equalTo(posterView.snp.leading).offset(Self.overlap)
            make.lastBaseline.equalTo(posterView.snp.bottom).offset(-6)
        }
    }

    func configure(season: CinemaSeason, rank: Int) {
        configure(season: season)
        setPosterInset(Self.numeralInset(rank: rank))
        rankLabel.attributedText = NSAttributedString(string: "\(rank)", attributes: [
            .font: UIFont.systemFont(ofSize: 250, weight: .heavy),
            .kern: rank >= 10 ? -18 : 0,
        ])
        accessibilityLabel = "第\(rank)名，" + (accessibilityLabel ?? season.title)
        applyFocusAppearance()
    }

    override func applyFocusAppearance() {
        super.applyFocusAppearance()
        rankLabel.textColor = isFocused ? .white : UIColor(white: 1.0, alpha: 0.26)
    }
}
