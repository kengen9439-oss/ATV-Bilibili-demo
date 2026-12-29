//
//  HistoryViewController.swift
//  BilibiliLive
//
//  Created by whw on 2021/4/15.
//

import Alamofire
import SwiftyJSON
import UIKit

class HistoryViewController: UIViewController {
    let collectionVC = FeedCollectionViewController()
    private var requestID = UUID()
    override func viewDidLoad() {
        super.viewDidLoad()
        collectionVC.show(in: self)
        collectionVC.didSelect = {
            [weak self] in
            guard let self, self.presentedViewController == nil, let record = $0 as? HistoryData else { return }
            self.goDetail(with: record)
        }
    }

    func goDetail(with history: HistoryData) {
        let detailVC = VideoDetailViewController.create(aid: history.aid, cid: history.cid ?? 0)
        detailVC.present(from: self)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        reloadData()
    }
}

extension HistoryViewController: BLTabBarContentVCProtocol {
    func reloadData() {
        let current = UUID()
        requestID = current
        WebRequest.requestHistory { [weak self] result in
            guard let self, self.requestID == current else { return }
            if case let .success(datas) = result {
                self.collectionVC.displayDatas = datas
            }
            guard self.collectionVC.displayDatas.isEmpty else {
                self.collectionVC.collectionView?.backgroundView = nil
                return
            }
            let label = UILabel()
            label.textAlignment = .center
            label.textColor = BLTheme.textSecondary
            label.text = (try? result.get()) == nil ? "历史记录加载失败，请稍后重试" : "暂无历史记录"
            self.collectionVC.collectionView?.backgroundView = label
        }
    }
}
