//
//  VideoPlayerInfoTabsPlugin.swift
//  BilibiliLive
//
//  Created by OpenAI on 2026/4/5.
//

import AVKit
import Kingfisher
import UIKit

final class VideoPlayerInfoTabsPlugin: NSObject, CommonPlayerPlugin {
    private enum DiscoverySource {
        case uploader
        case related

        var tabTitle: String {
            switch self {
            case .uploader:
                return "博主视频"
            case .related:
                return "相关视频"
            }
        }

        var emptyText: String {
            switch self {
            case .uploader:
                return "当前没有可展示的博主视频"
            case .related:
                return "当前没有可展示的相关视频"
            }
        }
    }

    var onSelectDiscovery: ((PlayInfo) -> Void)?
    var onOpenUpSpace: ((Int) -> Void)?
    var onOpenDetail: (() -> Void)?

    private let currentPlayInfo: PlayInfo
    private let sequenceProvider: VideoSequenceProvider?
    private let commentsInfoViewController: VideoPlayerCommentsInfoViewController
    private let uploaderInfoViewController = UploaderTabViewController(title: DiscoverySource.uploader.tabTitle,
                                                                       emptyText: DiscoverySource.uploader.emptyText)
    private let relatedInfoViewController = VideoPlayerDiscoveryInfoViewController(title: DiscoverySource.related.tabTitle,
                                                                                   emptyText: DiscoverySource.related.emptyText)
    private let actionInfoViewController: VideoPlayerActionInfoViewController
    private let relatedCandidates: [PlayInfo]
    private let ownerMid: Int
    private var uploaderEntries = [PlayInfo]()
    private var uploaderLoadTask: Task<Void, Never>?
    private weak var playerVC: AVPlayerViewController?

    init(detail: VideoDetail?, currentPlayInfo: PlayInfo, sequenceProvider: VideoSequenceProvider?) {
        self.currentPlayInfo = currentPlayInfo
        self.sequenceProvider = sequenceProvider
        ownerMid = detail?.View.owner.mid ?? 0
        relatedCandidates = Self.makeRelatedEntries(detail: detail, currentPlayInfo: currentPlayInfo)
        commentsInfoViewController = VideoPlayerCommentsInfoViewController(aid: currentPlayInfo.aid)
        actionInfoViewController = VideoPlayerActionInfoViewController(detail: detail)
        super.init()

        actionInfoViewController.onOpenUpSpace = { [weak self] mid in
            self?.onOpenUpSpace?(mid)
        }
        actionInfoViewController.onOpenDetail = { [weak self] in
            self?.onOpenDetail?()
        }
        commentsInfoViewController.onOpenDetail = { [weak self] in
            self?.onOpenDetail?()
        }

        let onSelect: (PlayInfo) -> Void = { [weak self] playInfo in
            guard let self else { return }
            let currentSequenceKey = self.sequenceProvider.flatMap { provider in
                MainActor.assumeIsolated {
                    provider.current()?.sequenceKey
                }
            } ?? self.currentPlayInfo.sequenceKey
            guard currentSequenceKey != playInfo.sequenceKey else { return }
            self.onSelectDiscovery?(playInfo)
        }
        uploaderInfoViewController.content.onSelect = onSelect
        uploaderInfoViewController.onFirstAppear = { [weak self] in
            self?.loadUploaderEntriesIfNeeded()
        }
        relatedInfoViewController.onSelect = onSelect
        refreshDiscoveryTabs()
    }

    deinit {
        uploaderLoadTask?.cancel()
    }

    func playerDidLoad(playerVC: AVPlayerViewController) {
        self.playerVC = playerVC
        refreshCustomInfoViewControllers()
    }

    func playerDidDismiss(playerVC: AVPlayerViewController) {
        removeCustomInfoViewControllers()
        uploaderLoadTask?.cancel()
        uploaderLoadTask = nil
    }

