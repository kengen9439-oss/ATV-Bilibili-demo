//
//  CinemaViewController.swift
//  BilibiliLive
//

import Alamofire
import Kingfisher
import SnapKit
import SwiftyJSON
import UIKit

struct CinemaSeason: Equatable {
    enum Destination: Equatable {
        case season(Int)
        case episode(Int)

        init?(link: String) {
            guard let parts = URLComponents(string: link),
                  let host = parts.host?.lowercased(), host == "bilibili.com" || host.hasSuffix(".bilibili.com") else { return nil }
            let path = parts.path.split(separator: "/")
            guard path.count >= 2, path[path.count - 2] == "play", let slug = path.last,
                  let id = Int(slug.dropFirst(2)), id > 0 else { return nil }
            switch slug.prefix(2) {
            case "ss": self = .season(id)
            case "ep": self = .episode(id)
            default: return nil
            }
        }
    }

    let title: String
    let cover: URL
    let destination: Destination
    var seasonID: Int?
    let rating: String?
    let badge: String?
    let badgeImage: URL?
    let subtitle: String?
    let episodeInfo: String?

    init?(_ item: JSON, banner: Bool = false) {
        func text(_ field: JSON) -> String? {
            let value = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            return ["", "null", "undefined"].contains(value.lowercased()) ? nil : value
        }
        func positiveID(_ field: JSON) -> Int? {
            guard let id = Int(field.stringValue), id > 0 else { return nil }
            return id
        }

        let image = banner ? (text(item["big_cover"]) ?? text(item["cover"])) : text(item["cover"])
        guard let name = text(item["title"]), let url = CinemaStyle.imageURL(image) else { return nil }
        let link = Destination(link: item["link"].stringValue)
        let season = positiveID(item["season_id"])
        let episode = positiveID(item["ep_id"]) ?? positiveID(item["episode_id"])
        // Honor editorial deep links. Never interpret an activity's item_id as a season.
        if banner, let link {
            destination = link
        } else if let season {
            destination = .season(season)
        } else if let episode {
            destination = .episode(episode)
        } else if let link {
            destination = link
        } else {
            return nil
        }
        if case let .season(id) = destination {
            seasonID = id
        } else {
            seasonID = season
        }
        title = name
        cover = url
        rating = text(item["rating"])
        badge = text(item["badge"]) ?? text(item["badge_info"]["text"])
        badgeImage = CinemaStyle.imageURL(text(item["img_badge"]))
        subtitle = text(item["sub_title"]) ?? text(item["play_title"]) ?? text(item["desc"])
        episodeInfo = text(item["new_ep"]["index_show"]) ?? text(item["bottom_right_badge"]["text"])
    }
}

private struct CachedCategory {
    let ranks: [CinemaSeason]
    let banners: [CinemaSeason]
    let hot: [CinemaSeason]
    let date = Date()

    init(ranks: [CinemaSeason], banners: [CinemaSeason], hot: [CinemaSeason]) {
        self.ranks = ranks
        self.hot = hot
        let top = Set(ranks.prefix(5).compactMap { $0.seasonID })
        self.banners = banners.filter { banner in
            guard let id = banner.seasonID else { return false }
            return !top.contains(id)
        }
    }
}

final class CinemaViewController: UIViewController, BLTabBarContentVCProtocol {
    private enum FocusZone: Equatable {
        case outside, categories, status, hero, chart, hot, wall
    }

    private static let categories = [
        RankCategoryInfo(title: "电影", rid: 2, isSeason: true),
        RankCategoryInfo(title: "电视剧", rid: 5, isSeason: true),
        RankCategoryInfo(title: "纪录片", rid: 3, isSeason: true),
        RankCategoryInfo(title: "综艺", rid: 7, isSeason: true),
        RankCategoryInfo(title: "番剧", rid: 1, isSeason: true),
        RankCategoryInfo(title: "国创", rid: 4, isSeason: true),
    ]

    private static let chartCount = 10
    private static let wallColumns = 6
    private static let wallSpacing: CGFloat = 36
    private static let wallRowSpacing: CGFloat = 44
    private static let wallRowHeight = CinemaPosterCell.cellHeight
    private static let reloadInterval: TimeInterval = 60 * 60
    private static let heroInterval: UInt64 = 8_000_000_000

    // MARK: - Views

    private let backdropView = CinemaBackdropView()
    private let scrollView = UIScrollView()
    private let contentView = UIView()
    private let categoryStack = UIStackView()
    private var categoryPills = [CinemaPillControl]()
    private let statusView = CinemaStatusView()
    private let sections = UIStackView()
    private let heroContainer = UIView()
    private let heroBadge = UIImageView()
    private let chartSection = UIView()
    private let hotSection = UIView()
    private let wallSection = UIView()

