//
//  SearchResultViewController.swift
//  BilibiliLive
//
//  Created by whw on 2022/11/2.
//

import SnapKit
import UIKit

class SearchResultViewController: UIViewController {
    var collectionView: UICollectionView!
    var dataSource: UICollectionViewDiffableDataSource<SearchList, Item>!
    static let titleElementKind = "titleElementKind"

    enum Item: Hashable {
        case video(SearchResult.Video)
        case bangumi(SearchResult.Bangumi)
        case user(SearchResult.User)
        case liveRoom(SearchLiveResult.Result.LiveRoom)
    }

    private var searchText: String?
    private enum SearchResponse {
        case primary(SearchResult?)
        case live(SearchLiveResult?)
    }
    private var searchTask: Task<Void, Never>?
    private let suggestDelayWork = DelayWork(delay: 1.0, noDelayForFirstTask: true)
    private let hotSuggestLimit = 6
    private var hotSuggestsCache: [SuggestEntry] = []

    deinit {
        searchTask?.cancel()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = BLTheme.canvasBase
        BLTheme.installBackdrop(on: view)

        collectionView = UICollectionView(frame: .zero, collectionViewLayout: createLayout())
        collectionView.backgroundColor = .clear
        collectionView.delegate = self
        tabBarObservedScrollView = collectionView
        view.addSubview(collectionView)
        collectionView.snp.makeConstraints { make in
            make.edges.equalToSuperview()
        }
        configureDataSource()

        if let searchText { scheduleSearch(key: searchText) }
    }

    private func scheduleSearch(key: String) {
        searchTask?.cancel()
        collectionView.backgroundView = nil
        if dataSource.snapshot().numberOfItems > 0 {
            dataSource.apply(NSDiffableDataSourceSnapshot<SearchList, Item>(), animatingDifferences: false)
        }
        guard !key.isEmpty else { return }
        searchTask = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: 1_500_000_000)
            } catch { return }
            await withTaskGroup(of: SearchResponse.self) { group in
                group.addTask { .primary(try? await WebRequest.requestSearchResult(key: key)) }
                group.addTask { .live(try? await WebRequest.requestSearchLiveResult(key: key)) }
                var primary: SearchResult?
                var live: SearchLiveResult?
                var received = 0
                for await response in group {
                    guard !Task.isCancelled, let self, self.searchText == key else {
                        group.cancelAll()
                        return
                    }
                    switch response {
                    case let .primary(value): primary = value
                    case let .live(value): live = value
                    }
                    received += 1
                    self.updateSnapshot(searchResult: primary, liveResult: live, isFinal: received == 2)
                }
            }
        }
    }

    @MainActor
    private func updateSnapshot(searchResult: SearchResult?, liveResult: SearchLiveResult?, isFinal: Bool) {
        var currentSnapshot = NSDiffableDataSourceSnapshot<SearchList, Item>()
        let previous = dataSource.snapshot().sectionIdentifiers
        var seen = Set<Item>()
        func append(_ items: [Item], to section: SearchList) {
            let additions = items.filter { seen.insert($0).inserted }
            guard !additions.isEmpty else { return }
            let target = previous.first { $0.title == section.title } ?? section
            let existing = currentSnapshot.sectionIdentifiers.first { $0.title == section.title }
            if existing == nil { currentSnapshot.appendSections([target]) }
            currentSnapshot.appendItems(additions, toSection: existing ?? target)
        }

        let defaultHeight = NSCollectionLayoutDimension.fractionalWidth(Settings.displayStyle == .large ? 0.26 : 0.2)

        // 添加综合搜索结果
        if let searchResult {
            for section in searchResult.result {
                switch section {
                case let .video(data):
                    let list = SearchList(title: "视频", height: defaultHeight, scrollingBehavior: .continuous)
                    append(data.map { .video($0) }, to: list)
                case let .bangumi(data):
                    let list = SearchList(title: "番剧", height: defaultHeight, scrollingBehavior: .continuous)
                    append(data.map { .bangumi($0) }, to: list)
                case let .movie(data):
                    let list = SearchList(title: "影视", height: defaultHeight, scrollingBehavior: .none)
                    append(data.map { .bangumi($0) }, to: list)
                case let .user(data):
                    let list = SearchList(title: "用户", height: .estimated(140), scrollingBehavior: .continuous)
                    append(data.map { .user($0) }, to: list)
                case .none:
                    break
                }
            }
        }

        // 添加直播搜索结果
        if let liveResult, let liveRooms = liveResult.result.live_room, !liveRooms.isEmpty {
            let list = SearchList(title: "直播", height: defaultHeight, scrollingBehavior: .continuous)
            append(liveRooms.map { .liveRoom($0) }, to: list)
        }

        if currentSnapshot.numberOfItems == 0 {
            guard isFinal else { return }
            let label = UILabel()
            label.textColor = BLTheme.textSecondary
            label.textAlignment = .center
            label.text = searchResult == nil && liveResult == nil ? "搜索失败，请稍后重试" : "暂无搜索结果"
            collectionView.backgroundView = label
        }
        dataSource.apply(currentSnapshot, animatingDifferences: false)
    }
}

