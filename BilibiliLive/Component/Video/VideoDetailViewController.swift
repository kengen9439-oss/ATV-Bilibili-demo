//
//  VideoDetailViewController.swift
//  BilibiliLive
//
//  Created by yicheng on 2021/4/17.
//

import AVKit
import Combine
import Foundation
import UIKit

import Alamofire
import Kingfisher
import MarqueeLabel
import SnapKit
import TVUIKit

private struct PageRange {
    let startIndex: Int
    let endIndex: Int

    var title: String {
        "\(startIndex + 1) - \(endIndex + 1)"
    }
}

class VideoDetailViewController: UIViewController {
    @IBOutlet var backgroundImageView: UIImageView!
    @IBOutlet var effectContainerView: UIVisualEffectView!
    @IBOutlet var titleLabel: UILabel!
    @IBOutlet var upButton: BLCustomTextButton!
    @IBOutlet var followButton: BLCustomButton!
    @IBOutlet var coverImageView: UIImageView!
    @IBOutlet var playButton: BLCustomButton!
    @IBOutlet var likeButton: BLCustomButton!
    @IBOutlet var coinButton: BLCustomButton!
    @IBOutlet var noteView: NoteDetailView!
    @IBOutlet var dislikeButton: BLCustomButton!
    @IBOutlet var actionButtonSpaceView: UIView!
    @IBOutlet var durationLabel: UILabel!
    @IBOutlet var playCountLabel: UILabel!
    @IBOutlet var danmakuLabel: UILabel!
    @IBOutlet var uploadTimeLabel: UILabel!
    @IBOutlet var bvidLabel: UILabel!
    @IBOutlet var followersLabel: UILabel!
    @IBOutlet var avatarImageView: UIImageView!
    @IBOutlet var favButton: BLCustomButton!
    @IBOutlet var pageCollectionView: UICollectionView!
    @IBOutlet var recommandCollectionView: UICollectionView!
    @IBOutlet var replysCollectionView: UICollectionView!
    @IBOutlet var repliesCollectionViewHeightConstraints: NSLayoutConstraint!
    @IBOutlet var ugcCollectionView: UICollectionView!
    @IBOutlet var pageView: UIView!
    @IBOutlet var ugcLabel: UILabel!
    @IBOutlet var ugcView: UIView!

    private var loadingView = UIActivityIndicatorView()

    private var pageCollectionViewTopToTitleConstraint: Constraint?
    private var pageCollectionViewTopToRangeConstraint: Constraint?
    private let pageRangeSize = 20
    private var pageRanges = [PageRange]()
    private lazy var pageRangeCollectionView: UICollectionView = {
        let collectionView = UICollectionView(frame: .zero, collectionViewLayout: makePageRangeCollectionViewLayout())
        collectionView.register(BLTextOnlyCollectionViewCell.self, forCellWithReuseIdentifier: String(describing: BLTextOnlyCollectionViewCell.self))
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.backgroundColor = .clear
        collectionView.clipsToBounds = false
        collectionView.isHidden = true
        return collectionView
    }()

    private var epid = 0
    private var seasonId = 0
    private var aid = 0
    private var cid = 0
    private var startsPlaybackImmediately = false
    private var initialPlayerInfo: InitialPlayerInfo?
    private var lastPlayCid: Int?
    private var lastPlayTitle: String?
    private var playTimeInSecond: Int?
    private var subType: Int?
    private var data: VideoDetail?
    @IBOutlet var scrollView: UIScrollView!
    private var didSentCoins = 0 {
        didSet {
            coinButton.isOn = didSentCoins > 0
        }
    }

    private var isBangumi = false
    private var startTime = 0
    private var pages = [VideoPage]()
    private var replys: Replys?
    private var subTitles: [SubtitleData]?

    private var allUgcEpisodes = [VideoDetail.Info.UgcSeason.UgcVideoInfo]()

    private var subscriptions = [AnyCancellable]()
    private let detailPlayContextCache = PlayContextCache()
    private lazy var detailWarmupManager = PlayerMediaWarmupManager(playContextCache: detailPlayContextCache)
    private var prewarmTask: Task<Void, Never>?
    private var detailTask: Task<Void, Never>?
    private var detailID = UUID()
    private var pendingError: Error?
    private var detailVisible = false
    private var likeInFlight = false
    private var loadingFavorites = false
    private var changedLike = false
    private var changedFavorite = false

    deinit {
        detailTask?.cancel()
        prewarmTask?.cancel()
    }

    static func create(aid: Int, cid: Int?, epid: Int? = nil) -> VideoDetailViewController {
        let vc = UIStoryboard(name: "Main", bundle: .main).instantiateViewController(identifier: String(describing: self)) as! VideoDetailViewController
        vc.aid = aid
        vc.cid = cid ?? 0
        vc.epid = epid ?? 0
        return vc
    }

    static func create(epid: Int) -> VideoDetailViewController {
        let vc = UIStoryboard(name: "Main", bundle: .main).instantiateViewController(identifier: String(describing: self)) as! VideoDetailViewController
        vc.epid = epid
        return vc
    }