    private let heroInfoStack = UIStackView()
    private let heroTitleLabel = UILabel()
    private let heroMetaLabel = UILabel()
    private let heroSynopsisLabel = UILabel()
    private let heroControls = UIView()
    private let playButton = CinemaPillControl(title: "立即查看", symbol: "play.fill", idleFill: UIColor(white: 1.0, alpha: 0.2))
    private let pagerStack = UIStackView()
    private let previousButton = CinemaPillControl(title: nil, symbol: "chevron.left", accessibilityTitle: "上一部", idleFill: UIColor(white: 1.0, alpha: 0.14))
    private let nextButton = CinemaPillControl(title: nil, symbol: "chevron.right", accessibilityTitle: "下一部", idleFill: UIColor(white: 1.0, alpha: 0.14))
    private let pageLabel = UILabel()
    private let pageControl = UIPageControl()

    private let chartTitleLabel = UILabel()
    private let chartView = UICollectionView(frame: .zero, collectionViewLayout: CinemaViewController.makeShelfLayout(spacing: 24))
    private let hotTitleLabel = UILabel()
    private let hotView = UICollectionView(frame: .zero, collectionViewLayout: CinemaViewController.makeShelfLayout(spacing: CinemaViewController.wallSpacing))
    private let wallTitleLabel = UILabel()
    private let wallView = UICollectionView(frame: .zero, collectionViewLayout: CinemaViewController.makeWallLayout())
    private var wallHeight: Constraint?

    // MARK: - Focus guides

    /// Tab bar -> selected pill.
    private let entryGuide = UIFocusGuide()
    /// Pills <-> hero button (or retry button).
    private let categoryGuide = UIFocusGuide()
    /// Hero controls <-> chart.
    private let heroGuide = UIFocusGuide()
    private let hotGuide = UIFocusGuide()
    /// The last visible shelf above the wall changes with the response.
    private let wallGuide = UIFocusGuide()
    /// Empty space after the last poster -> last poster.
    private let wallTailGuide = UIFocusGuide()
    private var wallTailLeading: NSLayoutConstraint?
    private var wallTailTop: NSLayoutConstraint?

    // MARK: - State

    private var selectedCategory = 0
    private var cache = [Int: CachedCategory]()
    private var heroItems = [CinemaSeason]()
    private var hotItems = [CinemaSeason]()
    private var chartItems = [CinemaSeason]()
    private var wallItems = [CinemaSeason]()
    private var heroIndex = 0
    private var focusZone = FocusZone.outside
    private var isOnScreen = false

    private var loadTask: Task<Void, Never>?
    private var rotationTask: Task<Void, Never>?