extension SearchResultViewController {
    private func createLayout() -> UICollectionViewLayout {
        let sectionProvider = { [weak self]
            (sectionIndex: Int, layoutEnvironment: NSCollectionLayoutEnvironment) -> NSCollectionLayoutSection? in
                guard let sections = self?.dataSource?.snapshot().sectionIdentifiers,
                      sections.indices.contains(sectionIndex) else { return nil }
                let sectionIdentifier = sections[sectionIndex]

                let section: NSCollectionLayoutSection
                if sectionIdentifier.scrollingBehavior == .none {
                    let groupSize = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1),
                                                           heightDimension: sectionIdentifier.height)
                    let itemSize = NSCollectionLayoutSize(widthDimension: sectionIdentifier.width,
                                                          heightDimension: .fractionalHeight(1))
                    let item = NSCollectionLayoutItem(layoutSize: itemSize)
                    let hSpacing: CGFloat = Settings.displayStyle == .large ? 20 : 14
                    item.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: hSpacing, bottom: 0, trailing: hSpacing)
                    let group = NSCollectionLayoutGroup.horizontal(layoutSize: groupSize, subitems: [item])
                    group.edgeSpacing = .init(leading: .fixed(0), top: .fixed(40), trailing: .fixed(0), bottom: .fixed(-60))
                    section = NSCollectionLayoutSection(group: group)
                } else {
                    let groupSize = NSCollectionLayoutSize(widthDimension: sectionIdentifier.width,
                                                           heightDimension: sectionIdentifier.height)
                    let itemSize = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1),
                                                          heightDimension: .fractionalHeight(1))
                    let item = NSCollectionLayoutItem(layoutSize: itemSize)
                    let hSpacing: CGFloat = Settings.displayStyle == .large ? 20 : 14
                    item.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: hSpacing, bottom: 0, trailing: hSpacing)
                    let group = NSCollectionLayoutGroup.horizontal(layoutSize: groupSize, subitems: [item])
                    group.edgeSpacing = .init(leading: .fixed(0), top: .fixed(40), trailing: .fixed(0), bottom: .fixed(0))
                    section = NSCollectionLayoutSection(group: group)
                    section.orthogonalScrollingBehavior = sectionIdentifier.scrollingBehavior
                }
                section.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 36, bottom: 0, trailing: 36)

                let titleSize = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0),
                                                       heightDimension: .estimated(44))
                let titleSupplementary = NSCollectionLayoutBoundarySupplementaryItem(
                    layoutSize: titleSize,
                    elementKind: FavoriteViewController.titleElementKind,
                    alignment: .top
                )
                section.boundarySupplementaryItems = [titleSupplementary]
                return section
        }

        let config = UICollectionViewCompositionalLayoutConfiguration()
        config.interSectionSpacing = 20

        let layout = UICollectionViewCompositionalLayout(
            sectionProvider: sectionProvider, configuration: config
        )
        return layout
    }

    private func configureDataSource() {
        let displayCell = UICollectionView.CellRegistration<FeedCollectionViewCell, any DisplayData> {
            $0.setup(data: $2)
        }
        let userCell = UICollectionView.CellRegistration<UpCell, SearchResult.User> {
            $0.nameLabel.text = $2.uname
            $0.despLabel.text = $2.usign
            $0.setAvatar($2.upic.addSchemeIfNeed())
        }
        dataSource = UICollectionViewDiffableDataSource<SearchList, Item>(collectionView: collectionView) {
            collectionView, indexPath, item in
            switch item {
            case let .video(item):
                return collectionView.dequeueConfiguredReusableCell(using: displayCell, for: indexPath, item: item)
            case let .bangumi(item):
                return collectionView.dequeueConfiguredReusableCell(using: displayCell, for: indexPath, item: item)
            case let .user(item):
                return collectionView.dequeueConfiguredReusableCell(using: userCell, for: indexPath, item: item)
            case let .liveRoom(item):
                return collectionView.dequeueConfiguredReusableCell(using: displayCell, for: indexPath, item: item)
            }
        }

        let supplementaryRegistration = UICollectionView.SupplementaryRegistration<TitleSupplementaryView>(elementKind: FavoriteViewController.titleElementKind) {
            [weak self] supplementaryView, _, indexPath in
            let sections = self?.dataSource?.snapshot().sectionIdentifiers ?? []
            supplementaryView.label.text = sections.indices.contains(indexPath.section) ? sections[indexPath.section].title : nil
        }

        dataSource.supplementaryViewProvider = { view, kind, index in
            return view.dequeueConfiguredReusableSupplementary(
                using: supplementaryRegistration, for: index
            )
        }
    }
}

