//
//  BLSettingLineCollectionViewCell.swift
//  BilibiliLive
//
//  Created by yicheng on 2022/10/29.
//

import UIKit

class BLSettingLineCollectionViewCell: BLMotionCollectionViewCell {
    private let containerView = UIView()
    private let indicatorBar = UIView()
    let titleLabel = UILabel()

    override var isSelected: Bool {
        didSet {
            updateView(animated: false)
        }
    }

    override func setup() {
        super.setup()
        scaleFactor = 1.04

        layer.shadowColor = BLTheme.accentPink.cgColor
        layer.shadowOffset = CGSize(width: 0, height: 10)
        layer.shadowRadius = 18
        layer.shadowOpacity = 0

        containerView.layer.cornerRadius = 16
        containerView.layer.cornerCurve = .continuous
        containerView.clipsToBounds = true
        contentView.addSubview(containerView)
        containerView.snp.makeConstraints { make in
            make.edges.equalToSuperview()
        }

        indicatorBar.backgroundColor = BLTheme.accentPink
        indicatorBar.layer.cornerRadius = 2.5
        indicatorBar.layer.cornerCurve = .continuous
        containerView.addSubview(indicatorBar)
        indicatorBar.snp.makeConstraints { make in
            make.leading.equalToSuperview().offset(12)
            make.centerY.equalToSuperview()
            make.width.equalTo(5)
            make.height.equalTo(30)
        }

        containerView.addSubview(titleLabel)
        titleLabel.snp.makeConstraints { make in
            make.leading.equalToSuperview().offset(30)
            make.trailing.equalToSuperview().offset(-20)
            make.top.bottom.equalToSuperview().inset(8)
        }
        titleLabel.textAlignment = .left
        titleLabel.font = UIFont.systemFont(ofSize: 32, weight: .medium)
        titleLabel.lineBreakMode = .byTruncatingTail

        updateView(animated: false)
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        coordinator.addCoordinatedAnimations {
            self.updateView(animated: true)
        }
    }

    func updateView(animated: Bool = false) {
        if isFocused {
            containerView.backgroundColor = BLTheme.focusSurface
            containerView.layer.borderWidth = 1.5
            containerView.layer.borderColor = BLTheme.accentPink.withAlphaComponent(0.75).cgColor
            titleLabel.textColor = BLTheme.textOnLight
            titleLabel.font = UIFont.systemFont(ofSize: 32, weight: .semibold)
            indicatorBar.alpha = 1
            indicatorBar.backgroundColor = BLTheme.accentPink
            layer.shadowColor = BLTheme.accentPink.cgColor
            layer.shadowOpacity = 0.28
            layer.shadowRadius = 18
        } else if isSelected {
            containerView.backgroundColor = BLTheme.selectedTintFill
            containerView.layer.borderWidth = 1
            containerView.layer.borderColor = BLTheme.selectedTintBorder.cgColor
            titleLabel.textColor = BLTheme.textPrimary
            titleLabel.font = UIFont.systemFont(ofSize: 32, weight: .semibold)
            indicatorBar.alpha = 1
            indicatorBar.backgroundColor = BLTheme.accentPink
            layer.shadowOpacity = 0
        } else {
            containerView.backgroundColor = BLTheme.glassSurface
            containerView.layer.borderWidth = 0
            containerView.layer.borderColor = UIColor.clear.cgColor
            titleLabel.textColor = BLTheme.textSecondary
            titleLabel.font = UIFont.systemFont(ofSize: 32, weight: .medium)
            indicatorBar.alpha = 0
            layer.shadowOpacity = 0
        }
    }

    static func makeLayout() -> UICollectionViewLayout {
        let itemSize = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0),
                                              heightDimension: .fractionalHeight(1.0))
        let item = NSCollectionLayoutItem(layoutSize: itemSize)

        let groupSize = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0),
                                               heightDimension: .absolute(66))
        let group = NSCollectionLayoutGroup.horizontal(layoutSize: groupSize,
                                                       subitems: [item])
        let section = NSCollectionLayoutSection(group: group)
        section.interGroupSpacing = 12
        section.contentInsets = NSDirectionalEdgeInsets(top: 16, leading: 20, bottom: 24, trailing: 20)
        let layout = UICollectionViewCompositionalLayout(section: section)
        return layout
    }
}