    private var category: RankCategoryInfo { Self.categories[selectedCategory] }

    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        guard isViewLoaded, !categoryPills.isEmpty else { return super.preferredFocusEnvironments }
        var targets = [UIFocusEnvironment]()
        if focusZone == .wall, !wallSection.isHidden { targets.append(wallView) }
        if focusZone == .hot, !hotSection.isHidden { targets.append(hotView) }
        if focusZone == .chart, !chartSection.isHidden { targets.append(chartView) }
        if contentHasFocus, let target = contentFocusTarget { targets.append(target) }
        targets.append(categoryPills[selectedCategory])
        return targets
    }

    /// The control right below the pills, if the current state has one.
    private var contentFocusTarget: UIFocusEnvironment? {
        if !heroContainer.isHidden { return playButton }
        if !chartSection.isHidden { return chartView }
        if !statusView.isHidden, statusView.showsRetry { return statusView.retryButton }
        return nil
    }

    deinit {
        loadTask?.cancel()
        rotationTask?.cancel()
    }

    // MARK: - Life cycle

    override func viewDidLoad() {
        super.viewDidLoad()
        extendedLayoutIncludesOpaqueBars = true
        view.backgroundColor = CinemaStyle.base
        setupScaffold()
        setupCategories()
        setupHero()
        setupShelf(chartSection, title: chartTitleLabel, collection: chartView, ranked: true)
        setupShelf(hotSection, title: hotTitleLabel, collection: hotView, ranked: false)
        setupWall()
        setupFocusGuides()
        setContentScrollView(scrollView)
        selectCategory(0)
        NotificationCenter.default.addObserver(self, selector: #selector(restartRotation), name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(didBecomeActive), name: UIApplication.didBecomeActiveNotification, object: nil)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        isOnScreen = true
        reloadIfStale()
        restartRotation()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        isOnScreen = false
        rotationTask?.cancel()
        rotationTask = nil
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateWallTailGuide()
        updateWallPosters()
    }

    @objc private func didBecomeActive() {
        guard isOnScreen else { return }
        reloadIfStale()
    }

    // MARK: - Loading

    /// Play/Pause on the remote, forwarded by the tab bar controller.
    func reloadData() {
        guard isViewLoaded else { return }
        load(force: true)
    }

    private func reloadIfStale() {
        guard loadTask == nil, let cached = cache[category.rid], isStale(cached) else { return }
        load(force: true)
    }

    private func isStale(_ cached: CachedCategory) -> Bool {
        Date().timeIntervalSince(cached.date) > Self.reloadInterval
    }

    private func selectCategory(_ index: Int) {
        guard Self.categories.indices.contains(index) else { return }
        selectedCategory = index
        for (offset, pill) in categoryPills.enumerated() {
            pill.isSelected = offset == index
        }
        load(force: false)
    }

    private func load(force: Bool) {
        loadTask?.cancel()
        loadTask = nil
        let rid = category.rid
        if let cached = cache[rid] {
            showItems(cached)
            if !force, !isStale(cached) { return }
        } else {
            showStatus(.loading)
        }

        loadTask = Task { [weak self] in
            do {
                let result = try await CinemaFeed.load(rid)
                guard !Task.isCancelled, let self else { return }
                self.loadTask = nil
                self.didLoad(result, rid: rid)
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.loadTask = nil
                Logger.warn("Cinema rank \(rid) failed: \(error)")
                // A failed refresh keeps the list that is already on screen.
                if self.cache[rid] == nil {
                    self.showStatus(.failed("榜单加载失败，请检查网络后重试"))
                }
            }
        }
    }

    private func didLoad(_ result: CachedCategory, rid: Int) {
        guard !result.ranks.isEmpty else {
            if let cached = cache[rid] {
                // Keep the last good list and wait a full interval before asking again.
                cache[rid] = CachedCategory(ranks: cached.ranks, banners: cached.banners, hot: cached.hot)
            } else {
                showStatus(.empty("「\(category.title)」榜单暂时没有内容"))
            }
            return
        }
        cache[rid] = result
        showItems(result)
    }

    // MARK: - Rendering

    private func showStatus(_ state: CinemaStatusView.State) {
        let hadFocus = contentHasFocus
        heroItems = []
        chartItems = []
        hotItems = []
        wallItems = []
        backdropView.show(nil)
        clearHeroBadge()
        for collection in [chartView, hotView, wallView] {
            collection.reloadData()
        }
        for section in [heroContainer, chartSection, hotSection, wallSection] {
            section.isHidden = true
        }
        statusView.isHidden = false
        statusView.apply(state)
        finishStateChange(hadFocus: hadFocus)
    }

    private func showItems(_ content: CachedCategory) {
        let chart = Array(content.ranks.prefix(Self.chartCount))
        let wall = Array(content.ranks.dropFirst(Self.chartCount))
        guard !statusView.isHidden || chart != chartItems || wall != wallItems ||
            content.hot != hotItems || content.banners != heroItems else { return }
        let hadFocus = contentHasFocus
        chartItems = chart
        wallItems = wall
        hotItems = content.hot
        heroItems = content.banners
        statusView.stop()
        statusView.isHidden = true
        heroContainer.isHidden = heroItems.isEmpty
        chartSection.isHidden = false
        hotSection.isHidden = hotItems.isEmpty
        wallSection.isHidden = wallItems.isEmpty

        for collection in [chartView, hotView, wallView] {
            collection.reloadData()
            collection.setContentOffset(.zero, animated: false)
        }
        let rows = CGFloat(wallRows)
        wallHeight?.update(offset: max(rows * (Self.wallRowHeight + Self.wallRowSpacing) - Self.wallRowSpacing, 0))

        pagerStack.isHidden = heroItems.count < 2
        pageControl.numberOfPages = heroItems.count
        if heroItems.isEmpty {
            backdropView.show(nil)
            clearHeroBadge()
        } else {
            showHero(0, animated: false)
        }

        view.layoutIfNeeded()
        updateWallTailGuide()
        updateWallPosters()
        finishStateChange(hadFocus: hadFocus)
    }

    private func finishStateChange(hadFocus: Bool) {
        updateFocusGuides()
        restartRotation()
        guard hadFocus else { return }
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
    }

    private var contentHasFocus: Bool {
        switch focusZone {
        case .status, .hero, .chart, .hot, .wall:
            return true
        case .outside, .categories:
            return false
        }
    }

    private func openDetail(_ season: CinemaSeason) {
        guard presentedViewController == nil else { return }
        switch season.destination {
        case let .season(id):
            VideoDetailViewController.create(seasonId: id).present(from: self)
        case let .episode(id):
            VideoDetailViewController.create(epid: id).present(from: self)
        }
    }

    // MARK: - Hero

    private func clearHeroBadge() {
        heroBadge.kf.cancelDownloadTask()
        heroBadge.kf.setImage(with: nil as URL?)
    }

    private func showHero(_ index: Int, animated: Bool) {
        guard heroItems.indices.contains(index) else { return }
        heroIndex = index
        let season = heroItems[index]
        backdropView.show(season.cover)
        pageControl.currentPage = index
        pageLabel.text = "\(index + 1) / \(heroItems.count)"
        playButton.accessibilityLabel = "立即查看，" + season.title
        heroBadge.kf.cancelDownloadTask()
        heroBadge.kf.setImage(with: season.badgeImage)
        heroBadge.isHidden = season.badgeImage == nil

        let updates: () -> Void = { [weak self] in
            guard let self else { return }
            self.heroTitleLabel.text = season.title
            self.heroMetaLabel.text = season.badge
            self.heroMetaLabel.isHidden = season.badge == nil || season.badgeImage != nil
            self.heroSynopsisLabel.text = season.subtitle
            self.heroSynopsisLabel.isHidden = season.subtitle == nil
        }
        if animated, !UIAccessibility.isReduceMotionEnabled {
            UIView.transition(with: heroInfoStack, duration: 0.2, options: [.transitionCrossDissolve, .beginFromCurrentState], animations: updates)
        } else {
            updates()
        }
    }

    private func stepHero(by offset: Int) {
        let count = heroItems.count
        guard count > 1 else { return }
        showHero((heroIndex + offset + count) % count, animated: true)
        restartRotation()
    }

    @objc private func restartRotation() {
        rotationTask?.cancel()
        rotationTask = nil
        guard isOnScreen, !heroContainer.isHidden, heroItems.count > 1, !UIAccessibility.isReduceMotionEnabled else { return }
        rotationTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: Self.heroInterval)
                guard !Task.isCancelled, let self else { return }
                self.rotateHeroIfIdle()
            }
        }
    }

    /// Never swaps the title under a user who is about to press the hero button or is browsing below it.
    private func rotateHeroIfIdle() {
        guard presentedViewController == nil, focusZone == .outside || focusZone == .categories, scrolledDistance < 1, !UIAccessibility.isReduceMotionEnabled else { return }
        let count = heroItems.count
        guard count > 1 else { return }
        showHero((heroIndex + 1) % count, animated: true)
    }

    // MARK: - Scrolling

    private var scrolledDistance: CGFloat {
        scrollView.contentOffset.y + scrollView.adjustedContentInset.top
    }

    private func updateWallPosters() {
        guard !wallSection.isHidden, !wallItems.isEmpty else { return }
        for case let cell as CinemaPosterCell in wallView.visibleCells {
            cell.setPosterActive(isNearScreen(cell))
        }
    }

    private func isNearScreen(_ cell: UICollectionViewCell) -> Bool {
        let window = wallView.convert(scrollView.bounds, from: scrollView).insetBy(dx: 0, dy: -700)
        return window.intersects(cell.frame)
    }

    // MARK: - Focus

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        focusZone = zone(of: context.nextFocusedView)
        updateFocusGuides()
        if focusZone == .categories, Settings.sideMenuAutoSelectChange,
           let index = categoryPills.firstIndex(where: { $0 === context.nextFocusedView }), index != selectedCategory
        {
            selectCategory(index)
        }
    }

    private func zone(of focused: UIView?) -> FocusZone {
        guard let focused else { return .outside }
        if focused.isDescendant(of: categoryStack) { return .categories }
        if focused.isDescendant(of: statusView) { return .status }
        if focused.isDescendant(of: heroControls) { return .hero }
        if focused.isDescendant(of: chartView) { return .chart }
        if focused.isDescendant(of: hotView) { return .hot }
        if focused.isDescendant(of: wallView) { return .wall }
        return .outside
    }

    private func updateFocusGuides() {
        guard !categoryPills.isEmpty else { return }
        let selectedPill = categoryPills[selectedCategory]
        let showsContent = !chartSection.isHidden

        // Only active from the tab bar; otherwise it would stop pills from moving up to it.
        entryGuide.isEnabled = focusZone == .outside
        entryGuide.preferredFocusEnvironments = [selectedPill]

        categoryGuide.isEnabled = focusZone != .categories || contentFocusTarget != nil
        if focusZone == .categories, let target = contentFocusTarget {
            categoryGuide.preferredFocusEnvironments = [target]
        } else {
            categoryGuide.preferredFocusEnvironments = [selectedPill]
        }

        heroGuide.isEnabled = showsContent && !heroContainer.isHidden
        heroGuide.preferredFocusEnvironments = focusZone == .hero ? [chartView] : [playButton]
        hotGuide.isEnabled = showsContent && !hotSection.isHidden
        hotGuide.preferredFocusEnvironments = focusZone == .chart ? [hotView] : [chartView]
        let aboveWall = hotSection.isHidden ? chartView : hotView
        wallGuide.isEnabled = showsContent && !wallSection.isHidden
        wallGuide.preferredFocusEnvironments = focusZone == .wall ? [aboveWall] : [wallView]

        if showsContent, focusZone == .wall, hasWallTail,
           let lastCell = wallView.cellForItem(at: IndexPath(item: wallItems.count - 1, section: 0)) {
            wallTailGuide.isEnabled = true
            wallTailGuide.preferredFocusEnvironments = [lastCell]
        } else {
            wallTailGuide.isEnabled = false
            wallTailGuide.preferredFocusEnvironments = []
        }
    }

    private var wallRows: Int {
        (wallItems.count + Self.wallColumns - 1) / Self.wallColumns
    }

    private var hasWallTail: Bool {
        wallRows > 1 && wallItems.count % Self.wallColumns != 0
    }

    private func updateWallTailGuide() {
        guard hasWallTail, wallView.bounds.width > 0 else { return }
        let columns = CGFloat(Self.wallColumns)
        let pitch = (wallView.bounds.width + Self.wallSpacing) / columns
        let leading = CGFloat(wallItems.count % Self.wallColumns) * pitch
        let top = CGFloat(wallRows - 1) * (Self.wallRowHeight + Self.wallRowSpacing)
        if wallTailLeading?.constant != leading { wallTailLeading?.constant = leading }
        if wallTailTop?.constant != top { wallTailTop?.constant = top }
    }
}

