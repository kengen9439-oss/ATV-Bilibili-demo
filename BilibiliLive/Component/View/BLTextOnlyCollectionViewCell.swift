//
//  BLTextOnlyCollectionViewCell.swift
//  BilibiliLive
//
//  Created by yicheng on 2022/10/24.
//

import Foundation
import SnapKit
import UIKit

class BLTextOnlyCollectionViewCell: BLMotionCollectionViewCell {
    private let effectView = UIVisualEffectView(effect: UIBlurEffect(style: BLTheme.glassBlurStyle))
    private let selectedWhiteView = UIView()
    let titleLabel = UILabel()

    override func setup() {
        super.setup()
        scaleFactor = 1.12
        contentView.addSubview(effectView)
        effectView.snp.makeConstraints { make in
            make.edges.equalToSuperview()
        }
        selectedWhiteView.backgroundColor = BLTheme.focusSurface
        selectedWhiteView.isHidden = !isFocused
        effectView.contentView.addSubview(selectedWhiteView)
        selectedWhiteView.snp.makeConstraints { make in
            make.edges.equalToSuperview()
        }
        effectView.contentView.addSubview(titleLabel)
        titleLabel.snp.makeConstraints { make in
            make.centerX.centerY.equalToSuperview()
            make.leading.trailing.equalToSuperview().inset(20)
            make.top.bottom.lessThanOrEqualToSuperview().inset(8)
        }
        titleLabel.textColor = BLTheme.textPrimary
        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 2
        titleLabel.font = UIFont.systemFont(ofSize: 26, weight: .medium)
        effectView.contentView.backgroundColor = BLTheme.glassTintSubtle
        effectView.layer.cornerRadius = 16
        effectView.layer.cornerCurve = .continuous
        effectView.layer.borderWidth = 1
        effectView.layer.borderColor = BLTheme.glassRim.cgColor
        effectView.clipsToBounds = true
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOffset = CGSize(width: 0, height: 10)
        layer.shadowRadius = 18
        layer.shadowOpacity = 0
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        guard !isFocused else { return }
        selectedWhiteView.isHidden = true
        titleLabel.textColor = BLTheme.textPrimary
        effectView.layer.borderWidth = 1
        effectView.layer.borderColor = BLTheme.glassRim.cgColor
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        coordinator.addCoordinatedAnimations {
            self.selectedWhiteView.backgroundColor = BLTheme.focusSurface
            self.selectedWhiteView.isHidden = !self.isFocused
            self.titleLabel.textColor = self.isFocused ? BLTheme.focusForeground : BLTheme.textPrimary
            self.effectView.layer.borderWidth = self.isFocused ? 2.0 : 1.0
            self.effectView.layer.borderColor = self.isFocused
                ? BLTheme.focusBorder.cgColor
                : BLTheme.glassRim.cgColor
            self.layer.shadowColor = self.isFocused ? BLTheme.focusGlowColor.cgColor : UIColor.black.cgColor
            self.layer.shadowOpacity = self.isFocused ? BLTheme.focusShadowOpacity : 0
        }
    }
}
