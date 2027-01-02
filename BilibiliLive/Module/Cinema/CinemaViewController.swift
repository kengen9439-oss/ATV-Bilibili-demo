//
//  CinemaViewController.swift
//  BilibiliLive
//

import SnapKit
import UIKit

struct CinemaSeason: Codable, Hashable {
    struct NewEP: Codable, Hashable {
        let cover: String
        let index_show: String
    }

    let title: String
    let cover: URL
    let season_id: Int
    let new_ep: NewEP
    let rating: String?
    let badge: String?
    let ss_horizontal_cover: String?

    private enum CodingKeys: String, CodingKey {
        case title, cover, season_id, new_ep, rating, badge, ss_horizontal_cover
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        title = try fields.decode(String.self, forKey: .title)
        cover = try fields.decode(URL.self, forKey: .cover)
        season_id = try fields.decode(Int.self, forKey: .season_id)
        new_ep = try fields.decode(NewEP.self, forKey: .new_ep)
        rating = (try? fields.decode(String.self, forKey: .rating))
            ?? (try? fields.decode(Double.self, forKey: .rating)).map { value in String(value) }
        badge = try? fields.decode(String.self, forKey: .badge)
        ss_horizontal_cover = try? fields.decode(String.self, forKey: .ss_horizontal_cover)
    }
}

final class CinemaViewController: UIViewController, BLTabBarContentVCProtocol {
    private struct CachedRank {
        let items: [CinemaSeason]
        let date: Date
    }

    private enum FocusZone {
        case outside, categories, status, hero, chart, wall
    }

    private static let categories = [
        RankCategoryInfo(title: "电影", rid: 2, isSeason: true),
        RankCategoryInfo(title: "电视剧", rid: 5, isSeason: true),
        RankCategoryInfo(title: "纪录片", rid: 3, isSeason: true),
        RankCategoryInfo(title: "综艺", rid: 7, isSeason: true),
        RankCategoryInfo(title: "番剧", rid: 1, isSeason: true),
        RankCategoryInfo(title: "国创", rid: 4, isSeason: true),
    ]

    private static let heroCount = 5
    private static let chartCount = 10
    private static let wallColumns = 6
    private static let wallSpacing: CGFloat = 36
    private static let wallRowSpacing: CGFloat = 44
    private static let wallRowHeight: CGFloat = 436
    private static let reloadInterval: TimeInterval = 60 * 60
    private static let heroInterval: UInt64 = 8_000_000_000

    // MARK: - Views

    private let backdropView = CinemaBackdropView()
    private let scrollView = UIScrollView()
    private let contentView = UIView()
    private let categoryStack = UIStackView()
    private var categoryPills = [CinemaPillControl]()
    private let statusView = CinemaStatusView()
    private let mainView = UIView()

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
    private let chartView = UICollectionView(frame: .zero, collectionViewLayout: CinemaViewController.makeChartLayout())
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
    /// Chart <-> a first wall row too short to sit under every chart card.
    private let wallGuide = UIFocusGuide()
    /// Empty space after the last poster -> last poster.
    private let wallTailGuide = UIFocusGuide()
    private var wallTailLeading: NSLayoutConstraint?
    private var wallTailTop: NSLayoutConstraint?

    // MARK: - State

    private var selectedCategory = 0
    private var cache = [Int: CachedRank]()
    private var items = [CinemaSeason]()
    private var chartItems = [CinemaSeason]()
    private var wallItems = [CinemaSeason]()
    private var heroIndex = 0
    private var synopses = [Int: String]()
    private var focusZone = FocusZone.outside
    private var isOnScreen = false

    private var loadTask: Task<Void, Never>?
    private var synopsisTask: Task<Void, Never>?
    private var rotationTask: Task<Void, Never>?