// MARK: - Layout

private extension CinemaViewController {
    static func makeShelfLayout(spacing: CGFloat) -> UICollectionViewLayout {
        let layout = UICollectionViewFlowLayout()
        layout.scrollDirection = .horizontal
        layout.minimumLineSpacing = spacing
        layout.minimumInteritemSpacing = 0
        layout.sectionInset = UIEdgeInsets(top: 0, left: CinemaStyle.margin, bottom: 0, right: CinemaStyle.margin)
        return layout
    }

    static func makeWallLayout() -> UICollectionViewLayout {
        let item = NSCollectionLayoutItem(layoutSize: NSCollectionLayoutSize(
            widthDimension: .fractionalWidth(1.0 / CGFloat(wallColumns)),
            heightDimension: .fractionalHeight(1)
        ))
        let group = NSCollectionLayoutGroup.horizontal(
            layoutSize: NSCollectionLayoutSize(
                widthDimension: .fractionalWidth(1),
                heightDimension: .absolute(wallRowHeight)
            ),
            repeatingSubitem: item,
            count: wallColumns
        )
        group.interItemSpacing = .fixed(wallSpacing)
        let section = NSCollectionLayoutSection(group: group)
        section.interGroupSpacing = wallRowSpacing
        let configuration = UICollectionViewCompositionalLayoutConfiguration()
        configuration.contentInsetsReference = .none
        return UICollectionViewCompositionalLayout(section: section, configuration: configuration)
    }