    static func create(seasonId: Int) -> VideoDetailViewController {
        let vc = UIStoryboard(name: "Main", bundle: .main).instantiateViewController(identifier: String(describing: self)) as! VideoDetailViewController
        vc.seasonId = seasonId
        return vc
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        view.backgroundColor = BLTheme.canvasBase
        effectContainerView.effect = UIBlurEffect(style: BLTheme.glassBlurStyle)
        effectContainerView.contentView.backgroundColor = BLTheme.detailOverlayTint
        coverImageView.layer.cornerRadius = 18
        coverImageView.layer.cornerCurve = .continuous
        coverImageView.clipsToBounds = true
        coverImageView.layer.borderWidth = 1
        coverImageView.layer.borderColor = BLTheme.hairlineBorder.cgColor

        pageCollectionView.register(BLTextOnlyCollectionViewCell.self, forCellWithReuseIdentifier: String(describing: BLTextOnlyCollectionViewCell.self))
        pageCollectionView.collectionViewLayout = makePageCollectionViewLayout()
        pageCollectionView.clipsToBounds = false
        // Lets a focused comment card's shadow spill past the row.
        replysCollectionView.clipsToBounds = false
        setupPageRangeCollectionView()
        recommandCollectionView.register(RelatedVideoCell.self, forCellWithReuseIdentifier: String(describing: RelatedVideoCell.self))
        ugcCollectionView.register(RelatedVideoCell.self, forCellWithReuseIdentifier: String(describing: RelatedVideoCell.self))
        recommandCollectionView.collectionViewLayout = makeRelatedVideoCollectionViewLayout()
        ugcCollectionView.collectionViewLayout = makeRelatedVideoCollectionViewLayout()
        noteView.onPrimaryAction = {
            [weak self] note in
            let detail = ContentDetailViewController.createDesp(content: note.label.text ?? "")
            self?.present(detail, animated: true)
        }

        var focusGuide = UIFocusGuide()
        view.addLayoutGuide(focusGuide)
        NSLayoutConstraint.activate([
            focusGuide.topAnchor.constraint(equalTo: upButton.topAnchor),
            focusGuide.leftAnchor.constraint(equalTo: followButton.rightAnchor),
            focusGuide.rightAnchor.constraint(equalTo: coverImageView.leftAnchor),
            focusGuide.bottomAnchor.constraint(equalTo: upButton.bottomAnchor),
        ])
        focusGuide.preferredFocusEnvironments = [followButton]

        focusGuide = UIFocusGuide()
        view.addLayoutGuide(focusGuide)
        NSLayoutConstraint.activate([
            focusGuide.topAnchor.constraint(equalTo: actionButtonSpaceView.topAnchor),
            focusGuide.leftAnchor.constraint(equalTo: actionButtonSpaceView.leftAnchor),
            focusGuide.rightAnchor.constraint(equalTo: actionButtonSpaceView.rightAnchor),
            focusGuide.bottomAnchor.constraint(equalTo: actionButtonSpaceView.bottomAnchor),
        ])
        focusGuide.preferredFocusEnvironments = [dislikeButton]

        replysCollectionView.publisher(for: \.contentSize).sink { [weak self] newSize in
            self?.repliesCollectionViewHeightConstraints.constant = newSize.height
            self?.view.setNeedsLayout()
        }.store(in: &subscriptions)

        startFetch(loadPlayerInfo: !startsPlaybackImmediately)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        syncLocalWatchProgress()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        detailVisible = true
        presentPendingError()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        detailVisible = false
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed || isMovingFromParent || navigationController?.isBeingDismissed == true {
            detailID = UUID()
            detailTask?.cancel()
            detailTask = nil
            cancelPrewarm()
            backgroundImageView.kf.cancelDownloadTask()
            coverImageView.kf.cancelDownloadTask()
            avatarImageView.kf.cancelDownloadTask()
        }
    }

    private func cancelPrewarm() {
        guard prewarmTask != nil else { return }
        prewarmTask?.cancel()
        prewarmTask = nil
        let manager = detailWarmupManager
        Task {
            await manager.cancelAll()
        }
    }

    override var preferredFocusedView: UIView? {
        return playButton
    }

    private func updatePlayProgressIfNeeded(progress: BangumiInfo.UserStatus.Progress?, episode: BangumiInfo.Episode) {
        guard let lastEpId = progress?.last_ep_id,
              let lastTime = progress?.last_time,
              lastEpId == episode.id
        else {
            return
        }
        playTimeInSecond = lastTime
        lastPlayCid = episode.cid
        lastPlayTitle = episode.title + " " + episode.long_title
    }

    private func setupPageRangeCollectionView() {
        guard let titleLabel = pageView.subviews.compactMap({ $0 as? UILabel }).first(where: { $0.text == "视频选集" }) else { return }

        pageView.addSubview(pageRangeCollectionView)

        let storyboardTopConstraints = pageView.constraints.filter { constraint in
            (constraint.firstItem as? UICollectionView) === pageCollectionView && constraint.firstAttribute == .top
        }
        storyboardTopConstraints.forEach { $0.isActive = false }

        let storyboardHeightConstraints = (pageView.constraints + pageCollectionView.constraints).filter { constraint in
            (constraint.firstItem as? UICollectionView) === pageCollectionView && constraint.firstAttribute == .height
        }
        storyboardHeightConstraints.forEach { $0.isActive = false }

        pageRangeCollectionView.snp.makeConstraints { make in
            make.leading.trailing.equalToSuperview()
            make.top.equalTo(titleLabel.snp.bottom).offset(30)
            make.height.equalTo(90)
        }
        pageCollectionView.snp.makeConstraints { make in
            pageCollectionViewTopToTitleConstraint = make.top.equalTo(titleLabel.snp.bottom).offset(30).constraint
            pageCollectionViewTopToRangeConstraint = make.top.equalTo(pageRangeCollectionView.snp.bottom).offset(30).constraint
            make.height.equalTo(150)
        }
        pageCollectionViewTopToRangeConstraint?.deactivate()
    }

    private func updatePageRanges() {
        guard pages.count >= pageRangeSize else {
            pageRanges = []
            setPageRangeCollectionViewHidden(true)
            return
        }

        pageRanges = stride(from: 0, to: pages.count, by: pageRangeSize).map { startIndex in
            PageRange(startIndex: startIndex, endIndex: min(startIndex + pageRangeSize, pages.count) - 1)
        }
        setPageRangeCollectionViewHidden(false)
    }

    private func setPageRangeCollectionViewHidden(_ isHidden: Bool) {
        pageRangeCollectionView.isHidden = isHidden
        if isHidden {
            pageCollectionViewTopToRangeConstraint?.deactivate()
            pageCollectionViewTopToTitleConstraint?.activate()
        } else {
            pageCollectionViewTopToTitleConstraint?.deactivate()
            pageCollectionViewTopToRangeConstraint?.activate()
        }
    }

