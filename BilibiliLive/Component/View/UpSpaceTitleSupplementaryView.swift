//
//  UpSpaceTitleSupplementaryView.swift
//  BilibiliLive
//
//  Created by bitxeno on 2025/11/27.
//

import Kingfisher
import SnapKit
import UIKit

class UpSpaceTitleSupplementaryView: UICollectionReusableView {
    private let cardView = BLTheme.makeGlassView(cornerRadius: 22)
    let imageView = UIImageView()
    let nameLabel = UILabel()
    let despLabel = UILabel()
    let followButton = BLCustomButton()
    let blockButton = BLCustomButton()
    let sortButton = BLCustomButton()
    private let focusGuide = UIFocusGuide()
    private var blockRequestID: UUID?

    var onFollowTapped: ((Bool) -> Void)?
    var onBlockTapped: ((Bool) -> Void)?
    var onSortTapped: ((Bool) -> Void)?
    var mid: Int?

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupUI()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError()
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        imageView.kf.cancelDownloadTask()
        imageView.image = nil
        blockRequestID = nil
        mid = nil
        onBlockTapped = nil
        onFollowTapped = nil
        onSortTapped = nil
    }

    private func setupUI() {
        addSubview(cardView)
        cardView.contentView.addSubview(imageView)
        cardView.contentView.addSubview(nameLabel)
        cardView.contentView.addSubview(despLabel)
        cardView.contentView.addSubview(followButton)
        cardView.contentView.addSubview(blockButton)
        cardView.contentView.addSubview(sortButton)
        addLayoutGuide(focusGuide)

        cardView.snp.makeConstraints { make in
            make.leading.trailing.equalToSuperview().inset(36)
            make.top.equalToSuperview().offset(8)
            make.bottom.equalToSuperview().offset(-20)
        }

        imageView.snp.makeConstraints { make in
            make.leading.equalToSuperview().offset(24)
            make.centerY.equalToSuperview()
            make.width.height.equalTo(100)
        }

        nameLabel.snp.makeConstraints { make in
            make.top.equalTo(imageView.snp.top).offset(4)
            make.leading.equalTo(imageView.snp.trailing).offset(20)
            make.trailing.lessThanOrEqualTo(sortButton.snp.leading).offset(-24)
        }

        despLabel.snp.makeConstraints { make in
            make.leading.equalTo(nameLabel.snp.leading)
            make.top.equalTo(nameLabel.snp.bottom).offset(12)
            make.trailing.lessThanOrEqualTo(sortButton.snp.leading).offset(-24)
        }

        blockButton.snp.makeConstraints { make in
            make.trailing.equalToSuperview().offset(-24)
            make.centerY.equalToSuperview()
            make.width.equalTo(blockButton.snp.height).multipliedBy(20.5 / 18.0)
            make.height.equalTo(80)
        }

        followButton.snp.makeConstraints { make in
            make.trailing.equalTo(blockButton.snp.leading).offset(-20)
            make.centerY.equalToSuperview()
            make.width.equalTo(followButton.snp.height).multipliedBy(20.5 / 18.0)
            make.height.equalTo(80)
        }

        sortButton.snp.makeConstraints { make in
            make.trailing.equalTo(followButton.snp.leading).offset(-20)
            make.centerY.equalToSuperview()
            make.width.equalTo(sortButton.snp.height).multipliedBy(20.5 / 18.0)
            make.height.equalTo(80)
        }

        nameLabel.font = UIFont.systemFont(ofSize: 30, weight: .semibold)
        nameLabel.textColor = BLTheme.textPrimary
        despLabel.font = UIFont.systemFont(ofSize: 23, weight: .regular)
        despLabel.textColor = BLTheme.textSecondary
        despLabel.numberOfLines = 2

        followButton.image = UIImage(systemName: "heart")
        followButton.onImage = UIImage(systemName: "heart.fill")
        followButton.onPrimaryAction = { [weak self] _ in
            self?.followButtonTapped()
        }

        blockButton.image = UIImage(systemName: "slash.circle")
        blockButton.onImage = UIImage(systemName: "person.crop.circle.badge.minus")
        blockButton.onPrimaryAction = { [weak self] _ in
            self?.blockButtonTapped()
        }

        // isOn = 按播放量排序，off = 按最新发布
        sortButton.image = UIImage(systemName: "clock")
        sortButton.onImage = UIImage(systemName: "flame.fill")
        sortButton.onPrimaryAction = { [weak self] _ in
            self?.sortButtonTapped()
        }

        focusGuide.preferredFocusEnvironments = [sortButton, followButton, blockButton]
        focusGuide.snp.makeConstraints { make in
            make.leading.equalToSuperview()
            make.top.bottom.equalTo(sortButton)
            make.trailing.equalTo(sortButton.snp.leading)
        }
    }

    @objc private func sortButtonTapped() {
        sortButton.isOn.toggle()
        onSortTapped?(sortButton.isOn)
    }

    @objc private func followButtonTapped() {
        followButton.isOn.toggle()
        onFollowTapped?(followButton.isOn)

        if let mid = mid {
            WebRequest.follow(mid: mid, follow: followButton.isOn)
        }
    }

    @objc private func blockButtonTapped() {
        guard let mid, blockRequestID == nil else { return }
        let requestID = UUID()
        blockRequestID = requestID
        blockButton.isOn.toggle()
        let blocked = blockButton.isOn
        WebRequest.block(mid: mid, block: blocked) { [weak self] result in
            guard let self, self.blockRequestID == requestID else { return }
            self.blockRequestID = nil
            guard self.mid == mid else { return }
            if case .failure = result {
                self.blockButton.isOn = !blocked
            } else {
                self.blockButton.isOn = blocked
                self.onBlockTapped?(blocked)
            }
        }
    }
}