    func setupScaffold() {
        view.addSubview(scrollView)
        scrollView.delegate = self
        scrollView.alwaysBounceVertical = true
        scrollView.showsVerticalScrollIndicator = false
        scrollView.snp.makeConstraints { make in
            make.edges.equalToSuperview()
        }

        scrollView.addSubview(contentView)
        contentView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            contentView.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            contentView.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            contentView.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            contentView.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            contentView.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor),
        ])

        contentView.addSubview(categoryStack)
        categoryStack.spacing = 14
        categoryStack.snp.makeConstraints { make in
            make.top.equalToSuperview().offset(14)
            make.leading.equalToSuperview().offset(CinemaStyle.margin)
            make.height.equalTo(CinemaStyle.pillHeight)
        }

        contentView.addSubview(sections)
        sections.axis = .vertical
        sections.snp.makeConstraints { make in
            make.top.equalTo(categoryStack.snp.bottom).offset(16)
            make.leading.trailing.equalToSuperview()
            make.bottom.equalToSuperview().offset(-60)
        }
        for section in [statusView, heroContainer, chartSection, hotSection, wallSection] {
            sections.addArrangedSubview(section)
            section.isHidden = true
        }
        statusView.snp.makeConstraints { make in
            make.height.equalTo(884).priority(999)
        }
        statusView.retryButton.onSelect = { [weak self] in
            self?.load(force: true)
        }
    }

    func setupCategories() {
        for (index, category) in Self.categories.enumerated() {
            let pill = CinemaPillControl(title: category.title)
            pill.onSelect = { [weak self] in
                self?.selectCategory(index)
            }
            categoryPills.append(pill)
            categoryStack.addArrangedSubview(pill)
        }
    }

    func setupHero() {
        heroContainer.snp.makeConstraints { make in
            make.height.equalTo(540).priority(999)
        }
        heroContainer.addSubview(backdropView)
        backdropView.snp.makeConstraints { make in
            make.edges.equalToSuperview()
        }

        heroBadge.contentMode = .scaleAspectFit
        heroBadge.snp.makeConstraints { make in
            make.width.equalTo(112)
            make.height.equalTo(36).priority(999)
        }
        heroMetaLabel.font = .systemFont(ofSize: 23, weight: .semibold)
        heroMetaLabel.textColor = CinemaStyle.textPrimary
        heroTitleLabel.font = .systemFont(ofSize: 54, weight: .bold)
        heroTitleLabel.textColor = CinemaStyle.textPrimary
        heroTitleLabel.adjustsFontSizeToFitWidth = true
        heroTitleLabel.minimumScaleFactor = 0.65
        heroSynopsisLabel.font = .systemFont(ofSize: 26, weight: .medium)
        heroSynopsisLabel.textColor = CinemaStyle.textSecondary

        heroInfoStack.axis = .vertical
        heroInfoStack.alignment = .leading
        heroInfoStack.spacing = 8
        for label in [heroBadge, heroMetaLabel, heroTitleLabel, heroSynopsisLabel] as [UIView] {
            heroInfoStack.addArrangedSubview(label)
        }
        heroContainer.addSubview(heroInfoStack)
        heroContainer.addSubview(heroControls)
        heroControls.snp.makeConstraints { make in
            make.bottom.equalToSuperview().offset(-32)
            make.leading.trailing.equalToSuperview().inset(CinemaStyle.margin)
            make.height.equalTo(CinemaStyle.actionHeight)
        }
        heroInfoStack.snp.makeConstraints { make in
            make.leading.equalTo(heroControls)
            make.width.equalTo(1060)
            make.bottom.equalTo(heroControls.snp.top).offset(-20)
        }

        heroControls.addSubview(playButton)
        playButton.snp.makeConstraints { make in
            make.leading.top.bottom.equalToSuperview()
        }
        playButton.onSelect = { [weak self] in
            guard let self, self.heroItems.indices.contains(self.heroIndex) else { return }
            self.openDetail(self.heroItems[self.heroIndex])
        }

        pageLabel.font = .monospacedDigitSystemFont(ofSize: 28, weight: .semibold)
        pageLabel.textColor = CinemaStyle.textPrimary
        pageControl.isUserInteractionEnabled = false
        pageControl.pageIndicatorTintColor = UIColor(white: 1.0, alpha: 0.35)
        pageControl.currentPageIndicatorTintColor = .white
        pagerStack.alignment = .center
        pagerStack.spacing = 20
        for pagerView in [previousButton, pageLabel, pageControl, nextButton] as [UIView] {
            pagerStack.addArrangedSubview(pagerView)
        }
        for button in [previousButton, nextButton] {
            button.snp.makeConstraints { make in
                make.width.height.equalTo(CinemaStyle.actionHeight)
            }
        }
        previousButton.onSelect = { [weak self] in
            self?.stepHero(by: -1)
        }
        nextButton.onSelect = { [weak self] in
            self?.stepHero(by: 1)
        }
        heroControls.addSubview(pagerStack)
        pagerStack.snp.makeConstraints { make in
            make.trailing.top.bottom.equalToSuperview()
        }
    }

    func setupShelf(_ section: UIView, title: UILabel, collection: UICollectionView, ranked: Bool) {
        setupSection(section, title: title, text: ranked ? "热播榜" : "正在热播", collection: collection)
        if ranked {
            collection.register(CinemaRankCell.self, forCellWithReuseIdentifier: "rank")
        } else {
            collection.register(CinemaPosterCell.self, forCellWithReuseIdentifier: "poster")
        }
        collection.snp.makeConstraints { make in
            make.leading.trailing.equalToSuperview()
            make.height.equalTo(CinemaPosterCell.cellHeight)
        }
    }

    func setupWall() {
        setupSection(wallSection, title: wallTitleLabel, text: "全部榜单", collection: wallView)
        wallView.isScrollEnabled = false
        wallView.register(CinemaPosterCell.self, forCellWithReuseIdentifier: "poster")
        wallView.snp.makeConstraints { make in
            make.leading.trailing.equalToSuperview().inset(CinemaStyle.margin)
            wallHeight = make.height.equalTo(0).constraint
        }
    }

    func setupSection(_ section: UIView, title: UILabel, text: String, collection: UICollectionView) {
        styleSectionTitle(title, text: text)
        section.addSubview(title)
        title.snp.makeConstraints { make in
            make.top.equalToSuperview().offset(36)
            make.leading.equalToSuperview().offset(CinemaStyle.margin)
            make.height.equalTo(44)
        }
        prepare(collection)
        section.addSubview(collection)
        collection.snp.makeConstraints { make in
            make.top.equalTo(title.snp.bottom).offset(26)
            // Allow the vertical stack to collapse this entire section.
            make.bottom.equalToSuperview().priority(999)
        }
    }

    func setupFocusGuides() {
        for guide in [entryGuide, categoryGuide, heroGuide, hotGuide, wallGuide, wallTailGuide] {
            contentView.addLayoutGuide(guide)
        }
        for guide in [entryGuide, categoryGuide, heroGuide, hotGuide, wallGuide] {
            NSLayoutConstraint.activate([
                guide.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
                guide.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            ])
        }
        let tailLeading = wallTailGuide.leadingAnchor.constraint(equalTo: wallView.leadingAnchor)
        let tailTop = wallTailGuide.topAnchor.constraint(equalTo: wallView.topAnchor)
        wallTailLeading = tailLeading
        wallTailTop = tailTop
        NSLayoutConstraint.activate([
            entryGuide.topAnchor.constraint(equalTo: contentView.topAnchor),
            entryGuide.bottomAnchor.constraint(equalTo: categoryStack.topAnchor, constant: -2),
            categoryGuide.topAnchor.constraint(equalTo: categoryStack.bottomAnchor, constant: 4),
            categoryGuide.heightAnchor.constraint(equalToConstant: 12),
            heroGuide.topAnchor.constraint(equalTo: chartTitleLabel.topAnchor),
            heroGuide.bottomAnchor.constraint(equalTo: chartTitleLabel.bottomAnchor),
            hotGuide.topAnchor.constraint(equalTo: hotTitleLabel.topAnchor),
            hotGuide.bottomAnchor.constraint(equalTo: hotTitleLabel.bottomAnchor),
            wallGuide.topAnchor.constraint(equalTo: wallTitleLabel.topAnchor),
            wallGuide.bottomAnchor.constraint(equalTo: wallTitleLabel.bottomAnchor),
            tailLeading,
            tailTop,
            wallTailGuide.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            wallTailGuide.heightAnchor.constraint(equalToConstant: Self.wallRowHeight),
        ])
        updateFocusGuides()
    }

    func styleSectionTitle(_ label: UILabel, text: String) {
        label.text = text
        label.font = .systemFont(ofSize: 36, weight: .bold)
        label.textColor = CinemaStyle.textPrimary
    }

    func prepare(_ collectionView: UICollectionView) {
        collectionView.backgroundColor = .clear
        collectionView.clipsToBounds = false
        collectionView.contentInsetAdjustmentBehavior = .never
        collectionView.showsHorizontalScrollIndicator = false
        collectionView.showsVerticalScrollIndicator = false
        collectionView.remembersLastFocusedIndexPath = true
        collectionView.dataSource = self
        collectionView.delegate = self
    }
}

