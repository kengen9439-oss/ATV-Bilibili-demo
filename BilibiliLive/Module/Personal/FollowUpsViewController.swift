//
//  FollowUpsViewController.swift
//  BilibiliLive
//
//  Created by yicheng on 2022/12/6.
//

import Kingfisher
import MarqueeLabel
import SnapKit
import UIKit

class FollowUpsViewController: UIViewController {
    var collectionView: UICollectionView!
    var follows = [WebRequest.FollowingUser]() {
        didSet {
            collectionView.reloadData()
        }
    }

    var page = 1
    var finished = false
    var requesting = false
    override func viewDidLoad() {
        super.viewDidLoad()
        let layout = UICollectionViewCompositionalLayout {
            [weak self] _, _ in
            return self?.makeGridLayoutSection()
        }
        collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        collectionView.backgroundColor = .clear

        collectionView.register(UpCell.self, forCellWithReuseIdentifier: "cell")
        collectionView.dataSource = self
        collectionView.delegate = self
        view.addSubview(collectionView)
        collectionView.makeConstraintsToBindToSuperview()
        Task {
            requesting = true
            do {
                follows = try await WebRequest.requestFollowing(page: 1)
            } catch {}
            requesting = false
        }
    }

    private func makeGridLayoutSection() -> NSCollectionLayoutSection {
        let heightDimension = NSCollectionLayoutDimension.estimated(160)
        let item = NSCollectionLayoutItem(layoutSize: NSCollectionLayoutSize(
            widthDimension: .fractionalWidth(0.33),
            heightDimension: heightDimension
        ))
        item.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 14, bottom: 0, trailing: 14)
        let group = NSCollectionLayoutGroup.horizontal(
            layoutSize: NSCollectionLayoutSize(
                widthDimension: .fractionalWidth(1),
                heightDimension: heightDimension
            ),
            repeatingSubitem: item,
            count: 3
        )
        let section = NSCollectionLayoutSection(group: group)
        section.interGroupSpacing = 20
        section.contentInsets = NSDirectionalEdgeInsets(top: 16, leading: 10, bottom: 36, trailing: 40)

        return section
    }
}

extension FollowUpsViewController: UICollectionViewDataSource {
    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        return follows.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "cell", for: indexPath) as! UpCell
        let data = follows[indexPath.item]
        cell.nameLabel.text = data.uname
        cell.despLabel.text = data.sign
        cell.imageView.kf.setImage(with: data.face, options: [.processor(DownsamplingImageProcessor(size: CGSize(width: 80, height: 80))), .processor(RoundCornerImageProcessor(radius: .widthFraction(0.5))), .cacheSerializer(FormatIndicatedCacheSerializer.png)])
        return cell
    }
}

extension FollowUpsViewController: UICollectionViewDelegate {
    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        let data = follows[indexPath.item]
        let upSpaceVC = UpSpaceViewController()
        upSpaceVC.mid = data.mid
        present(upSpaceVC, animated: true)
    }

    func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        guard follows.count > 0 else { return }
        guard indexPath.row == follows.count - 1, !requesting, !finished else {
            return
        }
        requesting = true
        Task {
            do {
                page += 1
                let next = try await WebRequest.requestFollowing(page: page)
                finished = next.count < 40
                follows.append(contentsOf: next)
            } catch {
                finished = true
            }
            requesting = false
        }
    }
}

class UpCell: BLMotionCollectionViewCell {
    private let blurView = BLTheme.makeGlassView(cornerRadius: 20)
    let imageView = UIImageView()
    let nameLabel = MarqueeLabel()
    let despLabel = UILabel()

    override func setup() {
        super.setup()
        scaleFactor = 1.04
        blurView.isUserInteractionEnabled = false
        contentView.addSubview(blurView)
        blurView.snp.makeConstraints { make in
            make.edges.equalToSuperview()
        }
        blurView.contentView.addSubview(imageView)
        blurView.contentView.addSubview(nameLabel)
        blurView.contentView.addSubview(despLabel)
        nameLabel.holdScrolling = true
        imageView.snp.makeConstraints { make in
            make.leading.top.equalToSuperview().offset(30)
            make.bottom.equalToSuperview().offset(-30)
            make.width.equalTo(imageView.snp.height)
            make.width.equalTo(80)
        }

        nameLabel.snp.makeConstraints { make in
            make.leading.equalTo(imageView.snp.trailing).offset(20)
            make.trailing.equalToSuperview().offset(-20)
            make.top.equalToSuperview().offset(30)
        }

        despLabel.snp.makeConstraints { make in
            make.leading.equalTo(nameLabel.snp.leading)
            make.top.equalTo(nameLabel.snp.bottom).offset(20)
            make.trailing.equalTo(nameLabel.snp.trailing).offset(-20)
        }

        nameLabel.font = UIFont.systemFont(ofSize: 30, weight: .semibold)
        nameLabel.textColor = BLTheme.textPrimary
        nameLabel.fadeLength = 18
        despLabel.font = UIFont.systemFont(ofSize: 20, weight: .regular)
        despLabel.textColor = BLTheme.textSecondary
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        coordinator.addCoordinatedAnimations {
            self.blurView.contentView.backgroundColor = self.isFocused ? BLTheme.focusSurface : BLTheme.glassTintSubtle
            self.blurView.layer.borderWidth = self.isFocused ? 2.0 : 1.0
            self.blurView.layer.borderColor = self.isFocused
                ? BLTheme.focusBorder.cgColor
                : BLTheme.glassRim.cgColor
            self.layer.shadowColor = self.isFocused ? BLTheme.focusGlowColor.cgColor : UIColor.black.cgColor
            self.layer.shadowOpacity = self.isFocused ? BLTheme.focusShadowOpacity : 0
            self.nameLabel.textColor = self.isFocused ? BLTheme.focusForeground : BLTheme.textPrimary
            self.despLabel.textColor = self.isFocused ? BLTheme.focusSecondaryForeground : BLTheme.textSecondary
        }
        if isFocused {
            startScroll()
        } else {
            stopScroll()
        }
    }

    private func startScroll() {
        nameLabel.restartLabel()
        nameLabel.holdScrolling = false
    }

    private func stopScroll() {
        nameLabel.shutdownLabel()
        nameLabel.holdScrolling = true
    }
}

extension WebRequest {
    static func requestFollowing(page: Int) async throws -> [FollowingUser] {
        guard let mid = ApiRequest.getToken()?.mid else { return [] }
        struct Resp: Codable {
            let list: [FollowingUser]
        }

        let list: Resp = try await request(url: "https://api.bilibili.com/x/relation/followings",
                                           parameters: ["vmid": mid, "order_type": "attention", "pn": page])
        return list.list
    }

    struct FollowingUser: Codable {
        let mid: Int
        let uname: String
        let face: URL
        let sign: String
    }
}
