//
//  UpSpaceViewController.swift
//  BilibiliLive
//
//  Created by yicheng on 2022/10/20.
//

import Foundation
import Kingfisher
import SnapKit
import UIKit

class UpSpaceViewController: StandardVideoCollectionViewController<ApiRequest.UpSpaceListData> {
    var mid: Int?

    private var lastAid: Int?
    private var sortByPlayCount = false
    private var committedSort = false
    private weak var visibleHeader: UpSpaceTitleSupplementaryView?
    private var info: WebRequest.UpSpaceInfo?
    private var relation: WebRequest.UpSpaceRelation?
    private let blockedMessageLabel = UILabel()

    override func setupCollectionView() {
        super.setupCollectionView()
        view.backgroundColor = BLTheme.canvasBase
        BLTheme.installBackdrop(on: view)
        setupBlockedMessageLabel()
        collectionVC.showHeader = true
        collectionVC.customHeaderConfig = FeedHeaderConfig(
            viewType: UpSpaceTitleSupplementaryView.self,
            estimatedHeight: 156
        ) { [weak self] headerView, indexPath in
            self?.visibleHeader = headerView
            headerView.nameLabel.text = self?.info?.name ?? "-"
            headerView.despLabel.text = self?.info?.sign ?? "-"
            let processor = DownsamplingImageProcessor(size: CGSize(width: 100, height: 100))
                |> RoundCornerImageProcessor(radius: .widthFraction(0.5))
            headerView.imageView.kf.cancelDownloadTask()
            headerView.imageView.kf.setImage(with: self?.info?.avatar(size: 240),
                                             options: [.processor(processor), .cacheSerializer(FormatIndicatedCacheSerializer.png)])
            headerView.mid = self?.mid
            headerView.followButton.isOn = self?.info?.is_followed ?? false
            headerView.blockButton.isOn = self?.relation?.is_blocked ?? false
            headerView.followButton.isHidden = self?.relation?.is_blocked ?? false
            headerView.onBlockTapped = { [weak self, weak headerView] isBlocked in
                headerView?.followButton.isHidden = isBlocked
                self?.reloadData()
            }
            headerView.sortButton.isOn = self?.sortByPlayCount ?? false
            headerView.onSortTapped = { [weak self] byPlayCount in
                self?.sortByPlayCount = byPlayCount
                self?.reloadData()
            }
        }
        collectionVC.pageSize = 20
    }

    private func setupBlockedMessageLabel() {
        view.addSubview(blockedMessageLabel)
        blockedMessageLabel.snp.makeConstraints { make in
            make.center.equalToSuperview()
            make.leading.greaterThanOrEqualToSuperview().offset(40)
            make.trailing.lessThanOrEqualToSuperview().offset(-40)
        }
        blockedMessageLabel.text = "无法查看空间内容，请将该用户移除黑名单"
        blockedMessageLabel.font = UIFont.systemFont(ofSize: 28, weight: .medium)
        blockedMessageLabel.textColor = UIColor(named: "titleColor") ?? .white
        blockedMessageLabel.textAlignment = .center
        blockedMessageLabel.numberOfLines = 0
        blockedMessageLabel.isHidden = true
    }

    private func updateBlockedState() {
        let isBlocked = relation?.is_blocked ?? false
        blockedMessageLabel.isHidden = !isBlocked
    }

    override func request(page: Int) async throws -> [ApiRequest.UpSpaceListData] {
        guard let mid, mid > 0 else { return [] }
        let sort = page == 1 ? sortByPlayCount : committedSort
        var completed = false
        defer {
            if page == 1, !completed, !Task.isCancelled {
                sortByPlayCount = committedSort
                visibleHeader?.sortButton.isOn = committedSort
            }
        }
        if page == 1 {
            async let infoTask = WebRequest.requestUpSpaceInfo(mid: mid)
            async let relationTask = WebRequest.requestUpSpaceRelation(mid: mid)
            let (newInfo, newRelation) = try await (infoTask, relationTask)
            try Task.checkCancellation()
            info = newInfo
            relation = newRelation
            updateBlockedState()
        }

        // If user is blocked, return empty array
        if relation?.is_blocked == true {
            committedSort = sort
            completed = true
            lastAid = nil
            return []
        }

        let res = try await ApiRequest.requestUpSpaceVideo(mid: mid, lastAid: page == 1 ? nil : lastAid,
                                                          order: sort ? "click" : "pubdate")
        try Task.checkCancellation()
        committedSort = sort
        completed = true
        lastAid = res.last?.aid
        return res
    }
}
