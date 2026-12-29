//
//  FavoriteViewController.swift
//  BilibiliLive
//
//  Created by whw on 2022/10/18.
//
import Foundation
import UIKit

class FavoriteViewController: CategoryViewController {
    static let titleElementKind = "titleElementKind"
    private var folderTask: Task<Void, Never>?
    private var ownedFolders: [FavListData]?
    private var followedFolders: [FavListData]?
    private let emptyLabel = UILabel()

    override func viewDidLoad() {
        categories = []
        super.viewDidLoad()
        reloadData()
    }

    deinit {
        folderTask?.cancel()
    }

    override func reloadData() {
        guard isViewLoaded, folderTask == nil else { return }
        guard categories.isEmpty || ownedFolders == nil || followedFolders == nil else {
            super.reloadData()
            return
        }
        folderTask = Task { [weak self] in
            async let created = try? WebRequest.requestFavVideosList()
            async let collected = try? WebRequest.requestFavFolderCollectedList()
            let (owned, followed) = await (created, collected)
            guard let self, !Task.isCancelled else { return }
            self.folderTask = nil
            if let owned { self.ownedFolders = owned }
            if let followed { self.followedFolders = followed }
            let folders = (self.ownedFolders ?? []) + (self.followedFolders ?? []).filter { $0.mid != 0 }
            guard !folders.isEmpty else {
                self.emptyLabel.text = owned == nil || followed == nil ? "收藏夹加载失败，请稍后重试" : "暂无收藏夹"
                self.emptyLabel.textColor = BLTheme.textSecondary
                self.emptyLabel.textAlignment = .center
                self.emptyLabel.frame = self.view.bounds
                self.emptyLabel.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                self.view.addSubview(self.emptyLabel)
                return
            }
            self.emptyLabel.removeFromSuperview()
            let selected = (self.currentViewController as? FavoriteVideoContentViewController)?.info
            self.categories = folders.map {
                CategoryDisplayModel(title: $0.title, contentVC: FavoriteVideoContentViewController(info: $0))
            }
            guard let sidebar = self.typeCollectionView else {
                self.initTypeCollectionView()
                return
            }
            let index = folders.firstIndex { $0.id == selected?.id && $0.createBySelf == selected?.createBySelf } ?? 0
            sidebar.reloadData()
            sidebar.selectItem(at: IndexPath(item: index, section: 0), animated: false, scrollPosition: .centeredVertically)
            self.setViewController(vc: self.categories[index].contentVC)
        }
    }
}

class FavoriteVideoContentViewController: StandardVideoCollectionViewController<FavData> {
    let info: FavListData
    init(info: FavListData) {
        self.info = info
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func setupCollectionView() {
        collectionVC.styleOverride = .sideBar
        super.setupCollectionView()
    }

    override func request(page: Int) async throws -> [FavData] {
        if info.createBySelf {
            return try await WebRequest.requestFavVideos(mid: String(info.id), page: page)
        } else {
            return try await WebRequest.requestFavSeason(seasonId: String(info.id), page: page)
        }
    }

    override func goDetail(with record: FavData) {
        if let seasonId = record.ogv?.season_id {
            VideoDetailViewController.create(seasonId: seasonId).present(from: self)
        } else {
            let vc = VideoDetailViewController.create(aid: record.id, cid: 0)
            vc.present(from: self)
        }
    }
}