// MARK: - Collection views

extension CinemaViewController: UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        items(in: collectionView).count
    }

    private func items(in collection: UICollectionView) -> [CinemaSeason] {
        if collection === chartView { return chartItems }
        return collection === hotView ? hotItems : wallItems
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        if collectionView === chartView {
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "rank", for: indexPath)
            if let cell = cell as? CinemaRankCell, chartItems.indices.contains(indexPath.item) {
                cell.configure(season: chartItems[indexPath.item], rank: indexPath.item + 1)
                cell.setPosterActive(true)
            }
            return cell
        }
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "poster", for: indexPath)
        let source = items(in: collectionView)
        if let cell = cell as? CinemaPosterCell, source.indices.contains(indexPath.item) {
            cell.configure(season: source[indexPath.item], showsSubtitle: collectionView === hotView)
            if collectionView === hotView { cell.setPosterActive(true) }
        }
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        guard collectionView === wallView, let cell = cell as? CinemaPosterCell else { return }
        cell.setPosterActive(isNearScreen(cell))
    }

    func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout, sizeForItemAt indexPath: IndexPath) -> CGSize {
        let width = collectionView === chartView ? CinemaRankCell.cellWidth(rank: indexPath.item + 1) : CinemaPosterCell.posterWidth
        return CGSize(width: width, height: CinemaPosterCell.cellHeight)
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        let source = items(in: collectionView)
        guard source.indices.contains(indexPath.item) else { return }
        openDetail(source[indexPath.item])
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView === self.scrollView else { return }
        updateWallPosters()
    }
}