    func playerWillCleanUp(playerVC: AVPlayerViewController) {
        uploaderInfoViewController.onFirstAppear = nil
        removeCustomInfoViewControllers()
        uploaderLoadTask?.cancel()
        uploaderLoadTask = nil
    }

    private func loadUploaderEntriesIfNeeded() {
        guard ownerMid > 0, uploaderLoadTask == nil else { return }
        uploaderLoadTask = Task { @MainActor [weak self, ownerMid] in
            do {
                let records = try await ApiRequest.requestUpSpaceVideo(mid: ownerMid, lastAid: nil, pageSize: 18)
                guard let self, !Task.isCancelled else { return }

                var seenAids = Set<Int>()
                let entries = records.compactMap { record -> PlayInfo? in
                    guard record.aid > 0,
                          record.aid != self.currentPlayInfo.aid,
                          seenAids.insert(record.aid).inserted
                    else {
                        return nil
                    }
                    return PlayInfo(aid: record.aid,
                                    title: record.title,
                                    ownerName: record.ownerName,
                                    coverURL: record.pic)
                }

                self.uploaderEntries = Array(entries.prefix(6))
                self.refreshDiscoveryTabs()
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.uploaderEntries = []
                self.refreshDiscoveryTabs()
            }
        }
    }

    private func refreshDiscoveryTabs() {
        uploaderInfoViewController.content.update(entries: uploaderEntries.prefix(6).map(makeViewEntry(from:)))
        relatedInfoViewController.update(entries: relatedCandidates.prefix(6).map(makeViewEntry(from:)))
    }

    private func makeViewEntry(from playInfo: PlayInfo) -> VideoPlayerDiscoveryInfoViewController.Entry {
        VideoPlayerDiscoveryInfoViewController.Entry(playInfo: playInfo,
                                                     displayData: VideoPlayerDiscoveryInfoViewController.DiscoveryDisplayData(title: playInfo.title ?? "",
                                                                                                                              ownerName: playInfo.ownerName ?? "",
                                                                                                                              pic: playInfo.coverURL))
    }

    private func refreshCustomInfoViewControllers() {
        guard let playerVC else { return }
        var controllers = playerVC.customInfoViewControllers.filter {
            $0 !== commentsInfoViewController &&
                $0 !== uploaderInfoViewController &&
                $0 !== relatedInfoViewController &&
                $0 !== actionInfoViewController
        }
        controllers.append(commentsInfoViewController)
        controllers.append(actionInfoViewController)
        controllers.append(uploaderInfoViewController)
        controllers.append(relatedInfoViewController)
        playerVC.customInfoViewControllers = controllers
    }

    private func removeCustomInfoViewControllers() {
        guard let playerVC else { return }
        playerVC.customInfoViewControllers.removeAll {
            $0 === commentsInfoViewController ||
                $0 === uploaderInfoViewController ||
                $0 === relatedInfoViewController ||
                $0 === actionInfoViewController
        }
    }

    private static func makeRelatedEntries(detail: VideoDetail?, currentPlayInfo: PlayInfo) -> [PlayInfo] {
        let related = detail?.Related ?? []
        var seenAids = Set<Int>()
        return related.compactMap { info -> PlayInfo? in
            guard info.aid > 0,
                  info.aid != currentPlayInfo.aid,
                  seenAids.insert(info.aid).inserted
            else {
                return nil
            }

            return PlayInfo(aid: info.aid,
                            cid: info.cid,
                            title: info.title,
                            ownerName: info.ownerName,
                            coverURL: info.pic)
        }
    }
}

// AVKit may load the tab's view before revealing it. Only fetch on actual appearance.
private final class UploaderTabViewController: UIViewController {
    let content: VideoPlayerDiscoveryInfoViewController
    var onFirstAppear: (() -> Void)?

    init(title: String, emptyText: String) {
        content = VideoPlayerDiscoveryInfoViewController(title: title, emptyText: emptyText)
        super.init(nibName: nil, bundle: nil)
        self.title = title
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        addChild(content)
        content.view.frame = view.bounds
        content.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(content.view)
        content.didMove(toParent: self)
        preferredContentSize = content.preferredContentSize
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        let callback = onFirstAppear
        onFirstAppear = nil
        callback?()
    }
}

