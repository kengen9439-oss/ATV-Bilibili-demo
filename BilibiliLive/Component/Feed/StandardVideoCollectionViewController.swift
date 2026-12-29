//
//  StandardVideoCollectionViewController.swift
//  BilibiliLive
//
//  Created by yicheng on 2022/11/5.
//

import UIKit

protocol PlayableData: DisplayData {
    var aid: Int { get }
    var cid: Int { get }
}

class StandardVideoCollectionViewController<T: PlayableData>: UIViewController, BLTabBarContentVCProtocol {
    let collectionVC = FeedCollectionViewController()
    var lastReloadDate = Date()
    var reloadInterval: TimeInterval = 60 * 60
    private var loadTask: Task<Void, Never>?
    private var page = 0
    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        guard let collection = collectionVC.collectionView else { return super.preferredFocusEnvironments }
        return [collection]
    }

    deinit {
        loadTask?.cancel()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        setupCollectionView()
        collectionVC.show(in: self)
        reloadData()
        NotificationCenter.default.addObserver(self, selector: #selector(didBecomeActive), name: UIApplication.didBecomeActiveNotification, object: nil)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        autoReloadIfNeed()
    }

    override func willMove(toParent parent: UIViewController?) {
        super.willMove(toParent: parent)
        if parent == nil, let task = loadTask {
            task.cancel()
            loadTask = nil
            if page == 0 { lastReloadDate = .distantPast }
        }
    }

    func setupCollectionView() {
        collectionVC.pageSize = 20
        collectionVC.didSelect = { [weak self] item in
            guard let self, let record = item as? T, self.presentedViewController == nil else { return }
            self.goDetail(with: record)
        }
        collectionVC.loadMore = {
            [weak self] in
            self?.loadMore()
        }
        if supportVideoQuickActions() {
            collectionVC.didLongPress = {
                [weak self] record in
                guard let self, let record = record as? T else { return }
                VideoQuickActionMenu.shared.present(aid: record.aid, title: record.title, from: self)
            }
        }
    }

    func supportPullToLoad() -> Bool {
        return true
    }

    /// 长按视频时是否弹出视频快捷操作菜单（加入稍后再看 / 收藏视频 / 不感兴趣）
    func supportVideoQuickActions() -> Bool {
        return false
    }

    func request(page: Int) async throws -> [T] {
        return [T]()
    }

    func goDetail(with record: T) {
        let detailVC = VideoDetailViewController.create(aid: record.aid, cid: record.cid)
        detailVC.present(from: self)
    }

    func reloadData() {
        guard isViewLoaded else { return }
        loadTask?.cancel()
        lastReloadDate = Date()
        loadPage(1)
    }

    func reallyReloadData() async {
        reloadData()
        await loadTask?.value
    }

    // MARK: - Private

    private func loadMore() {
        guard loadTask == nil, page > 0, supportPullToLoad() else { return }
        loadPage(page + 1)
    }

    private func loadPage(_ number: Int) {
        loadTask = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            do {
                let result = try await self.request(page: number)
                guard !Task.isCancelled else { return }
                self.page = number
                // A short page may request the next one synchronously.
                self.loadTask = nil
                self.collectionVC.appendData(displayData: result, replacing: number == 1)
            } catch {
                guard !Task.isCancelled else { return }
                self.loadTask = nil
                guard number == 1 else { return }
                guard self.viewIfLoaded?.window != nil, self.presentedViewController == nil else {
                    self.lastReloadDate = .distantPast
                    return
                }
                let alert = UIAlertController(title: "Error", message: "\(error)", preferredStyle: .alert)
                alert.addAction(.init(title: "Ok", style: .cancel))
                self.present(alert, animated: true)
            }
        }
    }

    func autoReloadIfNeed() {
        guard isViewLoaded, view.window != nil else { return }
        guard Date().timeIntervalSince(lastReloadDate) > reloadInterval else { return }
        reloadData()
    }

    @objc private func didBecomeActive() {
        autoReloadIfNeed()
    }
}
