//
//  BLSettingLineCollectionViewCell.swift
//  BilibiliLive
//
//  Created by yicheng on 2022/10/29.
//

import SnapKit
import UIKit

class BLSettingLineCollectionViewCell: BLMotionCollectionViewCell {
    private let blurView = BLTheme.makeGlassView(cornerRadius: 14)
    private let indicatorBar = UIView()
    let titleLabel = UILabel()

    override var isSelected: Bool {
        didSet {
            updateView(animated: false)
        }
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    override func setup() {
        super.setup()
        scaleFactor = 1.03
        NotificationCenter.default.addObserver(self,
                                               selector: #selector(handleThemeAccentChanged),
                                               name: .themeAccentDidChange,
                                               object: nil)

        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOffset = CGSize(width: 0, height: 10)
        layer.shadowRadius = 18
        layer.shadowOpacity = 0

        blurView.isUserInteractionEnabled = false
        contentView.addSubview(blurView)
        blurView.snp.makeConstraints { make in
            make.edges.equalToSuperview()
        }

        indicatorBar.backgroundColor = BLTheme.accentPink
        indicatorBar.layer.cornerRadius = 2
        indicatorBar.layer.cornerCurve = .continuous
        blurView.contentView.addSubview(indicatorBar)
        indicatorBar.snp.makeConstraints { make in
            make.leading.equalToSuperview().offset(12)
            make.centerY.equalToSuperview()
            make.width.equalTo(4)
            make.height.equalTo(26)
        }

        blurView.contentView.addSubview(titleLabel)
        titleLabel.snp.makeConstraints { make in
            make.leading.equalToSuperview().offset(28)
            make.trailing.equalToSuperview().offset(-16)
            make.top.bottom.equalToSuperview().inset(8)
        }
        titleLabel.textAlignment = .left
        titleLabel.font = UIFont.systemFont(ofSize: 30, weight: .medium)
        titleLabel.lineBreakMode = .byTruncatingTail

        updateView(animated: false)
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        coordinator.addCoordinatedAnimations {
            self.updateView(animated: true)
        }
    }

    @objc private func handleThemeAccentChanged() {
        updateView(animated: false)
    }

    func updateView(animated: Bool = false) {
        if isFocused {
            blurView.contentView.backgroundColor = BLTheme.focusSurface
            blurView.layer.borderWidth = 1.5
            blurView.layer.borderColor = BLTheme.focusBorder.cgColor
            titleLabel.textColor = BLTheme.focusForeground
            titleLabel.font = UIFont.systemFont(ofSize: 30, weight: .bold)
            indicatorBar.alpha = 1
            indicatorBar.backgroundColor = BLTheme.focusForeground
            layer.shadowColor = BLTheme.focusGlowColor.cgColor
            layer.shadowOpacity = BLTheme.focusShadowOpacity
            layer.shadowRadius = 20
            layer.shadowOffset = CGSize(width: 0, height: 10)
        } else if isSelected {
            blurView.contentView.backgroundColor = BLTheme.selectedTintFill
            blurView.layer.borderWidth = 1.2
            blurView.layer.borderColor = BLTheme.selectedTintBorder.cgColor
            titleLabel.textColor = BLTheme.textPrimary
            titleLabel.font = UIFont.systemFont(ofSize: 30, weight: .semibold)
            indicatorBar.alpha = 1
            indicatorBar.backgroundColor = BLTheme.accentColor
            layer.shadowOpacity = 0
        } else {
            blurView.contentView.backgroundColor = BLTheme.glassTintSubtle
            blurView.layer.borderWidth = 1
            blurView.layer.borderColor = BLTheme.hairlineBorder.cgColor
            titleLabel.textColor = BLTheme.textSecondary
            titleLabel.font = UIFont.systemFont(ofSize: 30, weight: .medium)
            indicatorBar.alpha = 0
            layer.shadowOpacity = 0
        }
    }

    static func makeLayout() -> UICollectionViewLayout {
        let itemSize = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0),
                                              heightDimension: .fractionalHeight(1.0))
        let item = NSCollectionLayoutItem(layoutSize: itemSize)

        let groupSize = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0),
                                               heightDimension: .absolute(62))
        let group = NSCollectionLayoutGroup.horizontal(layoutSize: groupSize,
                                                       subitems: [item])
        let section = NSCollectionLayoutSection(group: group)
        section.interGroupSpacing = 8
        section.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 8, bottom: 28, trailing: 16)
        let layout = UICollectionViewCompositionalLayout(section: section)
        return layout
    }
}