    private func setupLoading() {
        effectContainerView.isHidden = true
        guard loadingView.superview == nil else { return }
        view.addSubview(loadingView)
        loadingView.color = .white
        loadingView.style = .large
        loadingView.startAnimating()
        loadingView.makeConstraintsBindToCenterOfSuperview()
    }

    func present(from vc: UIViewController, direatlyEnterVideo: Bool = Settings.direatlyEnterVideo) {
        guard vc.presentedViewController == nil, !vc.isBeingDismissed else { return }
        startsPlaybackImmediately = direatlyEnterVideo
        if !direatlyEnterVideo {
            vc.present(self, animated: true)
        } else {
            vc.present(self, animated: false) { [weak self] in
                guard let self, self.presentedViewController == nil, !self.isBeingDismissed else { return }
                let player = VideoPlayerViewController(playInfo: PlayInfo(aid: self.aid, cid: self.cid, epid: self.epid, seasonId: self.seasonId > 0 ? self.seasonId : nil, lastPlayCid: self.lastPlayCid, playTimeInSecond: self.playTimeInSecond))
                self.present(player, animated: true)
            }
        }
    }

    private func exit(with error: Error) {
        loadingView.stopAnimating()
        loadingView.removeFromSuperview()
        pendingError = error
        presentPendingError()
    }

    private func presentPendingError() {
        guard let error = pendingError, detailVisible, viewIfLoaded?.window != nil,
              !isBeingDismissed, presentedViewController == nil else { return }
        pendingError = nil
        let alertVC = UIAlertController(title: "获取失败", message: error.localizedDescription, preferredStyle: .alert)
        alertVC.addAction(UIAlertAction(title: "Ok", style: .cancel, handler: { [weak self] action in
            self?.dismiss(animated: true)
        }))
        present(alertVC, animated: true, completion: nil)
    }

    private func startFetch(loadPlayerInfo: Bool = true) {
        detailTask?.cancel()
        detailID = UUID()
        pendingError = nil
        cancelPrewarm()
        initialPlayerInfo = nil
        lastPlayCid = nil
        lastPlayTitle = nil
        playTimeInSecond = nil
        didSentCoins = 0
        changedLike = false
        changedFavorite = false
        likeInFlight = false
        loadingFavorites = false
        likeButton.isOn = false
        favButton.isOn = false
        dislikeButton.isOn = false
        favButton.isHidden = false
        replys = nil
        replysCollectionView.reloadData()
        scrollView.setContentOffset(.zero, animated: false)
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
        backgroundImageView.alpha = 0
        setupLoading()
        pageView.isHidden = true
        setPageRangeCollectionViewHidden(true)
        ugcView.isHidden = true
        detailTask = Task { [weak self] in
            guard !Task.isCancelled, let self else { return }
            await self.fetchData(loadPlayerInfo: loadPlayerInfo)
        }
    }

    private func showRelatedVideo(aid: Int, cid: Int) {
        self.aid = aid
        self.cid = cid
        epid = 0
        seasonId = 0
        subType = nil
        isBangumi = false
        startsPlaybackImmediately = false
        startFetch()
    }

    private func fetchData(loadPlayerInfo: Bool) async {
        let requestID = detailID
        defer {
            if requestID == detailID { detailTask = nil }
        }
        do {
            if seasonId > 0 {
                isBangumi = true
                let info = try await WebRequest.requestBangumiInfo(seasonID: seasonId)
                try Task.checkCancellation()
                subType = info.type
                if let epi = info.episodes.first(where: { $0.id == info.user_status?.progress?.last_ep_id }) ?? info.episodes.first ?? info.section?.first?.episodes.first {
                    aid = epi.aid
                    cid = epi.cid
                    epid = epi.id
                    updatePlayProgressIfNeeded(progress: info.user_status?.progress, episode: epi)
                } else {
                    throw ValidationError.argumentInvalid(message: "未找到可播放的剧集")
                }
                pages = info.episodes.map({ VideoPage(cid: $0.cid, page: $0.aid, epid: $0.id, from: "", part: $0.title + " " + $0.long_title) })
            } else if epid > 0 {
                isBangumi = true
                let info = try await WebRequest.requestBangumiInfo(epid: epid)
                try Task.checkCancellation()
                seasonId = info.season_id
                subType = info.type
                if let epi = info.findEpisodeById(epid) {
                    aid = epi.aid
                    cid = epi.cid
                    updatePlayProgressIfNeeded(progress: info.user_status?.progress, episode: epi)
                } else {
                    throw NSError(domain: "get epi fail", code: -1)
                }
                pages = info.episodes.map({ VideoPage(cid: $0.cid, page: $0.aid, epid: $0.id, from: "", part: $0.title + " " + $0.long_title) })
            }
            let data: VideoDetail
            var prefetchedPlayerInfo: PlayerInfo?
            if !isBangumi, loadPlayerInfo, cid > 0 {
                let requestedAid = aid
                let requestedCid = cid
                async let detailReq = WebRequest.requestDetailVideo(aid: requestedAid)
                async let playerInfoReq: PlayerInfo? = try? WebRequest.requestPlayerInfo(aid: requestedAid, cid: requestedCid)
                data = try await detailReq
                prefetchedPlayerInfo = await playerInfoReq
            } else {
                data = try await WebRequest.requestDetailVideo(aid: aid)
            }
            try Task.checkCancellation()

            if let redirect = data.View.redirect_url?.lastPathComponent, redirect.starts(with: "ep"), let id = Int(redirect.dropFirst(2)), !isBangumi {
                isBangumi = true
                epid = id
                let info = try await WebRequest.requestBangumiInfo(epid: epid)
                try Task.checkCancellation()
                seasonId = info.season_id
                subType = info.type
                pages = info.episodes.map({ VideoPage(cid: $0.cid, page: $0.aid, epid: $0.id, from: "", part: $0.title + " " + $0.long_title) })
                if let epi = info.findEpisodeById(epid) {
                    aid = epi.aid
                    cid = epi.cid
                    updatePlayProgressIfNeeded(progress: info.user_status?.progress, episode: epi)
                }
            }
            if !isBangumi, loadPlayerInfo {
                let requestedAid = aid
                let requestedCid = cid == 0 ? data.View.cid : cid
                // Resume metadata is optional. Do not block a playable detail
                // page on a second identical request after the prefetch failed.
                if cid == 0 {
                    prefetchedPlayerInfo = try? await WebRequest.requestPlayerInfo(aid: requestedAid, cid: requestedCid)
                    try Task.checkCancellation()
                    cid = data.View.cid
                    if let last = prefetchedPlayerInfo?.last_play_cid, last > 0,
                       data.View.pages?.contains(where: { $0.cid == last }) != false {
                        cid = last
                    }
                }
                if let playInfo = prefetchedPlayerInfo {
                    initialPlayerInfo = InitialPlayerInfo(aid: requestedAid, cid: requestedCid, info: playInfo)
                }
                if let playInfo = prefetchedPlayerInfo, playInfo.last_play_cid == cid, playInfo.playTimeInSecond > 0 {
                    playTimeInSecond = playInfo.playTimeInSecond
                    lastPlayCid = playInfo.last_play_cid
                    lastPlayTitle = data.View.pages?.first(where: { $0.cid == cid })?.part
                }
            } else if !isBangumi, cid == 0 {
                cid = data.View.cid
            }
            update(with: data)
        } catch let err {
            guard !Task.isCancelled else { return }
            if case let .statusFail(code, _) = err as? RequestError, code == -404 {
                // 解锁港澳台番剧处理
                let ok = await fetchAreaLimitBangumiData()
                guard !Task.isCancelled else { return }
                if !ok {
                    self.exit(with: err)
                    return
                }
            } else {
                self.exit(with: err)
                return
            }
        }

        WebRequest.requestReplys(aid: aid) { [weak self] replys in
            guard let self, self.detailID == requestID else { return }
            self.replys = replys
            self.replysCollectionView.reloadData()
        }

        WebRequest.requestLikeStatus(aid: aid) { [weak self] isLiked in
            guard let self, self.detailID == requestID, !self.changedLike else { return }
            self.likeButton.isOn = isLiked
        }

        WebRequest.requestCoinStatus(aid: aid) { [weak self] coins in
            guard let self, self.detailID == requestID, self.didSentCoins == 0 else { return }
            self.didSentCoins = coins
        }

        if isBangumi {
            favButton.isHidden = true
            recommandCollectionView.superview?.isHidden = true
            return
        }

        WebRequest.requestFavoriteStatus(aid: aid) { [weak self] isFavorited in
            guard let self, self.detailID == requestID, !self.changedFavorite else { return }
            self.favButton.isOn = isFavorited
        }
    }

