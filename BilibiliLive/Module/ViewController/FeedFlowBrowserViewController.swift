//
//  FeedFlowBrowserViewController.swift
//  BilibiliLive
//
//  Created by OpenAI on 2026/4/6.
//

import Kingfisher
import SnapKit
import UIKit

class FeedFlowBrowserViewController: UIViewController, BLTabBarContentVCProtocol {
    private let preloadDelayNs: UInt64 = 300_000_000
    private let maxPreviewPoolCount = 3
    private let dataSource: FeedFlowDataSource

    private var items = [FeedFlowItem]()
    private var focusedIndex = 0
    private var isPreviewVisible = false
    private var previewTask: Task<Void, Never>?
    private var previewTimeoutTask: Task<Void, Never>?
    private var neighborPrefetchTask: Task<Void, Never>?
    private var playbackWarmupTask: Task<Void, Never>?
    private var dataLoadTask: Task<Void, Never>?
    private var loadMoreTask: Task<Void, Never>?
    private var loadGeneration = 0
    private let playContextCache = PlayContextCache()
    private lazy var mediaWarmupManager = PlayerMediaWarmupManager(playContextCache: playContextCache)
    private lazy var sequenceProvider = VideoSequenceProvider(seq: [])
    private var lastPlayedItemIdentity: String?
    private var isPresentingFeedFlow = false
    private var activeReloadToken = ""
    private var lastReloadDate = Date.distantPast

    private var previewController: VideoPlayerViewController?
    private var previewPool = [String: VideoPlayerViewController]()
    private var previewPoolOrder = [String]()