extension SearchResultViewController: UICollectionViewDelegate {
    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard presentedViewController == nil, let data = dataSource.itemIdentifier(for: indexPath) else { return }
        switch data {
        case let .video(data):
            guard data.aid > 0 else { return }
            let detailVC = VideoDetailViewController.create(aid: data.aid, cid: 0)
            detailVC.present(from: self)
        case let .bangumi(data):
            guard data.season_id > 0 else { return }
            let detailVC = VideoDetailViewController.create(seasonId: data.season_id)
            detailVC.present(from: self)
        case let .user(data):
            guard data.mid > 0 else { return }
            let upSpaceVC = UpSpaceViewController()
            upSpaceVC.mid = data.mid
            present(upSpaceVC, animated: true)
        case let .liveRoom(data):
            guard data.roomid > 0 else { return }
            let playerVC = LivePlayerViewController()
            let room = LiveRoom(
                title: data.title,
                room_id: data.roomid,
                uname: data.uname,
                area_v2_name: data.cate_name,
                keyframe: data.cover?.absoluteString,
                face: data.uface,
                cover_from_user: data.user_cover
            )
            playerVC.room = room
            present(playerVC, animated: true)
        }
    }

    func indexPathForPreferredFocusedView(in collectionView: UICollectionView) -> IndexPath? {
        if let currentSnapshot = dataSource?.snapshot(), let section = currentSnapshot.sectionIdentifiers.first,
           currentSnapshot.numberOfItems(inSection: section) > 0 {
            return IndexPath(item: 0, section: 0)
        }
        return nil
    }

    func collectionView(_ collectionView: UICollectionView, didUpdateFocusIn context: UICollectionViewFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        // 从搜索框进入结果查看时，认为本搜索词是用户想要的，保存搜索历史
        if context.previouslyFocusedIndexPath == nil, context.nextFocusedIndexPath != nil,
           let searchText, !searchText.isEmpty {
            Settings.addHistory(searchText)
        }
    }
}

extension SearchResultViewController: UISearchResultsUpdating {
    func updateSearchResults(for searchController: UISearchController) {
        let text = searchController.searchBar.text ?? ""
        guard text != "清空历史", text != searchText else { return }
        searchText = text
        if isViewLoaded, dataSource != nil { scheduleSearch(key: text) }
        if !text.isEmpty {
            suggestDelayWork.submit { [weak self, weak searchController] in
                let result = try? await WebRequest.requestSuggest(key: text)
                guard !Task.isCancelled, self?.searchText == text else { return }
                searchController?.searchSuggestions = (result?.result.tag ?? []).map {
                    SuggestEntry(title: $0.term, iconImage: UIImage(systemName: "magnifyingglass"))
                }
            }
        } else {
            suggestDelayWork.cancel()
            searchController.searchSuggestions = buildSuggestions(hotSuggests: hotSuggestsCache)
            guard hotSuggestsCache.isEmpty else { return }
            let limit = hotSuggestLimit
            suggestDelayWork.submit { [weak self, weak searchController] in
                let result = try await WebRequest.requestSearchHotMobile(limit: limit)
                guard let self, !Task.isCancelled, self.searchText == text else { return }
                self.hotSuggestsCache = result.list.map {
                    SuggestEntry(title: $0.show_name, iconImage: UIImage(systemName: "flame"))
                }
                searchController?.searchSuggestions = self.buildSuggestions(hotSuggests: self.hotSuggestsCache)
            }
        }
    }