    private func fetchAreaLimitBangumiData() async -> Bool {
        guard Settings.areaLimitUnlock else { return false }

        do {
            var info: ApiRequest.BangumiInfo?

            if seasonId > 0 {
                info = try await ApiRequest.requestBangumiInfo(seasonID: seasonId)
            } else if epid > 0 {
                info = try await ApiRequest.requestBangumiInfo(epid: epid)
            }
            guard let info, !Task.isCancelled else { return false }

            let season = try await WebRequest.requestBangumiSeasonView(seasonID: info.season_id)
            try Task.checkCancellation()
            isBangumi = true
            if let epi = season.episodes.first(where: { $0.ep_id == epid }) ?? season.episodes.first {
                aid = epi.aid
                cid = epi.cid
                epid = epi.ep_id
                seasonId = info.season_id
                pages = season.episodes.filter { $0.section_type == 0 }.map({ VideoPage(cid: $0.cid, page: $0.aid, epid: $0.ep_id, from: "", part: $0.index + " " + ($0.index_title ?? "")) })

                let userEpisodeInfo = try await WebRequest.requestUserEpisodeInfo(epid: epi.ep_id)
                try Task.checkCancellation()

                let data = VideoDetail(View: VideoDetail.Info(aid: aid, cid: cid, title: info.title, videos: nil, pic: epi.cover, desc: info.evaluate, owner: VideoOwner(mid: season.up_info.mid, name: season.up_info.uname, face: season.up_info.avatar), pages: nil, dynamic: nil, bvid: epi.bvid, duration: epi.durationSeconds, pubdate: epi.pubdate, ugc_season: nil, redirect_url: nil, stat: VideoDetail.Info.Stat(favorite: info.stat.favorites, coin: info.stat.coins, like: info.stat.likes, share: info.stat.share, danmaku: info.stat.danmakus, view: info.stat.views)), Related: [], Card: VideoDetail.Owner(following: userEpisodeInfo.related_up.first?.is_follow == 1, follower: season.up_info.follower))

                update(with: data)
                return true
            }

        } catch {
            return false
        }

        return false
    }