    private lazy var listCollectionView: UICollectionView = {
        let layout = UICollectionViewCompositionalLayout { _, _ in
            let itemSize = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0), heightDimension: .absolute(148))
            let item = NSCollectionLayoutItem(layoutSize: itemSize)
            let groupSize = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0), heightDimension: .absolute(148))
            let group = NSCollectionLayoutGroup.vertical(layoutSize: groupSize, subitems: [item])
            let section = NSCollectionLayoutSection(group: group)
            section.interGroupSpacing = 14
            section.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: 0, bottom: 28, trailing: 20)
            return section
        }
        let collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        collectionView.backgroundColor = .clear
        collectionView.remembersLastFocusedIndexPath = false
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.clipsToBounds = false
        collectionView.allowsSelection = true
        collectionView.register(FeedFlowListCell.self, forCellWithReuseIdentifier: FeedFlowListCell.reuseID)
        return collectionView
    }()

    private let listTitleLabel: UILabel = {
        let label = UILabel()
        label.font = .systemFont(ofSize: 42, weight: .bold)
        label.textColor = .white
        label.isHidden = true
        return label
    }()

    private let previewHostView: UIView = {
        let view = UIView()
        view.backgroundColor = .black
        view.clipsToBounds = true
        return view
    }()

    private let previewPlaceholderView: UIImageView = {
        let iv = UIImageView()
        iv.contentMode = .scaleAspectFill
        iv.clipsToBounds = true
        return iv
    }()

    private let previewLoadingView = UIActivityIndicatorView(style: .large)

    private let leftGradientScrimView: UIView = {
        let view = UIView()
        view.isUserInteractionEnabled = false
        return view
    }()

    private let bottomGradientScrimView: UIView = {
        let view = UIView()
        view.isUserInteractionEnabled = false
        return view
    }()

    private let infoBlurView: UIVisualEffectView = {
        let effectView = BLTheme.makeGlassView(cornerRadius: 24,
                                               tint: BLTheme.glassTintHUD,
                                               borderColor: UIColor(white: 1.0, alpha: 0.22),
                                               forceDark: true)
        effectView.isUserInteractionEnabled = false
        return effectView
    }()

    private let infoOverlayView: UIView = {
        let view = UIView()
        view.isUserInteractionEnabled = false
        return view
    }()

    private let previewTitleLabel: UILabel = {
        let label = UILabel()
        label.font = .systemFont(ofSize: 38, weight: .bold)
        label.textColor = .white
        label.numberOfLines = 2
        return label
    }()

    private let previewMetaLabel: UILabel = {
        let label = UILabel()
        label.font = .systemFont(ofSize: 25, weight: .medium)
        label.textColor = UIColor(white: 1.0, alpha: 0.85)
        label.numberOfLines = 1
        return label
    }()

    private let previewHintLabel: UILabel = {
        let label = UILabel()
        label.font = .systemFont(ofSize: 21, weight: .regular)
        label.textColor = UIColor(white: 1.0, alpha: 0.65)
        label.numberOfLines = 2
        return label
    }()

    private let emptyStateLabel: UILabel = {
        let label = UILabel()
        label.font = .systemFont(ofSize: 30, weight: .medium)
        label.textColor = UIColor.white.withAlphaComponent(0.72)
        label.numberOfLines = 2
        label.textAlignment = .center
        label.isHidden = true
        return label
    }()

    init(dataSource: FeedFlowDataSource) {
        self.dataSource = dataSource
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        [listCollectionView]
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        restoresFocusAfterTransition = false
        view.backgroundColor = .black
        setupUI()
        NotificationCenter.default.addObserver(self,
                                               selector: #selector(handleAppWillResignActive),
                                               name: UIApplication.willResignActiveNotification,
                                               object: nil)
        NotificationCenter.default.addObserver(self,
                                               selector: #selector(handleAppDidBecomeActive),
                                               name: UIApplication.didBecomeActiveNotification,
                                               object: nil)
        reloadData()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        previewTask?.cancel()
        previewTimeoutTask?.cancel()
        neighborPrefetchTask?.cancel()
        playbackWarmupTask?.cancel()
        dataLoadTask?.cancel()
        loadMoreTask?.cancel()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if activeReloadToken != dataSource.reloadToken {
            reloadData()
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        isPreviewVisible = false
        suspendPreview(cancelWarmups: !isPresentingFeedFlow)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        isPreviewVisible = true
        isPresentingFeedFlow = false
        guard !autoReloadIfNeeded() else { return }
        syncSelectionFromSequenceProvider()
    }

    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        guard isViewLoaded, !isPresentingFeedFlow else { return }
        for key in previewPoolOrder where previewPool[key] !== previewController {
            removePooledPreview(for: key)
        }
        neighborPrefetchTask?.cancel()
        cancelPlaybackWarmups()
    }

    @objc private func handleAppWillResignActive() {
        guard isViewLoaded, view.window != nil else { return }
        suspendPreview(cancelWarmups: true)
    }

    @objc private func handleAppDidBecomeActive() {
        guard isViewLoaded, view.window != nil else { return }
        guard !autoReloadIfNeeded() else { return }
        resumePreviewIfNeeded()
    }

    func reloadData() {
        loadGeneration += 1
        let generation = loadGeneration
        dataLoadTask?.cancel()
        neighborPrefetchTask?.cancel()
        loadMoreTask?.cancel()
        loadMoreTask = nil
        lastReloadDate = Date()
        activeReloadToken = dataSource.reloadToken
        dataSource.reset()
        suspendPreview(cancelWarmups: true)
        items = []
        focusedIndex = 0
        lastPlayedItemIdentity = nil
        configureSequenceProvider(with: [])
        listTitleLabel.text = dataSource.title
        listCollectionView.reloadData()
        emptyStateLabel.isHidden = true
        previewTitleLabel.text = nil
        previewMetaLabel.text = nil
        previewPlaceholderView.image = nil
        previewHintLabel.text = dataSource.loadingHintText
        previewLoadingView.startAnimating()
        dataLoadTask = Task { [weak self, dataSource] in
            do {
                let result = try await dataSource.refreshFromStart(targetCount: dataSource.initialTargetCount,
                                                                  maxSourcePages: dataSource.initialMaxSourcePages)
                guard let self, !Task.isCancelled, generation == self.loadGeneration else { return }
                if result.isEmpty {
                    self.restoreEmptyState()
                } else {
                    self.applyFreshItems(result)
                }
            } catch {
                guard let self, !Task.isCancelled, generation == self.loadGeneration else { return }
                self.previewLoadingView.stopAnimating()
                self.emptyStateLabel.text = dataSource.loadFailureText
                self.emptyStateLabel.isHidden = false
                self.previewHintLabel.text = "\(error)"
            }
        }
    }

    @discardableResult
    private func autoReloadIfNeeded() -> Bool {
        guard let reloadInterval = dataSource.autoReloadInterval else { return false }
        guard Date().timeIntervalSince(lastReloadDate) > reloadInterval else { return false }
        reloadData()
        return true
    }

    @MainActor
    private func loadMoreItemsIfNeeded(targetCount: Int, maxSourcePages: Int) async {
        guard !items.isEmpty, !Task.isCancelled else { return }
        if let loadMoreTask {
            await loadMoreTask.value
            return
        }
        let generation = loadGeneration
        let activeIndex = max(focusedIndex, sequenceProvider.currentIndex)
        guard items.count < targetCount || items.count - activeIndex - 1 < dataSource.trailingPrefetchTargetCount else { return }
        // The shared task commits the cursor and the list together, even if
        // the player cancels the navigation gesture which requested this page.
        let task = Task { [weak self, dataSource] in
            defer {
                if generation == self?.loadGeneration {
                    self?.loadMoreTask = nil
                }
            }
            do {
                let appended = try await dataSource.loadMoreItems(targetCount: targetCount, maxSourcePages: maxSourcePages)
                guard let self, !Task.isCancelled, generation == self.loadGeneration, !appended.isEmpty else { return }
                self.appendLoadedItems(appended)
                await self.playContextCache.trim(keeping: self.sequenceProvider.neighborItems(radius: 2))
            } catch {
                guard let self, !Task.isCancelled, generation == self.loadGeneration else { return }
                self.previewHintLabel.text = dataSource.loadFailureText
            }
        }
        loadMoreTask = task
        await task.value
    }

    private func configureSequenceProvider(with items: [FeedFlowItem]) {
        sequenceProvider = VideoSequenceProvider(seq: items.map(\.playInfo))
        sequenceProvider.onNeedMore = { [weak self] in
            await self?.loadMoreItemsIfNeeded(targetCount: self?.dataSource.trailingPrefetchTargetCount ?? 8,
                                              maxSourcePages: self?.dataSource.trailingMaxSourcePages ?? 3)
        }
    }

    @MainActor
    private func applyFreshItems(_ refreshedItems: [FeedFlowItem]) {
        items = refreshedItems
        configureSequenceProvider(with: items)
        previewLoadingView.stopAnimating()
        emptyStateLabel.isHidden = true
        listCollectionView.reloadData()
        syncSelectionFromSequenceProvider()
    }

    @MainActor
    private func restoreEmptyState() {
        previewLoadingView.stopAnimating()
        emptyStateLabel.text = dataSource.emptyStateText
        emptyStateLabel.isHidden = false
        previewHintLabel.text = dataSource.emptyHintText
    }

    @MainActor
    private func appendLoadedItems(_ appended: [FeedFlowItem]) {
        guard !appended.isEmpty else { return }
        var seen = Set(items.map(\.identityKey))
        let deduped = appended.filter { seen.insert($0.identityKey).inserted }
        guard !deduped.isEmpty else { return }

        let start = items.count
        let indexPaths = (start..<(start + deduped.count)).map { IndexPath(item: $0, section: 0) }
        sequenceProvider.append(deduped.map(\.playInfo))
        guard listCollectionView.window != nil, listCollectionView.numberOfSections == 1,
              listCollectionView.numberOfItems(inSection: 0) == start else {
            items.append(contentsOf: deduped)
            listCollectionView.reloadData()
            return
        }
        listCollectionView.performBatchUpdates {
            self.items.append(contentsOf: deduped)
            self.listCollectionView.insertItems(at: indexPaths)
        }
    }

    private func setupUI() {
        view.addSubview(previewHostView)
        previewHostView.addSubview(previewPlaceholderView)
        view.addSubview(previewLoadingView)

        previewHostView.snp.makeConstraints { make in
            make.edges.equalToSuperview()
        }

        previewPlaceholderView.snp.makeConstraints { make in
            make.edges.equalToSuperview()
        }

        previewLoadingView.hidesWhenStopped = true
        previewLoadingView.snp.makeConstraints { make in
            make.center.equalToSuperview()
        }

        view.addSubview(leftGradientScrimView)
        view.addSubview(bottomGradientScrimView)

        leftGradientScrimView.snp.makeConstraints { make in
            make.top.leading.bottom.equalToSuperview()
            make.width.equalToSuperview().multipliedBy(0.52)
        }

        bottomGradientScrimView.snp.makeConstraints { make in
            make.leading.trailing.bottom.equalToSuperview()
            make.height.equalToSuperview().multipliedBy(0.38)
        }

        view.addSubview(listTitleLabel)
        view.addSubview(listCollectionView)

        listTitleLabel.snp.makeConstraints { make in
            make.top.equalTo(view.safeAreaLayoutGuide.snp.top)
            make.leading.equalToSuperview().offset(44)
        }

        listCollectionView.snp.makeConstraints { make in
            make.top.equalTo(view.safeAreaLayoutGuide.snp.top).offset(16)
            make.leading.equalToSuperview().offset(44)
            make.bottom.equalTo(view.safeAreaLayoutGuide.snp.bottom).offset(-24)
            make.width.equalTo(600)
        }

        view.addSubview(infoBlurView)
        infoBlurView.contentView.addSubview(infoOverlayView)
        infoOverlayView.addSubview(previewTitleLabel)
        infoOverlayView.addSubview(previewMetaLabel)
        infoOverlayView.addSubview(previewHintLabel)

        infoBlurView.snp.makeConstraints { make in
            make.trailing.equalToSuperview().offset(-56)
            make.bottom.equalTo(view.safeAreaLayoutGuide.snp.bottom).offset(-36)
            make.width.equalTo(620)
        }

        infoOverlayView.snp.makeConstraints { make in
            make.edges.equalToSuperview().inset(24)
        }

        previewTitleLabel.snp.makeConstraints { make in
            make.top.leading.trailing.equalToSuperview()
        }

        previewMetaLabel.snp.makeConstraints { make in
            make.top.equalTo(previewTitleLabel.snp.bottom).offset(10)
            make.leading.trailing.equalToSuperview()
        }

        previewHintLabel.snp.makeConstraints { make in
            make.top.equalTo(previewMetaLabel.snp.bottom).offset(8)
            make.leading.trailing.bottom.equalToSuperview()
        }

        view.addSubview(emptyStateLabel)
        emptyStateLabel.snp.makeConstraints { make in
            make.center.equalToSuperview()
            make.leading.trailing.equalToSuperview().inset(60)
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        installGradientLayers()
    }

    private func installGradientLayers() {
        if leftGradientScrimView.layer.sublayers?.first(where: { $0 is CAGradientLayer }) == nil {
            let leftGradient = CAGradientLayer()
            leftGradient.colors = [UIColor.black.withAlphaComponent(0.44).cgColor,
                                   UIColor.black.withAlphaComponent(0.14).cgColor,
                                   UIColor.black.withAlphaComponent(0.0).cgColor]
            leftGradient.locations = [0.0, 0.55, 1.0]
            leftGradient.startPoint = CGPoint(x: 0, y: 0.5)
            leftGradient.endPoint = CGPoint(x: 1, y: 0.5)
            leftGradientScrimView.layer.insertSublayer(leftGradient, at: 0)
        }
        if let leftGradient = leftGradientScrimView.layer.sublayers?.first as? CAGradientLayer {
            leftGradient.frame = leftGradientScrimView.bounds
        }

        if bottomGradientScrimView.layer.sublayers?.first(where: { $0 is CAGradientLayer }) == nil {
            let bottomGradient = CAGradientLayer()
            bottomGradient.colors = [UIColor.black.withAlphaComponent(0.0).cgColor,
                                     UIColor.black.withAlphaComponent(0.46).cgColor]
            bottomGradient.startPoint = CGPoint(x: 0.5, y: 0)
            bottomGradient.endPoint = CGPoint(x: 0.5, y: 1)
            bottomGradientScrimView.layer.insertSublayer(bottomGradient, at: 0)
        }
        if let bottomGradient = bottomGradientScrimView.layer.sublayers?.first as? CAGradientLayer {
            bottomGradient.frame = bottomGradientScrimView.bounds
        }
    }

    private func restorePreviewPlaceholder(animated: Bool) {
        let animations = {
            self.previewPlaceholderView.alpha = 1
            self.previewController?.view.alpha = 0
        }
        if animated {
            UIView.animate(withDuration: 0.2, delay: 0, options: .curveEaseInOut, animations: animations)
        } else {
            animations()
        }
    }

    private func revealPreviewPlaybackStarted(controller: VideoPlayerViewController) {
        previewTimeoutTask?.cancel()
        previewLoadingView.stopAnimating()
        UIView.animate(withDuration: 0.3, delay: 0, options: .curveEaseInOut) {
            controller.view.alpha = 1
            self.previewPlaceholderView.alpha = 0
        }
    }

    private func schedulePreview(for item: FeedFlowItem) {
        guard isPreviewVisible, !isPresentingFeedFlow, viewIfLoaded?.window != nil,
              UIApplication.shared.applicationState == .active else { return }
        previewTask?.cancel()
        previewTask = nil
        previewTimeoutTask?.cancel()
        neighborPrefetchTask?.cancel()
        playbackWarmupTask?.cancel()
        deactivateCurrentPreview()
        updatePreviewTexts(with: item)
        emptyStateLabel.isHidden = true

        guard Settings.recommendAutoPreviewEnabled else {
            previewLoadingView.stopAnimating()
            previewPlaceholderView.alpha = 1
            return
        }

        // Preview players do not use the full player's startup watchdog.
        previewTimeoutTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 20_000_000_000)
            guard let self, !Task.isCancelled else { return }
            self.previewTask?.cancel()
            self.previewTask = nil
            self.removePooledPreview(for: item.identityKey)
            self.showPreviewFailure()
        }
        if let pooled = previewPool[item.identityKey] {
            touchPreviewPoolKey(item.identityKey)
            previewController = pooled
            previewHostView.bringSubviewToFront(pooled.view)
            pooled.view.isHidden = false
            pooled.resumePlayback(muted: false)
            if pooled.isPlaybackReady {
                revealPreviewPlaybackStarted(controller: pooled)
            } else {
                previewPlaceholderView.alpha = 1
                pooled.view.alpha = 0
                previewLoadingView.startAnimating()
            }
            prefetchNeighborsInBackground(around: focusedIndex)
            return
        }

        restorePreviewPlaceholder(animated: false)
        previewLoadingView.startAnimating()
        previewTask = Task { [weak self, playContextCache, preloadDelayNs] in
            try? await Task.sleep(nanoseconds: preloadDelayNs)
            guard !Task.isCancelled else { return }
            await playContextCache.preload(playInfo: item.playInfo, mode: .preview)
            guard let self, !Task.isCancelled else { return }
            self.previewTask = nil
            guard self.isPreviewVisible, !self.isPresentingFeedFlow, self.viewIfLoaded?.window != nil,
                  self.items.indices.contains(self.focusedIndex), self.items[self.focusedIndex] == item else {
                self.previewTimeoutTask?.cancel()
                self.previewLoadingView.stopAnimating()
                return
            }
            self.installPreviewController(for: item)
            self.prefetchNeighborsInBackground(around: self.focusedIndex)
        }
    }

    private func showPreviewFailure() {
        previewTimeoutTask?.cancel()
        previewLoadingView.stopAnimating()
        previewHintLabel.text = "预览加载失败，按确认键可直接进入播放"
        restorePreviewPlaceholder(animated: false)
    }

    private func installPreviewController(for item: FeedFlowItem) {
        deactivateCurrentPreview()
        let controller = VideoPlayerViewController(playInfo: item.playInfo,
                                                   playMode: .preview,
                                                   playContextCache: playContextCache,
                                                   previewMuted: false)
        controller.onLoadFailure = { [weak self, weak controller] _ in
            guard let self, let controller, self.previewPool[item.identityKey] === controller else { return }
            let isCurrent = self.previewController === controller
            self.removePooledPreview(for: item.identityKey)
            guard isCurrent else { return }
            self.showPreviewFailure()
        }
        controller.onPlaybackStarted = { [weak self, weak controller] in
            guard let self, let controller, self.previewController === controller else { return }
            self.revealPreviewPlaybackStarted(controller: controller)
            self.playbackWarmupTask?.cancel()
            self.playbackWarmupTask = Task { [weak self] in
                await self?.warmupPlaybackMedia(for: item)
            }
        }
        addChild(controller)
        controller.view.alpha = 0
        controller.view.isHidden = false
        previewHostView.addSubview(controller.view)
        controller.view.snp.makeConstraints { make in
            make.edges.equalToSuperview()
        }
        controller.didMove(toParent: self)
        controller.view.isUserInteractionEnabled = false
        previewController = controller
        previewPool[item.identityKey] = controller
        touchPreviewPoolKey(item.identityKey)
        evictOverflowPreviewControllers(keeping: item.identityKey)
    }

    private func deactivateCurrentPreview() {
        guard let current = previewController else { return }
        current.pausePlayback()
        current.view.alpha = 0
        current.view.isHidden = true
        previewController = nil
    }

    private func touchPreviewPoolKey(_ key: String) {
        previewPoolOrder.removeAll { $0 == key }
        previewPoolOrder.append(key)
    }

    private func destroyPreviewController(_ controller: VideoPlayerViewController) {
        controller.onPlaybackStarted = nil
        controller.onLoadFailure = nil
        controller.stopPlayback()
        controller.willMove(toParent: nil)
        controller.view.removeFromSuperview()
        controller.removeFromParent()
    }

    private func evictOverflowPreviewControllers(keeping activeKey: String) {
        while previewPoolOrder.count > maxPreviewPoolCount {
            guard let oldestIndex = previewPoolOrder.firstIndex(where: { $0 != activeKey }) else { break }
            let oldestKey = previewPoolOrder.remove(at: oldestIndex)
            if let oldController = previewPool.removeValue(forKey: oldestKey) {
                destroyPreviewController(oldController)
            }
        }
    }

    private func removePooledPreview(for key: String) {
        previewPoolOrder.removeAll { $0 == key }
        if let controller = previewPool.removeValue(forKey: key) {
            if previewController === controller {
                previewController = nil
            }
            destroyPreviewController(controller)
        }
    }

    private func clearPreviewPool() {
        let active = previewController
        previewController = nil
        var destroyed = Set<ObjectIdentifier>()
        for controller in previewPool.values {
            let id = ObjectIdentifier(controller)
            guard destroyed.insert(id).inserted else { continue }
            destroyPreviewController(controller)
        }
        if let active, destroyed.insert(ObjectIdentifier(active)).inserted {
            destroyPreviewController(active)
        }
        previewPool.removeAll()
        previewPoolOrder.removeAll()
    }

    private func prefetchNeighborsInBackground(around index: Int) {
        neighborPrefetchTask?.cancel()
        let targets = [index + 1, index - 1].compactMap { items.indices.contains($0) ? items[$0].playInfo : nil }
        let keepInfos = neighborPlayInfos(around: index, radius: 2)
        guard !targets.isEmpty else { return }
        neighborPrefetchTask = Task.detached(priority: .utility) { [playContextCache] in
            await withTaskGroup(of: Void.self) { group in
                for info in targets {
                    group.addTask {
                        guard !Task.isCancelled else { return }
                        await playContextCache.preload(playInfo: info, mode: .preview)
                    }
                }
            }
            guard !Task.isCancelled else { return }
            await playContextCache.trim(keeping: keepInfos)
        }
    }

    private func suspendPreview(cancelWarmups: Bool = true) {
        previewTask?.cancel()
        previewTask = nil
        previewTimeoutTask?.cancel()
        previewTimeoutTask = nil
        previewPlaceholderView.kf.cancelDownloadTask()
        neighborPrefetchTask?.cancel()
        neighborPrefetchTask = nil
        previewLoadingView.stopAnimating()
        clearPreviewPool()
        restorePreviewPlaceholder(animated: false)
        if cancelWarmups { cancelPlaybackWarmups() }
    }

    private func cancelPlaybackWarmups() {
        playbackWarmupTask?.cancel()
        playbackWarmupTask = nil
        Task { [mediaWarmupManager] in
            await mediaWarmupManager.cancelAll()
        }
    }

    private func updatePreviewTexts(with item: FeedFlowItem) {
        previewTitleLabel.text = item.title
        previewMetaLabel.text = item.metaText
        previewHintLabel.text = item.reasonText?.isEmpty == false
            ? "\(item.reasonText ?? "") · \(dataSource.defaultPreviewHintText)"
            : dataSource.defaultPreviewHintText
        previewPlaceholderView.kf.cancelDownloadTask()
        UIView.transition(with: previewPlaceholderView, duration: 0.25, options: .transitionCrossDissolve) {
            self.previewPlaceholderView.kf.setImage(with: item.coverURL)
        }
    }

    private func neighborPlayInfos(around index: Int, radius: Int = 1) -> [PlayInfo] {
        let lower = max(0, index - radius)
        let upper = min(items.count - 1, index + radius)
        guard !items.isEmpty, lower <= upper else { return [] }
        return Array(items[lower...upper]).map(\.playInfo)
    }

    private func prioritizedPlaybackWarmupInfos(for item: FeedFlowItem) -> [PlayInfo] {
        guard let index = items.firstIndex(of: item) else { return [item.playInfo] }
        var warmupInfos = [PlayInfo]()
        warmupInfos.append(items[index].playInfo)
        if items.indices.contains(index + 1) {
            warmupInfos.append(items[index + 1].playInfo)
        }
        if items.indices.contains(index - 1) {
            warmupInfos.append(items[index - 1].playInfo)
        }
        return warmupInfos.uniqued()
    }

    private func warmupPlaybackMedia(for item: FeedFlowItem) async {
        guard !Task.isCancelled else { return }
        let warmupInfos = prioritizedPlaybackWarmupInfos(for: item)
        await playContextCache.trim(keeping: warmupInfos)
        for info in warmupInfos {
            guard !Task.isCancelled else { return }
            await playContextCache.preload(playInfo: info, mode: .regular)
            guard !Task.isCancelled else { return }
            await mediaWarmupManager.preload(playInfo: info)
        }
    }

    private func resolvedSelectionIndex() -> Int? {
        guard !items.isEmpty else { return nil }
        if let lastPlayedItemIdentity,
           let matchedIndex = items.firstIndex(where: { $0.identityKey == lastPlayedItemIdentity })
        {
            return matchedIndex
        }
        return min(sequenceProvider.currentIndex, items.count - 1)
    }

    private func ensureListCollectionViewIsSynced() {
        guard listCollectionView.numberOfSections != 1 || listCollectionView.numberOfItems(inSection: 0) != items.count else { return }
        listCollectionView.reloadData()
        listCollectionView.layoutIfNeeded()
    }

    private func refreshVisibleListCells() {
        listCollectionView.visibleCells.compactMap { $0 as? FeedFlowListCell }.forEach { cell in
            guard let indexPath = listCollectionView.indexPath(for: cell),
                  items.indices.contains(indexPath.item)
            else { return }
            cell.setCurrent(indexPath.item == focusedIndex)
        }
    }

    private func updateSelectionFromPlayInfo(_ playInfo: PlayInfo) {
        let identityKey = FeedFlowItem.identityKey(for: playInfo)
        lastPlayedItemIdentity = identityKey
        guard let matchedIndex = items.firstIndex(where: { $0.identityKey == identityKey }) else { return }
        focusedIndex = matchedIndex
        sequenceProvider.setCurrentIndex(matchedIndex)
    }

    private func applyReturnedPlaybackSelection(_ playInfo: PlayInfo) {
        updateSelectionFromPlayInfo(playInfo)
        guard isViewLoaded, view.window != nil, presentedViewController == nil else { return }
        syncSelectionFromSequenceProvider()
    }

    private func syncSelectionFromSequenceProvider() {
        guard let targetIndex = resolvedSelectionIndex() else { return }
        ensureListCollectionViewIsSynced()
        guard listCollectionView.numberOfSections == 1, listCollectionView.numberOfItems(inSection: 0) > targetIndex else { return }
        focusedIndex = targetIndex
        sequenceProvider.setCurrentIndex(targetIndex)
        let targetIndexPath = IndexPath(item: targetIndex, section: 0)
        listCollectionView.selectItem(at: targetIndexPath, animated: false, scrollPosition: .centeredVertically)
        listCollectionView.scrollToItem(at: targetIndexPath, at: .centeredVertically, animated: false)
        refreshVisibleListCells()
        schedulePreview(for: items[targetIndex])
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
    }

    private func resumePreviewIfNeeded() {
        guard previewController == nil,
              previewTask == nil,
              presentedViewController == nil,
              isViewLoaded,
              view.window != nil,
              !items.isEmpty
        else { return }
        let targetIndex = min(focusedIndex, items.count - 1)
        schedulePreview(for: items[targetIndex])
    }

    private func enterFlow(at index: Int) {
        guard items.indices.contains(index), !isPresentingFeedFlow,
              presentedViewController == nil, viewIfLoaded?.window != nil else { return }
        isPresentingFeedFlow = true
        focusedIndex = index
        sequenceProvider.setCurrentIndex(index)
        lastPlayedItemIdentity = items[index].identityKey
        let startTimeOverride = previewStartTimeForFlowEntry(at: index)
        suspendPreview(cancelWarmups: false)
        let player = VideoPlayerViewController(playInfo: items[index].playInfo,
                                               playMode: .feedFlow,
                                               playContextCache: playContextCache,
                                               mediaWarmupManager: mediaWarmupManager,
                                               startTimeOverride: startTimeOverride)
        player.sequenceProvider = sequenceProvider
        player.onPlayInfoChanged = { [weak self] info in
            MainActor.callSafely {
                self?.updateSelectionFromPlayInfo(info)
            }
        }
        player.onDismissWithPlayInfo = { [weak self] info in
            MainActor.callSafely {
                self?.applyReturnedPlaybackSelection(info)
            }
        }
        present(player, animated: true)
    }

    private func previewStartTimeForFlowEntry(at index: Int) -> Int? {
        guard let previewController,
              items.indices.contains(index),
              FeedFlowItem.identityKey(for: previewController.currentPlayInfo) == items[index].identityKey
        else {
            return nil
        }
        return previewController.currentPlaybackTimeInSeconds()
    }
}

