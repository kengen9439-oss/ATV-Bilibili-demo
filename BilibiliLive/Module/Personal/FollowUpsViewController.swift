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

class FollowUpsViewController: UIViewController, BLTabBarContentVCProtocol {
    var collectionView: UICollectionView!
    private var follows = [WebRequest.FollowingUser]()
    private var page = 0
    private var finished = false
    private var loadTask: Task<Void, Never>?

    deinit {
        loadTask?.cancel()
    }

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
        reloadData()
    }

    func reloadData() {
        guard isViewLoaded else { return }
        loadTask?.cancel()
        loadPage(1)
    }

    private func loadPage(_ number: Int) {
        loadTask = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let result = try? await WebRequest.requestFollowing(page: number)
            guard let self, !Task.isCancelled else { return }
            self.loadTask = nil
            guard let result else {
                if self.follows.isEmpty {
                    let label = UILabel()
                    label.text = "加载失败，请按播放键重试"
                    label.textColor = BLTheme.textSecondary
                    label.textAlignment = .center
                    self.collectionView.backgroundView = label
                }
                return
            }
            self.collectionView.backgroundView = nil
            if number == 1 { self.follows.removeAll() }
            var seen = Set(self.follows.map(\.mid))
            let additions = result.filter { seen.insert($0.mid).inserted }
            self.finished = additions.isEmpty || result.count < 40
            self.page = number
            self.follows.append(contentsOf: additions)
            self.collectionView.reloadData()
        }
    }

    private func loadMoreIfNeeded(at indexPath: IndexPath?) {
        guard !follows.isEmpty, indexPath?.item == follows.count - 1, loadTask == nil, !finished else { return }
        loadPage(page + 1)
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
        guard follows.indices.contains(indexPath.item) else { return cell }
        let data = follows[indexPath.item]
        cell.nameLabel.text = data.uname
        cell.despLabel.text = data.sign
        cell.setAvatar(data.face)
        return cell
    }
}

extension FollowUpsViewController: UICollectionViewDelegate {
    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard follows.indices.contains(indexPath.item), presentedViewController == nil else { return }
        let data = follows[indexPath.item]
        let upSpaceVC = UpSpaceViewController()
        upSpaceVC.mid = data.mid
        present(upSpaceVC, animated: true)
    }

    func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        loadMoreIfNeeded(at: indexPath)
    }

    func collectionView(_ collectionView: UICollectionView, didUpdateFocusIn context: UICollectionViewFocusUpdateContext,
                        with coordinator: UIFocusAnimationCoordinator) {
        loadMoreIfNeeded(at: context.nextFocusedIndexPath)
    }
}

class UpCell: BLMotionCollectionViewCell {
    private let blurView = BLTheme.makeGlassView(cornerRadius: 20)
    let imageView = UIImageView()
    let nameLabel = MarqueeLabel()
    let despLabel = UILabel()

    func setAvatar(_ url: URL) {
        imageView.kf.cancelDownloadTask()
        let processor = DownsamplingImageProcessor(size: CGSize(width: 80, height: 80))
            |> RoundCornerImageProcessor(radius: .widthFraction(0.5))
        imageView.kf.setImage(with: url, options: [.processor(processor), .cacheSerializer(FormatIndicatedCacheSerializer.png)])
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        imageView.kf.cancelDownloadTask()
        imageView.image = nil
        stopScroll()
    }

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
                                           parameters: ["vmid": mid, "order_type": "attention", "pn": page, "ps": 40])
        return list.list
    }

    struct FollowingUser: Codable {
        let mid: Int
        let uname: String
        let face: URL
        let sign: String
    }
}