// MARK: - Public PGC feeds

private enum CinemaFeed {
    static func load(_ rid: Int) async throws -> CachedCategory {
        let animation = rid == 1 || rid == 4
        async let banners = optionalItems(path: bannerPath(rid), rid: rid, banner: true)
        async let hot = optionalItems(path: "page/pc/\(animation ? "bangumi" : "cinema")/tab", rid: rid, banner: false)
        let data = try await request("season/rank/web/list?day=3&season_type=\(rid)")
        guard let list = data["list"].array else { throw URLError(.cannotParseResponse) }
        let ranks = list.compactMap { CinemaSeason($0) }
        guard !ranks.isEmpty else { return CachedCategory(ranks: [], banners: [], hot: []) }
        let (artwork, shelf) = await (banners, hot)
        return CachedCategory(ranks: ranks, banners: artwork, hot: shelf)
    }

    private static func bannerPath(_ rid: Int) -> String {
        switch rid {
        case 1, 4:
            // The desktop anime and guochuang pages request this variant for web_banner_v4.
            let name = rid == 1 ? "anime" : "guochuang"
            return "page/web/v3?name=\(name)&abtest_key=ogv_channel_page_26_9&abtest_result=1"
        case 5: return "page/web/v2?name=tv"
        case 3: return "page/web/v2?name=documentary"
        case 7: return "page/web/v2?name=variety"
        default: return "page/web/v2?name=movie"
        }
    }