    private func update(with data: VideoDetail) {
        self.data = data
        playCountLabel.text = data.View.stat.view.numberString()
        danmakuLabel.text = data.View.stat.danmaku.numberString()
        followersLabel.text = (data.Card.follower ?? 0).numberString() + "粉丝"
        uploadTimeLabel.text = data.View.date
        bvidLabel.text = data.View.bvid
        coinButton.title = data.View.stat.coin.numberString()
        favButton.title = data.View.stat.favorite.numberString()
        likeButton.title = data.View.stat.like.numberString()

        durationLabel.text = data.View.durationString
        titleLabel.text = data.title
        upButton.title = data.ownerName
        followButton.isOn = data.Card.following

        // 更新播放按钮标题（结合本地最新进度与服务端进度）
        syncLocalWatchProgress()

        avatarImageView.kf.setImage(with: data.avatar(size: 240), options: [.processor(DownsamplingImageProcessor(size: CGSize(width: 80, height: 80))), .processor(RoundCornerImageProcessor(radius: .widthFraction(0.5))), .cacheSerializer(FormatIndicatedCacheSerializer.png)])

        coverImageView.kf.setImage(with: data.pic)
        backgroundImageView.kf.setImage(with: data.pic)
        recommandCollectionView.superview?.isHidden = data.Related.count == 0

        var notes = [String]()
        let status = data.View.dynamic ?? ""
        if status.count > 1, status != data.View.desc {
            notes.append(status)
        }
        notes.append(data.View.desc ?? "")
        noteView.label.text = notes.joined(separator: "\n")
        if !isBangumi {
            pages = data.View.pages ?? []
        }
        updatePageRanges()
        pageRangeCollectionView.reloadData()
        pageCollectionView.reloadData()
        if pages.count > 1 {
            pageView.isHidden = false
            let index = pages.firstIndex { $0.cid == cid } ?? 0
            pageCollectionView.scrollToItem(at: IndexPath(row: index, section: 0), at: .left, animated: false)
            if cid == 0 {
                cid = pages.first?.cid ?? 0
            }
        }
        loadingView.stopAnimating()
        loadingView.removeFromSuperview()
        effectContainerView.isHidden = false
        UIView.animate(withDuration: 0.25) {
            self.backgroundImageView.alpha = 1
        }

        allUgcEpisodes.removeAll()
        if let season = data.View.ugc_season {
            if season.sections.count > 1 {
                if let section = season.sections.first(where: { section in section.episodes.contains(where: { episode in episode.aid == data.View.aid }) }) {
                    allUgcEpisodes = section.episodes
                }
            } else {
                allUgcEpisodes = season.sections.first?.episodes ?? []
            }
            allUgcEpisodes.sort { $0.arc.ctime < $1.arc.ctime }
        }

        ugcCollectionView.reloadData()
        ugcLabel.text = "合集 \(data.View.ugc_season?.title ?? "")  \(data.View.ugc_season?.sections.first?.title ?? "")"
        ugcView.isHidden = allUgcEpisodes.count == 0
        if allUgcEpisodes.count > 0 {
            ugcCollectionView.scrollToItem(at: IndexPath(item: allUgcEpisodes.map { $0.aid }.firstIndex(of: aid) ?? 0, section: 0), at: .left, animated: false)
        }

        recommandCollectionView.reloadData()
        syncLocalWatchProgress()

        if !startsPlaybackImmediately, aid > 0, cid > 0 {
            prewarmTask?.cancel()
            let prewarmInfo = PlayInfo(aid: aid, cid: cid, epid: epid, seasonId: seasonId,
                                       subType: subType, lastPlayCid: lastPlayCid,
                                       playTimeInSecond: playTimeInSecond, title: data.title)
            let manager = detailWarmupManager
            prewarmTask = Task {
                await manager.preload(playInfo: prewarmInfo)
            }
        }
    }

    @IBAction func actionShowUpSpace(_ sender: Any) {
        guard canPresentAction else { return }
        let upSpaceVC = UpSpaceViewController()
        upSpaceVC.mid = data?.View.owner.mid
        present(upSpaceVC, animated: true)
    }

    @IBAction func actionFollow(_ sender: Any) {
        guard canPresentAction else { return }
        followButton.isOn.toggle()
        if let mid = data?.View.owner.mid {
            WebRequest.follow(mid: mid, follow: followButton.isOn)
        }
    }

    private func syncLocalWatchProgress() {
        guard isViewLoaded, cid > 0 else { return }
        guard Settings.continuePlay else {
            playButton?.title = "播放"
            return
        }
        let duration = data?.View.duration ?? 0
        if let resumeSec = LocalWatchProgressStore.shared.resolvedResumeSeconds(cid: cid,
                                                                                serverCid: lastPlayCid ?? 0,
                                                                                serverSeconds: playTimeInSecond ?? 0,
                                                                                duration: duration)
        {
            lastPlayCid = cid
            playTimeInSecond = resumeSec
            playButton?.title = "继续播放"
        } else if LocalWatchProgressStore.shared.entry(forCid: cid)?.completed == true {
            lastPlayCid = nil
            playTimeInSecond = nil
            playButton?.title = "播放"
        } else {
            playButton?.title = "播放"
        }
    }

    @IBAction func actionPlay(_ sender: Any) {
        guard canPresentAction else { return }
        let resumeSec = LocalWatchProgressStore.shared.resolvedResumeSeconds(cid: cid,
                                                                             serverCid: lastPlayCid ?? 0,
                                                                             serverSeconds: playTimeInSecond ?? 0,
                                                                             duration: data?.View.duration ?? 0)
        let playInfo = PlayInfo(aid: aid, cid: cid, epid: epid, seasonId: seasonId, subType: subType,
                                lastPlayCid: resumeSec != nil ? cid : nil, playTimeInSecond: resumeSec, title: data?.title)
        let player = VideoPlayerViewController(playInfo: playInfo,
                                               initialPlayerInfo: initialPlayerInfo.take(),
                                               playContextCache: detailPlayContextCache,
                                               mediaWarmupManager: detailWarmupManager)
        player.data = data
        if pages.count > 0, let index = pages.firstIndex(where: { $0.cid == cid }) {
            let seq = pages.map({ PlayInfo(aid: isBangumi ? $0.page : aid, cid: $0.cid, epid: $0.epid, seasonId: seasonId, subType: subType, title: $0.part) })
            if seq.count > 0 {
                player.sequenceProvider = VideoSequenceProvider(seq: seq, currentIndex: index)
            }
        }
        if allUgcEpisodes.count > 0, let index = allUgcEpisodes.firstIndex(where: { $0.cid == cid }) {
            let seq = allUgcEpisodes.map({ PlayInfo(aid: $0.aid, cid: $0.cid, title: $0.title) })
            if seq.count > 0 {
                player.sequenceProvider = VideoSequenceProvider(seq: seq, currentIndex: index)
            }
        }
        present(player, animated: true, completion: nil)
    }

    private var canPresentAction: Bool {
        detailVisible && !isBeingDismissed && presentedViewController == nil && detailTask == nil
    }

