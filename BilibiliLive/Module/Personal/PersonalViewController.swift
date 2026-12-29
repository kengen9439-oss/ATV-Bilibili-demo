//
//  PersonalViewController.swift
//  BilibiliLive
//
//  Created by yicheng on 2022/8/20.
//

import Alamofire
import Kingfisher
import SnapKit
import SwiftyJSON
import UIKit

class PersonalViewController: UIViewController, BLTabBarContentVCProtocol {
    struct CellModel {
        let title: String
        var autoSelect: Bool? = true
        var contentVC: UIViewController? = nil
        var action: (() -> Void)? = nil
    }

    static func create() -> PersonalViewController {
        return PersonalViewController()
    }

    private let leftContainerView: UIView = {
        let view = UIView()
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    private let sidebarDividerView: UIView = {
        let view = UIView()
        view.backgroundColor = UIColor(white: 1.0, alpha: 0.08)
        return view
    }()

    private let profileBlurView = BLTheme.makeGlassView(cornerRadius: 18)

    private let contentView: UIView = {
        let view = UIView()
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    private let avatarImageView: UIImageView = {
        let imageView = UIImageView()
        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        imageView.layer.borderWidth = 2
        imageView.layer.borderColor = UIColor(white: 1.0, alpha: 0.2).cgColor
        imageView.backgroundColor = BLTheme.cardPlaceholder
        imageView.translatesAutoresizingMaskIntoConstraints = false
        return imageView
    }()

    private let usernameLabel: UILabel = {
        let label = UILabel()
        label.font = UIFont.systemFont(ofSize: 30, weight: .semibold)
        label.textColor = BLTheme.textPrimary
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }()

    private let leftCollectionView: UICollectionView = {
        let layout = UICollectionViewFlowLayout()
        layout.minimumLineSpacing = 8
        layout.minimumInteritemSpacing = 4
        layout.itemSize = CGSize(width: 344, height: 62)
        layout.sectionInset = UIEdgeInsets(top: 16, left: 8, bottom: 28, right: 8)
        let collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        collectionView.backgroundColor = .clear
        collectionView.clipsToBounds = false
        return collectionView
    }()

    weak var currentViewController: UIViewController?

    var cellModels = [CellModel]()
    override func viewDidLoad() {
        super.viewDidLoad()
        setupUI()
        setupData()
        leftCollectionView.reloadData()
        avatarImageView.layer.cornerRadius = 34
        leftCollectionView.register(BLSettingLineCollectionViewCell.self, forCellWithReuseIdentifier: "cell")
        let initialIndex = cellModels.firstIndex(where: { $0.contentVC != nil }) ?? 0
        let initialIndexPath = IndexPath(row: initialIndex, section: 0)
        leftCollectionView.selectItem(at: initialIndexPath, animated: false, scrollPosition: .top)
        collectionView(leftCollectionView, didSelectItemAt: initialIndexPath)
        NotificationCenter.default.addObserver(self,
                                               selector: #selector(handleAccountUpdate),
                                               name: AccountManager.didUpdateNotification,
                                               object: nil)
        NotificationCenter.default.addObserver(self,
                                               selector: #selector(handleTabBarPagesDidChange),
                                               name: .tabBarPagesDidChange,
                                               object: nil)
        updateAccountInfo()
        AccountManager.shared.refreshActiveAccountProfile()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    func setupData() {
        cellModels.removeAll()

        for page in Settings.personalPages {
            if let model = makeCellModel(for: page) {
                cellModels.append(model)
            }
        }

        // The customizer is presented by this child while it posts ordering changes.
        let settingsController = (currentViewController as? SettingsViewController) ?? SettingsViewController()
        let setting = CellModel(title: "设置", contentVC: settingsController)
        cellModels.append(setting)
        cellModels.append(CellModel(title: "账号切换", autoSelect: false, action: { [weak self] in
            let controller = AccountSwitcherViewController()
            controller.modalPresentationStyle = .overFullScreen
            self?.present(controller, animated: true)
        }))

        let logout = CellModel(title: "登出", autoSelect: false) {
            [weak self] in
            self?.actionLogout()
        }
        cellModels.append(logout)
    }

    private func makeCellModel(for page: TabBarPage) -> CellModel? {
        let vc = TabBarPageVCFactory.createVC(for: page)
        if page.requirePresentInPersonalPage {
            return CellModel(title: page.title, autoSelect: false) { [weak self] in
                self?.present(vc, animated: true)
            }
        }

        return CellModel(title: page.title, contentVC: vc)
    }

    func setViewController(vc: UIViewController) {
        guard vc !== currentViewController else { return }
        currentViewController?.willMove(toParent: nil)
        currentViewController?.view.removeFromSuperview()
        currentViewController?.removeFromParent()

        currentViewController = vc
        addChild(vc)
        contentView.addSubview(vc.view)
        vc.view.makeConstraintsToBindToSuperview()
        vc.didMove(toParent: self)
    }

    func reloadData() {
        (currentViewController as? BLTabBarContentVCProtocol)?.reloadData()
    }

    func actionLogout() {
        let alert = UIAlertController(title: "确定登出？", message: nil, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "确定", style: .default) {
            _ in
            WebRequest.logout {
                ApiRequest.logout { hasRemainingAccount in
                    if hasRemainingAccount {
                        AppDelegate.shared.resetTabBar()
                        AccountManager.shared.refreshActiveAccountProfile()
                    } else {
                        AppDelegate.shared.showLogin()
                    }
                }
            }
        })
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        present(alert, animated: true)
    }

    @objc private func handleAccountUpdate() {
        updateAccountInfo()
    }

    @objc private func handleTabBarPagesDidChange() {
        setupData()
        leftCollectionView.reloadData()
        let initialIndex = cellModels.firstIndex(where: { $0.contentVC != nil && $0.contentVC === currentViewController })
            ?? cellModels.firstIndex(where: { $0.contentVC != nil }) ?? 0
        let firstIndexPath = IndexPath(item: initialIndex, section: 0)
        leftCollectionView.selectItem(at: firstIndexPath, animated: false, scrollPosition: .top)
        collectionView(leftCollectionView, didSelectItemAt: firstIndexPath)
    }

    private func updateAccountInfo() {
        avatarImageView.kf.cancelDownloadTask()
        guard let account = AccountManager.shared.activeAccount else {
            usernameLabel.text = "未登录"
            avatarImageView.image = nil
            return
        }
        usernameLabel.text = account.profile.username
        if let url = URL(string: account.profile.avatar), !account.profile.avatar.isEmpty {
            avatarImageView.kf.setImage(with: url, options: [.processor(DownsamplingImageProcessor(size: CGSize(width: 68, height: 68)))])
        } else {
            avatarImageView.image = UIImage(systemName: "person.crop.circle.fill")
        }
    }

    private func setupUI() {
        view.backgroundColor = .clear
        leftContainerView.backgroundColor = .clear
        view.addSubview(leftContainerView)
        view.addSubview(sidebarDividerView)
        view.addSubview(contentView)

        leftContainerView.addSubview(profileBlurView)
        leftContainerView.addSubview(leftCollectionView)

        profileBlurView.contentView.addSubview(avatarImageView)
        profileBlurView.contentView.addSubview(usernameLabel)

        leftCollectionView.delegate = self
        leftCollectionView.dataSource = self

        leftContainerView.snp.makeConstraints { make in
            make.leading.equalToSuperview().offset(44)
            make.top.equalTo(view.safeAreaLayoutGuide.snp.top).offset(16)
            make.bottom.equalToSuperview()
            make.width.equalTo(360)
        }

        sidebarDividerView.snp.makeConstraints { make in
            make.leading.equalTo(leftContainerView.snp.trailing).offset(12)
            make.top.equalTo(view.safeAreaLayoutGuide.snp.top).offset(20)
            make.bottom.equalToSuperview().offset(-44)
            make.width.equalTo(1)
        }

        contentView.snp.makeConstraints { make in
            make.leading.equalTo(sidebarDividerView.snp.trailing).offset(16)
            make.top.equalTo(view.safeAreaLayoutGuide.snp.top)
            make.trailing.bottom.equalToSuperview()
        }

        profileBlurView.snp.makeConstraints { make in
            make.leading.trailing.equalToSuperview().inset(8)
            make.top.equalToSuperview()
            make.height.equalTo(100)
        }

        avatarImageView.snp.makeConstraints { make in
            make.leading.equalToSuperview().offset(16)
            make.centerY.equalToSuperview()
            make.width.height.equalTo(68)
        }

        usernameLabel.snp.makeConstraints { make in
            make.leading.equalTo(avatarImageView.snp.trailing).offset(16)
            make.trailing.equalToSuperview().offset(-16)
            make.centerY.equalTo(avatarImageView.snp.centerY)
        }

        leftCollectionView.snp.makeConstraints { make in
            make.leading.trailing.bottom.equalToSuperview()
            make.top.equalTo(profileBlurView.snp.bottom)
        }
    }
}

extension PersonalViewController: UICollectionViewDataSource {
    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "cell", for: indexPath) as! BLSettingLineCollectionViewCell
        guard cellModels.indices.contains(indexPath.item) else { return cell }
        cell.titleLabel.text = cellModels[indexPath.item].title
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        return cellModels.count
    }
}

extension PersonalViewController: UICollectionViewDelegate {
    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard cellModels.indices.contains(indexPath.item), presentedViewController == nil else { return }
        let model = cellModels[indexPath.item]
        if let vc = model.contentVC {
            setViewController(vc: vc)
        }
        model.action?()
    }

    func collectionView(_ collectionView: UICollectionView, didUpdateFocusIn context: UICollectionViewFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        if Settings.sideMenuAutoSelectChange == false {
            return
        }
        // 检查新的焦点是否是UICollectionViewCell
        guard let nextFocusedIndexPath = context.nextFocusedIndexPath,
              cellModels.indices.contains(nextFocusedIndexPath.item), presentedViewController == nil else {
            return
        }
        let model = cellModels[nextFocusedIndexPath.item]
        if model.autoSelect == false {
            // 不自动选中
            return
        }
        collectionView.selectItem(at: nextFocusedIndexPath, animated: true, scrollPosition: .centeredHorizontally)
        if let vc = model.contentVC {
            setViewController(vc: vc)
        }
        model.action?()
    }
}

class EmptyViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        let label = UILabel()
        label.text = "Nothing Here"
        view.addSubview(label)
        label.makeConstraintsBindToCenterOfSuperview()
    }
}