    private static func optionalItems(path: String, rid: Int, banner: Bool) async -> [CinemaSeason] {
        do {
            let data = try await request(path)
            let modules = data["modules"].arrayValue
            if banner {
                let module = modules.first { $0["style"].stringValue.hasPrefix("web_banner_") }
                guard let module else { return [] }
                let items = module["items"].arrayValue.compactMap { CinemaSeason($0, banner: true) }
                return await resolveBannerSeasons(items)
            }
            // Skip the mixed 正在热播 module. The category-specific v_cards have portrait covers.
            let cards = modules.filter { $0["style"].string == "v_card" && $0["title"].string != "正在热播" }
            return cards.flatMap { $0["items"].arrayValue }.compactMap { item -> CinemaSeason? in
                guard item["season_type"].intValue == rid, item["is_preview"].intValue == 0 else { return nil }
                return CinemaSeason(item)
            }
        } catch {
            if !Task.isCancelled { Logger.warn("Cinema \(rid) optional feed failed: \(path)") }
            return []
        }
    }

    // Episode-only links can use a campaign title unrelated to the season's rank title.
    // Resolve just those IDs in parallel and retain the editorial order.
    private static func resolveBannerSeasons(_ banners: [CinemaSeason]) async -> [CinemaSeason] {
        await withTaskGroup(of: (Int, Int?).self) { group in
            for (index, banner) in banners.enumerated() {
                guard banner.seasonID == nil, case let .episode(ep) = banner.destination else { continue }
                group.addTask {
                    do {
                        let info = try await request("view/web/season?ep_id=\(ep)", dataObj: "result")
                        return (index, Int(info["season_id"].stringValue))
                    } catch {
                        if !Task.isCancelled { Logger.warn("Cinema episode \(ep) lookup failed") }
                        return (index, nil)
                    }
                }
            }
            var resolved = banners
            for await (index, id) in group {
                if let id, id > 0 { resolved[index].seasonID = id }
            }
            return resolved
        }
    }

    private static func request(_ path: String, dataObj: String = "data") async throws -> JSON {
        // Use the app's anonymous session directly so switching tabs also cancels the HTTP task.
        try Task.checkCancellation()
        let bytes = try await RequestSessions.anonymous
            .request("https://api.bilibili.com/pgc/" + path, headers: ["User-Agent": Keys.userAgent, "Referer": Keys.referer])
            .validate(statusCode: 200..<300)
            .serializingData(automaticallyCancelling: true).value
        try Task.checkCancellation()
        let response = try JSON(data: bytes)
        guard response["code"].stringValue == "0" else { throw URLError(.badServerResponse) }
        return response[dataObj]
    }
}