    @IBAction func actionLike(_ sender: Any) {
        guard canPresentAction, !likeInFlight else { return }
        likeInFlight = true
        changedLike = true
        let oldTitle = likeButton.title
        let next = !likeButton.isOn
        likeButton.title? += (next ? 1 : -1)
        likeButton.isOn = next
        Task { [weak self, aid, detailID] in
            let success = await WebRequest.requestLike(aid: aid, like: next)
            guard let self, self.detailID == detailID else { return }
            self.likeInFlight = false
            if !success {
                self.likeButton.isOn = !next
                self.likeButton.title = oldTitle
            }
        }
    }

    @IBAction func actionCoin(_ sender: Any) {
        guard canPresentAction, !likeInFlight, didSentCoins < 2 else { return }
        let alert = UIAlertController(title: "投币个数", message: nil, preferredStyle: .actionSheet)
        WebRequest.requestTodayCoins { todayCoins in
            alert.message = "今日已投(\(todayCoins / 10)/5)个币"
        }
        let aid = aid
        alert.addAction(UIAlertAction(title: "1", style: .default) { [weak self] _ in
            guard let self else { return }
            self.coinButton.title? += 1
            self.changedLike = true
            if !self.likeButton.isOn {
                self.likeButton.title? += 1
                self.likeButton.isOn = true
            }
            self.didSentCoins += 1
            WebRequest.requestCoin(aid: aid, num: 1)
        })
        if didSentCoins == 0 {
            alert.addAction(UIAlertAction(title: "2", style: .default) { [weak self] _ in
                guard let self else { return }
                self.coinButton.title? += 2
                self.changedLike = true
                if !self.likeButton.isOn {
                    self.likeButton.title? += 1
                    self.likeButton.isOn = true
                }
                self.likeButton.isOn = true
                self.didSentCoins += 2
                WebRequest.requestCoin(aid: aid, num: 2)
            })
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        present(alert, animated: true)
    }

    @IBAction func actionFavorite(_ sender: Any) {
        guard canPresentAction, !loadingFavorites else { return }
        loadingFavorites = true
        Task { [weak self, aid, detailID] in
            let list = try? await WebRequest.requestFavVideosList()
            guard let self, self.detailID == detailID else { return }
            self.loadingFavorites = false
            guard let favList = list, self.canPresentAction else { return }
            if self.favButton.isOn {
                self.changedFavorite = true
                self.favButton.title? -= 1
                self.favButton.isOn = false
                WebRequest.removeFavorite(aid: aid, mid: favList.map { $0.id })
                return
            }
            let alert = UIAlertController(title: "收藏", message: nil, preferredStyle: .actionSheet)
            for fav in favList {
                alert.addAction(UIAlertAction(title: fav.title, style: .default) { [weak self] _ in
                    guard let self, self.detailID == detailID else { return }
                    self.changedFavorite = true
                    self.favButton.title? += 1
                    self.favButton.isOn = true
                    WebRequest.requestFavorite(aid: aid, mid: fav.id)
                })
            }
            alert.addAction(UIAlertAction(title: "取消", style: .cancel))
            self.present(alert, animated: true)
        }
    }

    @IBAction func actionDislike(_ sender: Any) {
        guard canPresentAction else { return }
        dislikeButton.isOn.toggle()
        ApiRequest.requestDislike(aid: aid, dislike: dislikeButton.isOn)
    }
}

extension VideoDetailViewController: UICollectionViewDelegate {
    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard canPresentAction else { return }
        switch collectionView {
        case pageRangeCollectionView:
            guard pageRanges.indices.contains(indexPath.item) else { return }
            let range = pageRanges[indexPath.item]
            guard pages.indices.contains(range.startIndex),
                  pageCollectionView.numberOfItems(inSection: 0) > range.startIndex else { return }
            pageCollectionView.scrollToItem(at: IndexPath(item: range.startIndex, section: 0), at: .left, animated: true)
        case pageCollectionView:
            guard pages.indices.contains(indexPath.item) else { return }
            let page = pages[indexPath.item]
            let resumeSec = LocalWatchProgressStore.shared.resolvedResumeSeconds(cid: page.cid,
                                                                                 serverCid: lastPlayCid ?? 0,
                                                                                 serverSeconds: playTimeInSecond ?? 0,
                                                                                 duration: 0)
            let playInfo = PlayInfo(aid: isBangumi ? page.page : aid, cid: page.cid, epid: page.epid,
                                    seasonId: seasonId, subType: subType, lastPlayCid: resumeSec != nil ? page.cid : nil,
                                    playTimeInSecond: resumeSec, title: page.part)
            let player = VideoPlayerViewController(playInfo: playInfo,
                                               initialPlayerInfo: initialPlayerInfo.take(),
                                               playContextCache: detailPlayContextCache,
                                               mediaWarmupManager: detailWarmupManager)
            player.data = isBangumi ? nil : data

            let seq = pages.map({ PlayInfo(aid: isBangumi ? $0.page : aid, cid: $0.cid, epid: $0.epid, seasonId: seasonId, subType: subType, title: $0.part) })
            if seq.count > 0 {
                player.sequenceProvider = VideoSequenceProvider(seq: seq, currentIndex: indexPath.item)
            }
            present(player, animated: true, completion: nil)
        case replysCollectionView:
            guard let replies = replys?.replies, replies.indices.contains(indexPath.item) else { return }
            let detail = ReplyDetailViewController(reply: replies[indexPath.item])
            present(detail, animated: true)
        case ugcCollectionView:
            guard allUgcEpisodes.indices.contains(indexPath.item) else { return }
            let video = allUgcEpisodes[indexPath.item]
            if Settings.showRelatedVideoInCurrentVC {
                showRelatedVideo(aid: video.aid, cid: video.cid)
            } else {
                let detailVC = VideoDetailViewController.create(aid: video.aid, cid: video.cid)
                detailVC.present(from: self)
            }
        case recommandCollectionView:
            if let related = data?.Related, related.indices.contains(indexPath.item) {
                let video = related[indexPath.item]
                if Settings.showRelatedVideoInCurrentVC {
                    showRelatedVideo(aid: video.aid, cid: video.cid)
                } else {
                    let detailVC = VideoDetailViewController.create(aid: video.aid, cid: video.cid)
                    detailVC.present(from: self)
                }
            }
        default:
            break
        }
    }
}