    func updateSearchResults(for searchController: UISearchController, selecting searchSuggestion: any UISearchSuggestion) {
        // 选中建议词后添加搜索历史
        if searchSuggestion.localizedDescription == "清空历史" {
            Settings.clearHistory()
            searchController.searchSuggestions = []
            searchController.searchBar.text = nil
            searchText = nil
            updateSearchResults(for: searchController)
        } else if let text = searchController.searchBar.text {
            Settings.addHistory(text)
        }
    }
}

private extension SearchResultViewController {
    func buildSuggestions(hotSuggests: [SuggestEntry]) -> [SuggestEntry] {
        buildHistorySuggestions() + hotSuggests
    }

    func buildHistorySuggestions() -> [SuggestEntry] {
        var suggests = Settings.searchHistories.map {
            SuggestEntry(title: $0, iconImage: UIImage(systemName: "clock"))
        }
        if !suggests.isEmpty {
            suggests.append(SuggestEntry(title: "清空历史", iconImage: UIImage(systemName: "trash")))
        }
        return suggests
    }
}

extension WebRequest {
    static func requestSearchResult(key: String) async throws -> SearchResult {
        try await request(url: "https://api.bilibili.com/x/web-interface/search/all/v2", parameters: ["keyword": key])
    }

    static func requestSearchLiveResult(key: String) async throws -> SearchLiveResult {
        try await request(url: "https://api.bilibili.com/x/web-interface/wbi/search/type", parameters: ["keyword": key, "search_type": "live"])
    }

    static func requestSuggest(key: String) async throws -> SuggestResult {
        try await request(url: "https://api.bilibili.com/x/web-interface/suggest", parameters: ["term": key])
    }

    static func requestSearchHotMobile(limit: Int) async throws -> SearchHotMobileResult {
        try await request(url: "https://app.bilibili.com/x/v2/search/trending/ranking", parameters: ["limit": limit])
    }
}

struct SearchResult: Decodable, Hashable {
    struct Video: Codable, Hashable, DisplayData {
        let type: String
        let author: String
        let upic: String
        let aid: Int
        let pubdate: Int
        let danmaku: Int
        let play: Int?
        let duration: String?

        // DisplayData
        var title: String
        var ownerName: String { author }
        let pic: URL?
        var avatar: URL? { URL(string: upic) }
        var date: String? { DateFormatter.stringFor(timestamp: pubdate) }
        var overlay: DisplayOverlay? {
            var leftItems = [DisplayOverlay.DisplayOverlayItem]()
            var rightItems = [DisplayOverlay.DisplayOverlayItem]()
            leftItems.append(DisplayOverlay.DisplayOverlayItem(icon: "play.rectangle", text: play == 0 ? "-" : play?.numberString() ?? "-"))
            leftItems.append(DisplayOverlay.DisplayOverlayItem(icon: "list.bullet.rectangle", text: danmaku == 0 ? "-" : danmaku.numberString()))
            if let duration {
                rightItems.append(DisplayOverlay.DisplayOverlayItem(icon: nil, text: duration))
            }
            return DisplayOverlay(leftItems: leftItems, rightItems: rightItems)
        }
    }

    struct Bangumi: Codable, Hashable, DisplayData {
        let season_id: Int
        let styles: String
        let cover: URL
        let pubtime: Int

        // DisplayData
        var title: String
        var ownerName: String { styles }
        var pic: URL? { cover }
        var date: String? { DateFormatter.stringFor(timestamp: pubtime) }
    }

    struct User: Codable, Hashable {
        let uname: String
        let upic: URL
        let usign: String
        let mid: Int
    }