    private var heroItems: ArraySlice<CinemaSeason> { items.prefix(Self.heroCount) }
    private var category: RankCategoryInfo { Self.categories[selectedCategory] }

    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        guard isViewLoaded, !categoryPills.isEmpty else { return super.preferredFocusEnvironments }
        var targets = [UIFocusEnvironment]()
        if let target = contentFocusTarget { targets.append(target) }
        targets.append(categoryPills[selectedCategory])
        return targets
    }

    /// The control right below the pills, if the current state has one.
    private var contentFocusTarget: UIFocusEnvironment? {
        if !mainView.isHidden { return playButton }
        if !statusView.isHidden, statusView.showsRetry { return statusView.retryButton }
        return nil
    }

    deinit {
        loadTask?.cancel()
        synopsisTask?.cancel()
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
        setupChart()
        setupWall()
        setupFocusGuides()
        setContentScrollView(scrollView)
        selectCategory(0)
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

    private func isStale(_ cached: CachedRank) -> Bool {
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
            showItems(cached.items)
            if !force, !isStale(cached) { return }
        } else {
            showStatus(.loading)
        }

        loadTask = Task { [weak self] in
            do {
                let result = try await WebRequest.requestCinemaRank(for: rid)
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

    private func didLoad(_ result: [CinemaSeason], rid: Int) {
        guard !result.isEmpty else {
            if let cached = cache[rid] {
                // Keep the last good list and wait a full interval before asking again.
                cache[rid] = CachedRank(items: cached.items, date: Date())
            } else {
                showStatus(.empty("「\(category.title)」榜单暂时没有内容"))
            }
            return
        }
        cache[rid] = CachedRank(items: result, date: Date())
        showItems(result)
    }

    // MARK: - Rendering

    private func showStatus(_ state: CinemaStatusView.State) {
        let hadFocus = contentHasFocus
        items = []
        synopsisTask?.cancel()
        backdropView.show(nil)
        mainView.isHidden = true
        statusView.isHidden = false
        statusView.apply(state)
        finishStateChange(hadFocus: hadFocus)
    }

    private func showItems(_ newItems: [CinemaSeason]) {
        guard mainView.isHidden || newItems != items else { return }
        let hadStatusFocus = focusZone == .status
        items = newItems
        chartItems = Array(newItems.prefix(Self.chartCount))
        wallItems = Array(newItems.dropFirst(Self.chartCount))

        statusView.stop()
        statusView.isHidden = true
        mainView.isHidden = false

        chartView.reloadData()
        chartView.setContentOffset(.zero, animated: false)
        wallView.reloadData()
        wallTitleLabel.isHidden = wallItems.isEmpty
        wallView.isHidden = wallItems.isEmpty
        let rows = CGFloat(wallRows)
        let height: CGFloat = max(rows * (Self.wallRowHeight + Self.wallRowSpacing) - Self.wallRowSpacing, 0)
        wallHeight?.update(offset: height)

        pagerStack.isHidden = heroItems.count < 2
        pageControl.numberOfPages = heroItems.count
        showHero(0, animated: false)

        view.layoutIfNeeded()
        updateWallTailGuide()
        updateWallPosters()
        finishStateChange(hadFocus: hadStatusFocus)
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
        case .status, .hero, .chart, .wall:
            return true
        case .outside, .categories:
            return false
        }
    }

    private func openDetail(_ season: CinemaSeason) {
        guard presentedViewController == nil else { return }
        VideoDetailViewController.create(seasonId: season.season_id).present(from: self)
    }

    // MARK: - Hero

    private func showHero(_ index: Int, animated: Bool) {
        guard heroItems.indices.contains(index) else { return }
        heroIndex = index
        let season = items[index]
        backdropView.show(season.cinemaHeroURL)
        pageControl.currentPage = index
        pageLabel.text = "\(index + 1) / \(heroItems.count)"
        playButton.accessibilityLabel = "立即查看，" + season.title

        let updates: () -> Void = {
            self.heroTitleLabel.text = season.title
            self.heroMetaLabel.attributedText = season.cinemaMeta(font: .systemFont(ofSize: 28, weight: .semibold),
                                                                  category: self.category.title,
                                                                  includesBadge: true)
            self.heroSynopsisLabel.text = self.synopses[season.season_id]
        }
        if animated {
            UIView.transition(with: heroInfoStack, duration: 0.2, options: [.transitionCrossDissolve], animations: updates)
        } else {
            updates()
        }
        loadSynopsis(for: season.season_id)
    }

    /// The rank list has no synopsis, so it is filled in from the season endpoint when available.
    private func loadSynopsis(for seasonID: Int) {
        synopsisTask?.cancel()
        synopsisTask = nil
        guard synopses[seasonID] == nil else { return }
        synopsisTask = Task { [weak self] in
            // Skips the request while the user is flipping through pages.
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            guard let text = try? await WebRequest.requestCinemaSynopsis(seasonID: seasonID) else { return }
            guard !Task.isCancelled, let self else { return }
            self.synopses[seasonID] = text
            guard self.heroItems.indices.contains(self.heroIndex),
                  self.items[self.heroIndex].season_id == seasonID else { return }
            UIView.transition(with: self.heroSynopsisLabel, duration: 0.2, options: [.transitionCrossDissolve], animations: {
                self.heroSynopsisLabel.text = text
            })
        }
    }

    private func stepHero(by offset: Int) {
        let count = heroItems.count
        guard count > 1 else { return }
        showHero((heroIndex + offset + count) % count, animated: true)
        restartRotation()
    }

    private func restartRotation() {
        rotationTask?.cancel()
        rotationTask = nil
        guard isOnScreen, !mainView.isHidden, heroItems.count > 1, !UIAccessibility.isReduceMotionEnabled else { return }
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
        guard presentedViewController == nil, focusZone == .outside || focusZone == .categories, scrolledDistance < 120 else { return }
        let count = heroItems.count
        guard count > 1 else { return }
        showHero((heroIndex + 1) % count, animated: true)
    }

    // MARK: - Scrolling

    private var scrolledDistance: CGFloat {
        scrollView.contentOffset.y + scrollView.adjustedContentInset.top
    }

    private func updateBackdropFade() {
        let progress = min(max(scrolledDistance / 700, 0), 1)
        backdropView.alpha = 1 - progress * 0.85
    }

    private func updateWallPosters() {
        guard !mainView.isHidden, !wallItems.isEmpty else { return }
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
        if focused.isDescendant(of: wallView) { return .wall }
        return .outside
    }

    private func updateFocusGuides() {
        guard !categoryPills.isEmpty else { return }
        let selectedPill = categoryPills[selectedCategory]
        let showsContent = !mainView.isHidden

        // Only active from the tab bar; otherwise it would stop pills from moving up to it.
        entryGuide.isEnabled = focusZone == .outside
        entryGuide.preferredFocusEnvironments = [selectedPill]

        if focusZone != .categories {
            categoryGuide.isEnabled = true
            categoryGuide.preferredFocusEnvironments = [selectedPill]
        } else if let target = contentFocusTarget {
            categoryGuide.isEnabled = true
            categoryGuide.preferredFocusEnvironments = [target]
        } else {
            categoryGuide.isEnabled = false
        }

        heroGuide.isEnabled = showsContent
        heroGuide.preferredFocusEnvironments = focusZone == .hero ? [chartView] : [playButton]

        wallGuide.isEnabled = showsContent && !wallItems.isEmpty && wallItems.count < Self.wallColumns
        wallGuide.preferredFocusEnvironments = focusZone == .wall ? [chartView] : [wallView]

        let lastItem = IndexPath(item: wallItems.count - 1, section: 0)
        if showsContent, focusZone == .wall, hasWallTail, let lastCell = wallView.cellForItem(at: lastItem) {
            wallTailGuide.isEnabled = true
            wallTailGuide.preferredFocusEnvironments = [lastCell]
        } else {
            wallTailGuide.isEnabled = false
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
    static func makeChartLayout() -> UICollectionViewLayout {
        let layout = UICollectionViewFlowLayout()
        layout.scrollDirection = .horizontal
        layout.minimumLineSpacing = 24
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
        view.addSubview(backdropView)
        backdropView.snp.makeConstraints { make in
            make.edges.equalToSuperview()
        }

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

        contentView.addSubview(statusView)
        statusView.snp.makeConstraints { make in
            make.top.equalTo(categoryStack.snp.bottom)
            make.leading.trailing.equalToSuperview()
            make.height.equalTo(884)
            make.bottom.lessThanOrEqualToSuperview()
        }
        statusView.retryButton.onSelect = { [weak self] in
            self?.load(force: true)
        }

        contentView.addSubview(mainView)
        mainView.isHidden = true
        mainView.snp.makeConstraints { make in
            make.top.equalTo(categoryStack.snp.bottom)
            make.leading.trailing.bottom.equalToSuperview()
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
        heroTitleLabel.font = .systemFont(ofSize: 76, weight: .heavy)
        heroTitleLabel.textColor = CinemaStyle.textPrimary
        heroTitleLabel.numberOfLines = 2
        heroTitleLabel.adjustsFontSizeToFitWidth = true
        heroTitleLabel.minimumScaleFactor = 0.6
        heroMetaLabel.numberOfLines = 1

        heroSynopsisLabel.font = .systemFont(ofSize: 26, weight: .regular)
        heroSynopsisLabel.textColor = CinemaStyle.textSecondary
        heroSynopsisLabel.numberOfLines = 2
        // Fixed slot, so a synopsis arriving late never moves the title.
        let synopsisSlot = UIView()
        synopsisSlot.addSubview(heroSynopsisLabel)
        heroSynopsisLabel.snp.makeConstraints { make in
            make.top.leading.trailing.equalToSuperview()
            make.bottom.lessThanOrEqualToSuperview()
        }
        synopsisSlot.snp.makeConstraints { make in
            make.height.equalTo(68)
        }

        heroInfoStack.axis = .vertical
        heroInfoStack.spacing = 14
        heroInfoStack.addArrangedSubview(heroTitleLabel)
        heroInfoStack.addArrangedSubview(heroMetaLabel)
        heroInfoStack.addArrangedSubview(synopsisSlot)
        mainView.addSubview(heroInfoStack)
        mainView.addSubview(heroControls)
        heroControls.snp.makeConstraints { make in
            make.top.equalToSuperview().offset(360)
            make.leading.trailing.equalToSuperview().inset(CinemaStyle.margin)
            make.height.equalTo(CinemaStyle.actionHeight)
        }
        heroInfoStack.snp.makeConstraints { make in
            make.leading.equalToSuperview().offset(CinemaStyle.margin)
            make.width.equalTo(1060)
            make.top.greaterThanOrEqualToSuperview().offset(20)
            make.bottom.equalTo(heroControls.snp.top).offset(-22)
        }

        heroControls.addSubview(playButton)
        playButton.snp.makeConstraints { make in
            make.leading.top.bottom.equalToSuperview()
        }
        playButton.onSelect = { [weak self] in
            guard let self, self.heroItems.indices.contains(self.heroIndex) else { return }
            self.openDetail(self.items[self.heroIndex])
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

    func setupChart() {
        styleSectionTitle(chartTitleLabel, text: "热播榜")
        mainView.addSubview(chartTitleLabel)
        chartTitleLabel.snp.makeConstraints { make in
            make.top.equalTo(heroControls.snp.bottom).offset(34)
            make.leading.equalToSuperview().offset(CinemaStyle.margin)
            make.height.equalTo(44)
        }

        prepare(chartView)
        chartView.register(CinemaRankCell.self, forCellWithReuseIdentifier: "rank")
        mainView.addSubview(chartView)
        chartView.snp.makeConstraints { make in
            make.top.equalTo(chartTitleLabel.snp.bottom).offset(22)
            make.leading.trailing.equalToSuperview()
            make.height.equalTo(CinemaRankCell.cellHeight)
        }
    }

    func setupWall() {
        styleSectionTitle(wallTitleLabel, text: "全部榜单")
        mainView.addSubview(wallTitleLabel)
        wallTitleLabel.snp.makeConstraints { make in
            make.top.equalTo(chartView.snp.bottom).offset(48)
            make.leading.equalToSuperview().offset(CinemaStyle.margin)
            make.height.equalTo(44)
        }

        prepare(wallView)
        wallView.isScrollEnabled = false
        wallView.register(CinemaPosterCell.self, forCellWithReuseIdentifier: "poster")
        mainView.addSubview(wallView)
        wallView.snp.makeConstraints { make in
            make.top.equalTo(wallTitleLabel.snp.bottom).offset(28)
            make.leading.trailing.equalToSuperview().inset(CinemaStyle.margin)
            wallHeight = make.height.equalTo(0).constraint
            make.bottom.equalToSuperview().offset(-60)
        }
    }

    func setupFocusGuides() {
        for guide in [entryGuide, categoryGuide, heroGuide, wallGuide, wallTailGuide] {
            contentView.addLayoutGuide(guide)
        }
        for guide in [entryGuide, categoryGuide, heroGuide, wallGuide] {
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
        collectionView === chartView ? chartItems.count : wallItems.count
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
        if let cell = cell as? CinemaPosterCell, wallItems.indices.contains(indexPath.item) {
            cell.configure(season: wallItems[indexPath.item])
        }
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        guard collectionView === wallView, let cell = cell as? CinemaPosterCell else { return }
        cell.setPosterActive(isNearScreen(cell))
    }

    func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout, sizeForItemAt indexPath: IndexPath) -> CGSize {
        CGSize(width: CinemaRankCell.cellWidth(rank: indexPath.item + 1), height: CinemaRankCell.cellHeight)
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        let source = collectionView === chartView ? chartItems : wallItems
        guard source.indices.contains(indexPath.item) else { return }
        openDetail(source[indexPath.item])
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView === self.scrollView else { return }
        updateBackdropFade()
        updateWallPosters()
    }
}

// MARK: - Synopsis

private extension WebRequest {
    static func requestCinemaRank(for category: Int) async throws -> [CinemaSeason] {
        struct Resp: Decodable {
            let list: [CinemaSeason]
        }
        let res: Resp = try await request(url: "https://api.bilibili.com/pgc/web/rank/list", parameters: ["day": 3, "season_type": category], dataObj: "result")
        return res.list
    }

    static func requestCinemaSynopsis(seasonID: Int) async throws -> String {
        struct Resp: Codable {
            let evaluate: String?
        }
        let resp: Resp = try await request(url: "https://api.bilibili.com/pgc/view/web/season", parameters: ["season_id": seasonID], dataObj: "result")
        let text = resp.evaluate ?? ""
        return text.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
    }
}