extension VideoDetailViewController: UICollectionViewDataSource {
    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        switch collectionView {
        case pageRangeCollectionView:
            return pageRanges.count
        case pageCollectionView:
            return pages.count
        case replysCollectionView:
            return replys?.replies?.count ?? 0
        case ugcCollectionView:
            return allUgcEpisodes.count
        case recommandCollectionView:
            return data?.Related.count ?? 0
        default:
            return 0
        }
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        switch collectionView {
        case pageRangeCollectionView:
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "BLTextOnlyCollectionViewCell", for: indexPath) as! BLTextOnlyCollectionViewCell
            cell.titleLabel.text = pageRanges.indices.contains(indexPath.item) ? pageRanges[indexPath.item].title : nil
            return cell
        case pageCollectionView:
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "BLTextOnlyCollectionViewCell", for: indexPath) as! BLTextOnlyCollectionViewCell
            cell.titleLabel.text = pages.indices.contains(indexPath.item) ? pages[indexPath.item].part : nil
            return cell
        case replysCollectionView:
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: String(describing: ReplyCell.self), for: indexPath) as! ReplyCell
            if let replies = replys?.replies, replies.indices.contains(indexPath.item) {
                cell.config(replay: replies[indexPath.item])
            }
            return cell
        case ugcCollectionView:
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: String(describing: RelatedVideoCell.self), for: indexPath) as! RelatedVideoCell
            if allUgcEpisodes.indices.contains(indexPath.item) {
                cell.update(data: allUgcEpisodes[indexPath.item])
            }
            return cell
        case recommandCollectionView:
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: String(describing: RelatedVideoCell.self), for: indexPath) as! RelatedVideoCell
            if let related = data?.Related, related.indices.contains(indexPath.item) {
                cell.update(data: related[indexPath.item])
            }
            return cell
        default:
            return UICollectionViewCell()
        }
    }
}

class BLCardView: TVCardView {
    override func didMoveToSuperview() {
        super.didMoveToSuperview()
        subviews.first?.subviews.first?.subviews.last?.subviews.first?.subviews.first?.layer.cornerRadius = 12
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        cardBackgroundColor = BLTheme.cardSurface
    }
}

extension VideoDetailViewController {
    func makePageCollectionViewLayout() -> UICollectionViewLayout {
        UICollectionViewCompositionalLayout {
            _, _ in
            let itemSize = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0),
                                                  heightDimension: .fractionalHeight(1.0))
            let item = NSCollectionLayoutItem(layoutSize: itemSize)
            let groupSize = NSCollectionLayoutSize(widthDimension: .absolute(300), heightDimension: .absolute(150))
            let group = NSCollectionLayoutGroup.horizontal(layoutSize: groupSize, subitems: [item])
            let section = NSCollectionLayoutSection(group: group)
            section.orthogonalScrollingBehavior = .continuous
            section.interGroupSpacing = 40
            return section
        }
    }

    func makePageRangeCollectionViewLayout() -> UICollectionViewLayout {
        UICollectionViewCompositionalLayout {
            _, _ in
            let itemSize = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0),
                                                  heightDimension: .fractionalHeight(1.0))
            let item = NSCollectionLayoutItem(layoutSize: itemSize)
            let groupSize = NSCollectionLayoutSize(widthDimension: .absolute(200), heightDimension: .fractionalHeight(1))
            let group = NSCollectionLayoutGroup.horizontal(layoutSize: groupSize, subitems: [item])
            let section = NSCollectionLayoutSection(group: group)
            section.orthogonalScrollingBehavior = .continuous
            section.interGroupSpacing = 40
            return section
        }
    }

    func makeRelatedVideoCollectionViewLayout() -> UICollectionViewLayout {
        UICollectionViewCompositionalLayout {
            _, _ in
            let itemSize = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0),
                                                  heightDimension: .estimated(200))
            let item = NSCollectionLayoutItem(layoutSize: itemSize)
            let groupSize = NSCollectionLayoutSize(widthDimension: .fractionalWidth(0.18), heightDimension: .estimated(200))
            let group = NSCollectionLayoutGroup.horizontal(layoutSize: groupSize, subitems: [item])
            let section = NSCollectionLayoutSection(group: group)
            section.contentInsets = .init(top: 40, leading: 0, bottom: 0, trailing: 0)
            section.orthogonalScrollingBehavior = .continuous
            section.interGroupSpacing = 40
            return section
        }
    }
}

class RelatedVideoCell: BLMotionCollectionViewCell {
    let titleLabel = MarqueeLabel()
    let imageView = UIImageView()
    override func setup() {
        super.setup()
        scaleFactor = 1.06
        contentView.addSubview(imageView)
        contentView.addSubview(titleLabel)
        imageView.snp.makeConstraints { make in
            make.top.left.right.equalToSuperview()
            make.width.equalTo(imageView.snp.height).multipliedBy(14.0 / 9)
        }
        imageView.layer.cornerRadius = 16
        imageView.layer.cornerCurve = .continuous
        imageView.backgroundColor = BLTheme.cardPlaceholder
        imageView.layer.borderWidth = 1
        imageView.layer.borderColor = BLTheme.hairlineBorder.cgColor
        imageView.clipsToBounds = true
        imageView.contentMode = .scaleAspectFill
        titleLabel.snp.makeConstraints { make in
            make.left.right.bottom.equalToSuperview()
            make.top.equalTo(imageView.snp.bottom).offset(6)
        }
        titleLabel.setContentHuggingPriority(.required, for: .vertical)
        titleLabel.textColor = BLTheme.textPrimary
        titleLabel.font = UIFont.systemFont(ofSize: 28)
        titleLabel.fadeLength = 18
        stopScroll()
    }

