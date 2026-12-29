//
//  FeedFlowListCell.swift
//  BilibiliLive
//

import Kingfisher
import SnapKit
import UIKit

final class FeedFlowListCell: BLMotionCollectionViewCell {
    static let reuseID = String(describing: FeedFlowListCell.self)

    var onLongPress: (() -> Void)?

    private let blurBackgroundView = UIVisualEffectView(effect: UIBlurEffect(style: .dark))
    private let accentBar = UIView()
    private let imageView = UIImageView()
    private let titleLabel = UILabel()
    private let metaLabel = UILabel()
    private let overlayView = BLOverlayView()
    private var isCurrent = false

    override func setup() {
        super.setup()
        scaleFactor = 1.04
        let longpress = UILongPressGestureRecognizer(target: self, action: #selector(actionLongPress(sender:)))
        addGestureRecognizer(longpress)

        contentView.addSubview(blurBackgroundView)
        blurBackgroundView.snp.makeConstraints { make in
            make.edges.equalToSuperview()
        }
        blurBackgroundView.layer.cornerRadius = 20
        blurBackgroundView.layer.cornerCurve = .continuous
        blurBackgroundView.layer.borderWidth = 1
        blurBackgroundView.clipsToBounds = true

        accentBar.backgroundColor = BLTheme.accentPink
        accentBar.layer.cornerRadius = 2
        accentBar.layer.cornerCurve = .continuous
        blurBackgroundView.contentView.addSubview(accentBar)
        accentBar.snp.makeConstraints { make in
            make.leading.equalToSuperview().offset(6)
            make.centerY.equalToSuperview()
            make.width.equalTo(4)
            make.height.equalTo(44)
        }

        blurBackgroundView.contentView.addSubview(imageView)
        imageView.snp.makeConstraints { make in
            make.leading.equalToSuperview().offset(16)
            make.top.bottom.equalToSuperview().inset(12)
            make.width.equalTo(186)
        }
        imageView.layer.cornerRadius = 14
        imageView.layer.cornerCurve = .continuous
        imageView.clipsToBounds = true
        imageView.contentMode = .scaleAspectFill

        imageView.addSubview(overlayView)
        overlayView.snp.makeConstraints { make in
            make.edges.equalToSuperview()
        }
        overlayView.fontSize = 14

        blurBackgroundView.contentView.addSubview(titleLabel)
        blurBackgroundView.contentView.addSubview(metaLabel)

        titleLabel.snp.makeConstraints { make in
            make.top.equalToSuperview().offset(18)
            make.leading.equalTo(imageView.snp.trailing).offset(16)
            make.trailing.equalToSuperview().offset(-18)
        }
        titleLabel.font = .systemFont(ofSize: 25, weight: .semibold)
        titleLabel.textColor = .white
        titleLabel.numberOfLines = 2
        titleLabel.lineBreakMode = .byTruncatingTail

        metaLabel.snp.makeConstraints { make in
            make.leading.equalTo(titleLabel)
            make.trailing.equalTo(titleLabel)
            make.bottom.equalToSuperview().offset(-18)
        }
        metaLabel.font = .systemFont(ofSize: 20, weight: .medium)
        metaLabel.textColor = UIColor(white: 1.0, alpha: 0.72)
        metaLabel.numberOfLines = 1
    }

    func configure(with item: FeedFlowItem, isCurrent: Bool) {
        titleLabel.text = item.title
        metaLabel.text = item.listMetaText
        self.isCurrent = isCurrent

        imageView.kf.setImage(with: item.coverURL,
                              options: [.processor(DownsamplingImageProcessor(size: CGSize(width: 372, height: 248)))])

        var leftItems = [DisplayOverlay.DisplayOverlayItem]()
        var rightItems = [DisplayOverlay.DisplayOverlayItem]()
        if !item.viewCountText.isEmpty && !item.viewCountText.contains(":") {
            leftItems.append(DisplayOverlay.DisplayOverlayItem(icon: "play.rectangle",
                                                               text: item.viewCountText.replacingOccurrences(of: "观看", with: "")))
        } else if !item.danmakuCountText.isEmpty && !item.danmakuCountText.contains(":") {
            leftItems.append(DisplayOverlay.DisplayOverlayItem(icon: "play.rectangle",
                                                               text: item.danmakuCountText.replacingOccurrences(of: "观看", with: "")))
        }
        if !item.durationText.isEmpty {
            rightItems.append(DisplayOverlay.DisplayOverlayItem(icon: nil, text: item.durationText))
        }

        overlayView.configure(DisplayOverlay(leftItems: leftItems, rightItems: rightItems))
        overlayView.isHidden = leftItems.isEmpty && rightItems.isEmpty
        updateAppearance()
    }

    func setCurrent(_ current: Bool) {
        guard isCurrent != current else { return }
        isCurrent = current
        updateAppearance()
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        coordinator.addCoordinatedAnimations {
            self.updateAppearance()
        }
    }

    @objc private func actionLongPress(sender: UILongPressGestureRecognizer) {
        guard sender.state == .began else { return }
        onLongPress?()
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        onLongPress = nil
        imageView.kf.cancelDownloadTask()
        imageView.image = nil
    }

    private func updateAppearance() {
        if isFocused {
            blurBackgroundView.contentView.backgroundColor = BLTheme.focusSurface
            blurBackgroundView.layer.borderWidth = 2.0
            blurBackgroundView.layer.borderColor = BLTheme.focusBorder.cgColor
            titleLabel.textColor = BLTheme.focusForeground
            metaLabel.textColor = BLTheme.focusSecondaryForeground
            accentBar.backgroundColor = BLTheme.focusForeground
            accentBar.alpha = 1
            layer.shadowColor = BLTheme.focusGlowColor.cgColor
            layer.shadowOpacity = BLTheme.focusShadowOpacity
            layer.shadowRadius = 20
        } else if isCurrent {
            blurBackgroundView.contentView.backgroundColor = BLTheme.selectedTintFill
            blurBackgroundView.layer.borderWidth = 1.5
            blurBackgroundView.layer.borderColor = BLTheme.selectedTintBorder.cgColor
            titleLabel.textColor = .white
            metaLabel.textColor = UIColor(white: 1.0, alpha: 0.80)
            accentBar.backgroundColor = BLTheme.accentColor
            accentBar.alpha = 1
            layer.shadowOpacity = 0
        } else {
            blurBackgroundView.contentView.backgroundColor = UIColor(hex: 0x101014, alpha: 0.16)
            blurBackgroundView.layer.borderWidth = 1.0
            blurBackgroundView.layer.borderColor = UIColor(white: 1.0, alpha: 0.18).cgColor
            titleLabel.textColor = UIColor(white: 1.0, alpha: 0.92)
            metaLabel.textColor = UIColor(white: 1.0, alpha: 0.68)
            accentBar.alpha = 0
            layer.shadowOpacity = 0
        }
    }
}