private final class VideoPlayerCommentCardCell: BLMotionCollectionViewCell {
    private let blurView = UIVisualEffectView(effect: UIBlurEffect(style: .dark))
    private let focusedBackgroundView = UIView()
    private let avatarView = UIImageView()
    private let userLabel = UILabel()
    private let subReplyLabel = UILabel()
    private let messageLabel = UILabel()
    private var isMoreCard = false

    override func setup() {
        super.setup()
        scaleFactor = 1.05
        contentView.addSubview(blurView)
        blurView.translatesAutoresizingMaskIntoConstraints = false
        blurView.contentView.backgroundColor = BLTheme.glassTintHUD
        blurView.layer.cornerRadius = 18
        blurView.layer.cornerCurve = .continuous
        blurView.layer.borderWidth = 1
        blurView.layer.borderColor = UIColor(white: 1.0, alpha: 0.16).cgColor
        blurView.clipsToBounds = true

        focusedBackgroundView.isHidden = true
        blurView.contentView.addSubview(focusedBackgroundView)
        focusedBackgroundView.translatesAutoresizingMaskIntoConstraints = false

        avatarView.contentMode = .scaleAspectFill
        avatarView.clipsToBounds = true
        avatarView.layer.cornerRadius = 22
        blurView.contentView.addSubview(avatarView)
        avatarView.translatesAutoresizingMaskIntoConstraints = false

        userLabel.font = .systemFont(ofSize: 24, weight: .semibold)
        userLabel.numberOfLines = 1
        blurView.contentView.addSubview(userLabel)
        userLabel.translatesAutoresizingMaskIntoConstraints = false

        subReplyLabel.font = .systemFont(ofSize: 20, weight: .medium)
        subReplyLabel.numberOfLines = 1
        blurView.contentView.addSubview(subReplyLabel)
        subReplyLabel.translatesAutoresizingMaskIntoConstraints = false

        messageLabel.font = .systemFont(ofSize: 24, weight: .regular)
        messageLabel.numberOfLines = 4
        messageLabel.lineBreakMode = .byTruncatingTail
        blurView.contentView.addSubview(messageLabel)
        messageLabel.translatesAutoresizingMaskIntoConstraints = false

        NSLayoutConstraint.activate([
            blurView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            blurView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            blurView.topAnchor.constraint(equalTo: contentView.topAnchor),
            blurView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),

            focusedBackgroundView.leadingAnchor.constraint(equalTo: blurView.contentView.leadingAnchor),
            focusedBackgroundView.trailingAnchor.constraint(equalTo: blurView.contentView.trailingAnchor),
            focusedBackgroundView.topAnchor.constraint(equalTo: blurView.contentView.topAnchor),
            focusedBackgroundView.bottomAnchor.constraint(equalTo: blurView.contentView.bottomAnchor),

            avatarView.leadingAnchor.constraint(equalTo: blurView.contentView.leadingAnchor, constant: 20),
            avatarView.topAnchor.constraint(equalTo: blurView.contentView.topAnchor, constant: 18),
            avatarView.widthAnchor.constraint(equalToConstant: 44),
            avatarView.heightAnchor.constraint(equalToConstant: 44),

            userLabel.leadingAnchor.constraint(equalTo: avatarView.trailingAnchor, constant: 12),
            userLabel.centerYAnchor.constraint(equalTo: avatarView.centerYAnchor),
            userLabel.trailingAnchor.constraint(lessThanOrEqualTo: subReplyLabel.leadingAnchor, constant: -10),

            subReplyLabel.trailingAnchor.constraint(equalTo: blurView.contentView.trailingAnchor, constant: -20),
            subReplyLabel.centerYAnchor.constraint(equalTo: avatarView.centerYAnchor),

            messageLabel.leadingAnchor.constraint(equalTo: blurView.contentView.leadingAnchor, constant: 20),
            messageLabel.trailingAnchor.constraint(equalTo: blurView.contentView.trailingAnchor, constant: -20),
            messageLabel.topAnchor.constraint(equalTo: avatarView.bottomAnchor, constant: 14),
            messageLabel.bottomAnchor.constraint(lessThanOrEqualTo: blurView.contentView.bottomAnchor, constant: -18),
        ])
        subReplyLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        updateAppearance()
    }

    func configure(reply: Replys.Reply) {
        isMoreCard = false
        avatarView.isHidden = false
        userLabel.text = reply.member.uname
        let subCount = reply.replies?.count ?? 0
        subReplyLabel.text = subCount > 0 ? "\(subCount)条回复" : ""
        messageLabel.text = reply.content.message
        if let url = URL(string: reply.member.avatar) {
            avatarView.kf.setImage(with: url,
                                   options: [
                                       .processor(DownsamplingImageProcessor(size: CGSize(width: 80, height: 80))),
                                       .processor(RoundCornerImageProcessor(radius: .widthFraction(0.5))),
                                   ])
        } else {
            avatarView.image = UIImage(systemName: "person.crop.circle.fill")
        }
        updateAppearance()
    }

    func configureMoreCard() {
        isMoreCard = true
        avatarView.isHidden = false
        avatarView.image = UIImage(systemName: "text.bubble.fill")
        userLabel.text = "查看全部评论与简介"
        subReplyLabel.text = ""
        messageLabel.text = "打开完整视频详情页，查看全部评论、简介与分P"
        updateAppearance()
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        avatarView.image = nil
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        coordinator.addCoordinatedAnimations {
            self.updateAppearance()
        }
    }

    private func updateAppearance() {
        focusedBackgroundView.backgroundColor = BLTheme.focusSurface
        focusedBackgroundView.isHidden = !isFocused
        if isMoreCard {
            avatarView.tintColor = isFocused ? BLTheme.focusForeground : BLTheme.accentColor
        } else {
            avatarView.tintColor = isFocused ? BLTheme.focusForeground : UIColor(white: 1.0, alpha: 0.72)
        }
        userLabel.textColor = isFocused ? BLTheme.focusForeground : UIColor(hex: 0xF5F5F7)
        subReplyLabel.textColor = isFocused ? BLTheme.focusSecondaryForeground : BLTheme.accentColor
        messageLabel.textColor = isFocused ? BLTheme.focusForeground : UIColor(white: 1.0, alpha: 0.78)
        blurView.layer.borderWidth = isFocused ? 2.0 : 1.0
        blurView.layer.borderColor = isFocused ? BLTheme.focusBorder.cgColor : UIColor(white: 1.0, alpha: 0.16).cgColor
        layer.shadowColor = isFocused ? BLTheme.focusGlowColor.cgColor : UIColor.black.cgColor
        layer.shadowOpacity = isFocused ? BLTheme.focusShadowOpacity : 0
    }
}

