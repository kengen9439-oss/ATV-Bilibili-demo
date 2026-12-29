//
//  BLTabBarViewController.swift
//  BilibiliLive
//
//  Created by Etan Chen on 2021/4/5.
//

import UIKit

protocol BLTabBarContentVCProtocol {
    func reloadData()
}

class BLTabBarViewController: UITabBarController, UITabBarControllerDelegate {
    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        delegate = self
        view.backgroundColor = BLTheme.canvasBase
        BLTheme.installBackdrop(on: view)
        configureTabBarAppearance()
        Settings.bootstrapTabBarPlacementModelIfNeeded()
        NotificationCenter.default.addObserver(self, selector: #selector(handleTabBarPagesDidChange), name: .tabBarPagesDidChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(handleThemeAccentDidChange), name: .themeAccentDidChange, object: nil)
        reloadTabs(animated: false)
    }

    private func configureTabBarAppearance() {
        let appearance = UITabBarAppearance()
        appearance.configureWithTransparentBackground()
        appearance.backgroundEffect = UIBlurEffect(style: BLTheme.glassBlurStyle)
        appearance.backgroundColor = BLTheme.isLightMode
            ? UIColor(white: 1.0, alpha: 0.56)
            : UIColor(hex: 0x16161C, alpha: 0.22)
        appearance.shadowColor = .clear

        let normalAttrs: [NSAttributedString.Key: Any] = [
            .foregroundColor: BLTheme.textSecondary,
            .font: UIFont.systemFont(ofSize: 30, weight: .medium),
        ]
        let selectedAttrs: [NSAttributedString.Key: Any] = [
            .foregroundColor: BLTheme.accentColor,
            .font: UIFont.systemFont(ofSize: 30, weight: .bold),
        ]
        let focusedAttrs: [NSAttributedString.Key: Any] = [
            .foregroundColor: BLTheme.textOnLight,
            .font: UIFont.systemFont(ofSize: 30, weight: .bold),
        ]

        let itemAppearances = [
            appearance.stackedLayoutAppearance,
            appearance.inlineLayoutAppearance,
            appearance.compactInlineLayoutAppearance,
        ]
        for item in itemAppearances {
            item.normal.titleTextAttributes = normalAttrs
            item.normal.iconColor = BLTheme.textSecondary
            item.selected.titleTextAttributes = selectedAttrs
            item.selected.iconColor = BLTheme.accentColor
            item.focused.titleTextAttributes = focusedAttrs
            item.focused.iconColor = BLTheme.textOnLight
        }

        tabBar.standardAppearance = appearance
        tabBar.tintColor = BLTheme.accentColor
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        super.pressesEnded(presses, with: event)
        guard let buttonPress = presses.first?.type else { return }
        if buttonPress == .playPause {
            if let reloadVC = topMostViewController() as? BLTabBarContentVCProtocol {
                print("send reload to \(reloadVC)")
                reloadVC.reloadData()
            }
        }
    }

    @objc private func handleTabBarPagesDidChange() {
        reloadTabs(animated: false)
    }

    @objc private func handleThemeAccentDidChange() {
        view.backgroundColor = BLTheme.canvasBase
        configureTabBarAppearance()
    }

    func tabBarController(_ tabBarController: UITabBarController, didSelect viewController: UIViewController) {
        BLTheme.updateBackdropTint(nil, on: view)
    }

    private func reloadTabs(animated: Bool) {
        let previousPage = selectedViewController?.tabBarItem.accessibilityIdentifier
        let pages = Settings.tabBarPages
        let previous = viewControllers ?? []
        if previous.map({ $0.tabBarItem.accessibilityIdentifier }) == pages.map({ Optional($0.rawValue) }) { return }
        let controllers = pages.map { page in
            previous.first { $0.tabBarItem.accessibilityIdentifier == page.rawValue } ?? controller(for: page)
        }

        setViewControllers(controllers, animated: animated)

        if let previousPage, let index = controllers.firstIndex(where: { $0.tabBarItem.accessibilityIdentifier == previousPage }) {
            selectedIndex = index
        }
    }

    private func controller(for page: TabBarPage) -> UIViewController {
        return TabBarPageVCFactory.createVC(for: page)
    }
}