    enum DataType: String, Codable {
        case video
        case media_bangumi
        case media_ft
        case bili_user
    }

    enum Section: Decodable, Hashable {
        case video(_ video: [Video])
        case bangumi(_ bangumi: [Bangumi])
        case movie(_ movie: [Bangumi])
        case user(_ user: [User])
        case none

        enum CodingKeys: CodingKey {
            case result_type
            case data
        }

        init(from decoder: Decoder) throws {
            let container: KeyedDecodingContainer<SearchResult.Section.CodingKeys> = try decoder.container(keyedBy: SearchResult.Section.CodingKeys.self)
            let result_type = try? container.decode(DataType.self, forKey: .result_type)
            switch result_type {
            case .video:
                var video = try container.decode([Video].self, forKey: .data)
                video.indices.forEach({ video[$0].title = video[$0].title.removingHTMLTags() })
                // 过滤只保留视频类型，去掉直播和课堂等类型
                video = video.filter { $0.type == "video" }
                self = .video(video)
            case .media_bangumi:
                var bangumi = try container.decode([Bangumi].self, forKey: .data)
                if bangumi.count == 0 {
                    self = .none
                    break
                }
                bangumi.indices.forEach({ bangumi[$0].title = bangumi[$0].title.removingHTMLTags() })
                self = .bangumi(bangumi)
            case .media_ft:
                var bangumi = try container.decode([Bangumi].self, forKey: .data)
                if bangumi.count == 0 {
                    self = .none
                    break
                }
                bangumi.indices.forEach({ bangumi[$0].title = bangumi[$0].title.removingHTMLTags() })
                self = .movie(bangumi)
            case .bili_user:
                let user = try container.decode([User].self, forKey: .data)
                if user.count == 0 {
                    self = .none
                    break
                }
                self = .user(user)
            case .none:
                self = .none
            }
        }
    }

    let result: [Section]
}

struct SearchList: Hashable {
    let title: String
    let width = NSCollectionLayoutDimension.fractionalWidth(Settings.displayStyle.fractionalWidth)
    let height: NSCollectionLayoutDimension
    let scrollingBehavior: UICollectionLayoutSectionOrthogonalScrollingBehavior
}

struct SearchLiveResult: Decodable, Hashable {
    struct Result: Codable, Hashable {
        let live_room: [LiveRoom]?

        struct LiveRoom: Codable, Hashable, DisplayData {
            let uname: String
            let uface: URL?
            let user_cover: URL?
            let cover: URL?
            let roomid: Int
            let cate_name: String
            let titleWithHtml: String

            // DisplayData
            var title: String { titleWithHtml.removingHTMLTags() }
            var ownerName: String { uname.removingHTMLTags() }
            var pic: URL? { cover?.addSchemeIfNeed() }
            var avatar: URL? { uface?.addSchemeIfNeed() }
            var overlay: DisplayOverlay? {
                var leftItems = [DisplayOverlay.DisplayOverlayItem]()
                leftItems.append(DisplayOverlay.DisplayOverlayItem(icon: nil, text: cate_name))
                return DisplayOverlay(leftItems: leftItems)
            }

            enum CodingKeys: String, CodingKey {
                case uname, uface, user_cover, cover, roomid, cate_name
                case titleWithHtml = "title"
            }
        }
    }

    let result: Result
}

struct SuggestResult: Decodable, Hashable {
    struct Result: Codable, Hashable {
        let tag: [Tag]

        struct Tag: Codable, Hashable {
            let term: String
        }
    }

    let result: Result
}

struct SearchHotMobileResult: Decodable, Hashable {
    let trackid: String
    let list: [Item]

    struct Item: Codable, Hashable {
        let position: Int
        let keyword: String
        let show_name: String
        let word_type: Int
        let icon: URL?
        let hot_id: Int
    }
}

class SuggestEntry: NSObject, UISearchSuggestion {
    var localizedSuggestion: String? {
        return title
    }

    var localizedDescription: String? {
        return title
    }

    var representedObject: Any?

    var title: String
    var iconImage: UIImage? = nil

    init(title: String, iconImage: UIImage? = nil) {
        self.title = title
        self.iconImage = iconImage
    }
}