final class VideoPlayerCommentsInfoViewController: UIViewController {
    private enum Layout {
        static let cardWidth: CGFloat = 460
        static let cardHeight: CGFloat = 232
        static let sectionInsets = NSDirectionalEdgeInsets(top: 24, leading: 32, bottom: 24, trailing: 32)
        static let interGroupSpacing: CGFloat = 24
        static let preferredHeight: CGFloat = 320
    }

    var onOpenDetail: (() -> Void)?

    private let aid: Int
    private var replies = [Replys.Reply]()
    private var hasRequestedReplies = false
    private var hasLoaded = false

    private lazy var collectionView: UICollectionView = {
        let layout = UICollectionViewCompositionalLayout { _, _ in
            let itemSize = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0),
                                                  heightDimension: .fractionalHeight(1.0))
            let item = NSCollectionLayoutItem(layoutSize: itemSize)
            let groupSize = NSCollectionLayoutSize(widthDimension: .absolute(Layout.cardWidth),
                                                   heightDimension: .absolute(Layout.cardHeight))
            let group = NSCollectionLayoutGroup.horizontal(layoutSize: groupSize, subitems: [item])
            let section = NSCollectionLayoutSection(group: group)
            section.contentInsets = Layout.sectionInsets
            section.interGroupSpacing = Layout.interGroupSpacing
            section.orthogonalScrollingBehavior = .continuousGroupLeadingBoundary
            return section
        }

        let cv = UICollectionView(frame: .zero, collectionViewLayout: layout)
        cv.backgroundColor = .clear
        cv.delegate = self
        cv.dataSource = self
        cv.remembersLastFocusedIndexPath = true
        cv.alwaysBounceVertical = false
        cv.register(VideoPlayerCommentCardCell.self,
                    forCellWithReuseIdentifier: String(describing: VideoPlayerCommentCardCell.self))
        return cv
    }()

    private let statusLabel: UILabel = {
        let label = UILabel()
        label.font = .systemFont(ofSize: 28, weight: .medium)
        label.textColor = UIColor.white.withAlphaComponent(0.75)
        label.textAlignment = .center
        label.text = "正在加载评论..."
        return label
    }()

    init(aid: Int) {
        self.aid = aid
        super.init(nibName: nil, bundle: nil)
        title = "评论"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        preferredContentSize = CGSize(width: 0, height: Layout.preferredHeight)
        view.backgroundColor = .clear
        view.addSubview(collectionView)
        view.addSubview(statusLabel)
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collectionView.topAnchor.constraint(equalTo: view.topAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            statusLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            statusLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor),
        ])
        updateState()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        loadRepliesIfNeeded()
    }

    private func loadRepliesIfNeeded() {
        guard !hasRequestedReplies else { return }
        hasRequestedReplies = true
        guard aid > 0 else {
            hasLoaded = true
            updateState()
            return
        }
        hasLoaded = false
        updateState()
        WebRequest.requestReplys(aid: aid, onFailure: { [weak self] in
            guard let self else { return }
            self.hasRequestedReplies = false
            self.hasLoaded = true
            self.updateState()
            self.statusLabel.text = "评论加载失败"
        }) { [weak self] replys in
            DispatchQueue.main.async {
                guard let self else { return }
                self.hasLoaded = true
                let list = replys.replies ?? []
                self.replies = Array(list.prefix(15))
                self.updateState()
            }
        }
    }

    private func updateState() {
        guard isViewLoaded else { return }
        if !hasLoaded {
            statusLabel.text = "正在加载评论..."
            statusLabel.isHidden = false
            collectionView.isHidden = true
        } else if replies.isEmpty {
            statusLabel.text = "暂无热门评论"
            statusLabel.isHidden = false
            collectionView.isHidden = true
        } else {
            statusLabel.isHidden = true
            collectionView.isHidden = false
            collectionView.reloadData()
        }
    }

    private func activePresenter() -> UIViewController? {
        guard isViewLoaded, view.window != nil else { return nil }
        var presenter: UIViewController = self
        while let parent = presenter.parent, parent.viewIfLoaded?.window != nil {
            presenter = parent
        }
        while let presented = presenter.presentedViewController {
            presenter = presented
        }
        return presenter
    }
}

extension VideoPlayerCommentsInfoViewController: UICollectionViewDataSource, UICollectionViewDelegate {
    func numberOfSections(in collectionView: UICollectionView) -> Int {
        1
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        replies.isEmpty ? 0 : replies.count + 1
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: String(describing: VideoPlayerCommentCardCell.self),
                                                      for: indexPath) as! VideoPlayerCommentCardCell
        if indexPath.item < replies.count {
            cell.configure(reply: replies[indexPath.item])
        } else {
            cell.configureMoreCard()
        }
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        if indexPath.item < replies.count {
            let reply = replies[indexPath.item]
            let detail = ReplyDetailViewController(reply: reply)
            activePresenter()?.present(detail, animated: true)
        } else {
            onOpenDetail?()
        }
    }
}