extension FeedFlowBrowserViewController: UICollectionViewDataSource {
    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        items.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let reusableCell = collectionView.dequeueReusableCell(withReuseIdentifier: FeedFlowListCell.reuseID, for: indexPath)
        guard let cell = reusableCell as? FeedFlowListCell, items.indices.contains(indexPath.item) else { return reusableCell }
        let item = items[indexPath.item]
        cell.configure(with: item, isCurrent: indexPath.item == focusedIndex)
        cell.onLongPress = { [weak self] in
            guard let self else { return }
            VideoQuickActionMenu.shared.present(aid: item.aid,
                                                title: item.title,
                                                cid: item.cid,
                                                ownerMid: item.ownerMid,
                                                ownerName: item.ownerName,
                                                from: self)
        }
        return cell
    }

    func indexPathForPreferredFocusedView(in collectionView: UICollectionView) -> IndexPath? {
        guard let targetIndex = resolvedSelectionIndex() else { return nil }
        return IndexPath(item: targetIndex, section: 0)
    }
}

extension FeedFlowBrowserViewController: UICollectionViewDelegate {
    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        enterFlow(at: indexPath.item)
    }

    func collectionView(_ collectionView: UICollectionView,
                        didUpdateFocusIn context: UICollectionViewFocusUpdateContext,
                        with coordinator: UIFocusAnimationCoordinator)
    {
        guard !isPresentingFeedFlow, let nextIndexPath = context.nextFocusedIndexPath,
              items.indices.contains(nextIndexPath.item)
        else { return }
        lastPlayedItemIdentity = nil
        focusedIndex = nextIndexPath.item
        collectionView.selectItem(at: nextIndexPath, animated: true, scrollPosition: .centeredVertically)
        sequenceProvider.setCurrentIndex(focusedIndex)
        schedulePreview(for: items[focusedIndex])
        refreshVisibleListCells()
        if items.count - focusedIndex - 1 < dataSource.trailingPrefetchTargetCount {
            Task {
                await loadMoreItemsIfNeeded(targetCount: dataSource.trailingPrefetchTargetCount,
                                            maxSourcePages: dataSource.trailingMaxSourcePages)
            }
        }
    }

    func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        guard indexPath.item >= items.count - 4 else { return }
        Task {
            await loadMoreItemsIfNeeded(targetCount: dataSource.trailingPrefetchTargetCount,
                                        maxSourcePages: dataSource.trailingMaxSourcePages)
        }
    }
}