    func update(data: any DisplayData) {
        titleLabel.text = data.title
        imageView.kf.setImage(with: data.pic, options: [.processor(DownsamplingImageProcessor(size: CGSize(width: 640, height: 360)))])
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        coordinator.addCoordinatedAnimations {
            self.imageView.layer.borderWidth = self.isFocused ? 3.5 : 1.0
            self.imageView.layer.borderColor = self.isFocused
                ? BLTheme.focusBorder.cgColor
                : BLTheme.hairlineBorder.cgColor
            self.layer.shadowColor = self.isFocused ? BLTheme.focusGlowColor.cgColor : UIColor.black.cgColor
            self.layer.shadowOpacity = self.isFocused ? BLTheme.focusShadowOpacity : 0
            self.layer.shadowRadius = self.isFocused ? 22.0 : 0
            self.titleLabel.textColor = BLTheme.textPrimary
        }
        if isFocused {
            startScroll()
        } else {
            stopScroll()
        }
    }

    private func startScroll() {
        titleLabel.holdScrolling = false
        titleLabel.restartLabel()
    }

    private func stopScroll() {
        titleLabel.shutdownLabel()
        titleLabel.holdScrolling = true
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        imageView.kf.cancelDownloadTask()
        imageView.image = nil
        titleLabel.text = nil
        stopScroll()
    }
}

class DetailLabel: UILabel {
    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        coordinator.addCoordinatedAnimations {
            if self.isFocused {
                self.backgroundColor = BLTheme.accentPink.withAlphaComponent(0.28)
                self.layer.cornerRadius = 10
                self.clipsToBounds = true
            } else {
                self.backgroundColor = .clear
            }
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        isUserInteractionEnabled = true
    }

    override var canBecomeFocused: Bool {
        return true
    }

    override func drawText(in rect: CGRect) {
        let insets = UIEdgeInsets(top: 0, left: 5, bottom: 0, right: 5)
        super.drawText(in: rect.inset(by: insets))
    }
}

class NoteDetailView: UIControl {
    let label = UILabel()
    var onPrimaryAction: ((NoteDetailView) -> Void)?
    private let backgroundView = BLTheme.makeGlassView(cornerRadius: 20)
    init() {
        super.init(frame: .zero)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    func setup() {
        addSubview(backgroundView)
        backgroundView.isUserInteractionEnabled = false
        backgroundView.contentView.backgroundColor = BLTheme.glassTintSubtle
        backgroundView.layer.borderWidth = 1
        backgroundView.layer.borderColor = BLTheme.glassRim.cgColor
        backgroundView.layer.cornerRadius = 20
        backgroundView.layer.cornerCurve = .continuous
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOffset = CGSize(width: 0, height: 10)
        layer.shadowOpacity = 0
        layer.shadowRadius = 18.0
        backgroundView.snp.makeConstraints { make in
            make.top.bottom.equalToSuperview()
            make.left.equalToSuperview().offset(-20)
            make.right.equalToSuperview().offset(20)
        }

        addSubview(label)
        label.numberOfLines = 0
        label.font = UIFont.systemFont(ofSize: 29)
        label.textColor = BLTheme.textSecondary
        label.snp.makeConstraints { make in
            make.leading.trailing.equalToSuperview()
            make.top.equalToSuperview().offset(14)
            make.bottom.lessThanOrEqualToSuperview().offset(-14)
        }
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        coordinator.addCoordinatedAnimations {
            self.backgroundView.contentView.backgroundColor = self.isFocused ? BLTheme.glassTintElevated : BLTheme.glassTintSubtle
            self.backgroundView.layer.borderWidth = self.isFocused ? 2.5 : 1.0
            self.backgroundView.layer.borderColor = self.isFocused
                ? BLTheme.focusBorder.cgColor
                : BLTheme.glassRim.cgColor
            self.layer.shadowColor = self.isFocused ? BLTheme.focusGlowColor.cgColor : UIColor.black.cgColor
            self.layer.shadowOpacity = self.isFocused ? BLTheme.focusShadowOpacity : 0
            self.label.textColor = self.isFocused ? BLTheme.textPrimary : BLTheme.textSecondary
        }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        super.pressesEnded(presses, with: event)
        if presses.first?.type == .select {
            sendActions(for: .primaryActionTriggered)
            onPrimaryAction?(self)
        }
    }
}

class ContentDetailViewController: UIViewController {
    private let titleLabel = UILabel()
    private let contentTextView = UITextView()

    static func createDesp(content: String) -> ContentDetailViewController {
        let vc = ContentDetailViewController()
        vc.titleLabel.text = "简介"
        vc.contentTextView.text = content
        return vc
    }

    static func createReply(content: String) -> ContentDetailViewController {
        let vc = ContentDetailViewController()
        vc.titleLabel.text = "评论"
        vc.contentTextView.text = content
        return vc
    }

    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        [contentTextView]
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = BLTheme.canvasBase
        BLTheme.installBackdrop(on: view)
        view.addSubview(titleLabel)
        view.addSubview(contentTextView)
        titleLabel.textColor = BLTheme.textPrimary
        titleLabel.font = UIFont.systemFont(ofSize: 60, weight: .semibold)
        titleLabel.snp.makeConstraints { make in
            make.top.equalToSuperview().offset(80)
            make.centerX.equalToSuperview()
        }
        contentTextView.textColor = BLTheme.textPrimary
        contentTextView.backgroundColor = .clear
        contentTextView.panGestureRecognizer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirect.rawValue)]
        contentTextView.isScrollEnabled = true
        contentTextView.isUserInteractionEnabled = true
        contentTextView.isSelectable = true
        contentTextView.snp.makeConstraints { make in
            make.top.equalTo(titleLabel.snp.bottom)
            make.centerX.equalToSuperview()
            make.leading.equalToSuperview().offset(60)
            make.trailing.equalToSuperview().inset(60)
            make.bottom.equalToSuperview().inset(80)
        }
    }
}
