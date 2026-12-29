//
//  AVInfoPanelCollectionViewThumbnailCell+Hook.swift
//  BilibiliLive
//
//  Created by yicheng on 2023/1/9.
//

import Foundation
import ObjectiveC
import UIKit

@MainActor
class AVInfoPanelCollectionViewThumbnailCellHook {
    @discardableResult
    static func start() -> Bool {
        UICollectionViewCell.startAVInfoPanelSwizzle()
    }
}

extension UICollectionViewCell {
    static let infoActionFocusedNotification = Notification.Name("AVInfoPanelActionFocused")
}

private extension UICollectionViewCell {
    private static var avInfoPanelActionTitleKey: UInt8 = 0
    private static let infoPanelClassNameMarker = "AVInfoPanel"
    private static var swizzledMethodKeys = Set<String>()

    static func startAVInfoPanelSwizzle() -> Bool {
        swizzAVInfoPanelCollectionViewThumbnailCell()
    }

    static func swizzAVInfoPanelCollectionViewThumbnailCell() -> Bool {
        let didUpdateFocusSelector = #selector(didUpdateFocus(in:with:))
        let swizzledDidUpdateFocusSelector = #selector(swizz_didUpdateFocus(in:with:))
        let setTitleSelector = NSSelectorFromString("setTitle:")
        let swizzledSetTitleSelector = #selector(swizz_setTitle(_:))
        var installedFocusHook = false

        for targetClass in avInfoPanelCellClasses() {
            if swizzleMethodIfNeeded(on: targetClass,
                                     originalSelector: didUpdateFocusSelector,
                                     swizzledSelector: swizzledDidUpdateFocusSelector)
            {
                installedFocusHook = true
            }
            _ = swizzleMethodIfNeeded(on: targetClass,
                                      originalSelector: setTitleSelector,
                                      swizzledSelector: swizzledSetTitleSelector)
        }
        return installedFocusHook
    }

    static func avInfoPanelCellClasses() -> [AnyClass] {
        let expectedClassCount = Int(objc_getClassList(nil, 0))
        guard expectedClassCount > 0 else { return [] }

        let classBuffer = UnsafeMutablePointer<AnyClass?>.allocate(capacity: expectedClassCount)
        defer { classBuffer.deallocate() }

        let autoreleasingClassBuffer = AutoreleasingUnsafeMutablePointer<AnyClass>(classBuffer)
        let actualClassCount = Int(objc_getClassList(autoreleasingClassBuffer, Int32(expectedClassCount)))

        // Additional classes may be registered between the two runtime calls.
        guard actualClassCount > 0 else { return [] }
        let matchedClasses = UnsafeBufferPointer(start: classBuffer, count: min(actualClassCount, expectedClassCount))
            .compactMap { $0 }
            .filter { targetClass in
                let className = String(cString: class_getName(targetClass))
                return className.contains(infoPanelClassNameMarker) &&
                    isSubclass(targetClass, of: UICollectionViewCell.self)
            }

        return matchedClasses
            .filter { candidateClass in
                !matchedClasses.contains { otherClass in
                    otherClass !== candidateClass && isSubclass(otherClass, of: candidateClass)
                }
            }
            .sorted { NSStringFromClass($0) < NSStringFromClass($1) }
    }

    static func isSubclass(_ targetClass: AnyClass, of parentClass: AnyClass) -> Bool {
        var currentClass: AnyClass? = targetClass
        while let candidateClass = currentClass {
            if candidateClass == parentClass {
                return true
            }
            currentClass = class_getSuperclass(candidateClass)
        }
        return false
    }

    static func swizzleMethodIfNeeded(on targetClass: AnyClass,
                                      originalSelector: Selector,
                                      swizzledSelector: Selector) -> Bool
    {
        let swizzleKey = "\(NSStringFromClass(targetClass))::\(NSStringFromSelector(originalSelector))"
        guard !swizzledMethodKeys.contains(swizzleKey) else { return false }
        guard let originalMethod = class_getInstanceMethod(targetClass, originalSelector),
              let baseSwizzledMethod = class_getInstanceMethod(UICollectionViewCell.self, swizzledSelector),
              let originalTypes = method_getTypeEncoding(originalMethod),
              let hookTypes = method_getTypeEncoding(baseSwizzledMethod),
              strcmp(originalTypes, hookTypes) == 0
        else { return false }

        // Never exchange an inherited hook on UICollectionViewCell itself.
        guard class_addMethod(targetClass, swizzledSelector,
                              method_getImplementation(baseSwizzledMethod), hookTypes),
              let targetSwizzledMethod = class_getInstanceMethod(targetClass, swizzledSelector) else { return false }

        let didAddOriginalMethod = class_addMethod(targetClass,
                                                   originalSelector,
                                                   method_getImplementation(targetSwizzledMethod),
                                                   method_getTypeEncoding(targetSwizzledMethod))

        if didAddOriginalMethod {
            class_replaceMethod(targetClass,
                                swizzledSelector,
                                method_getImplementation(originalMethod),
                                method_getTypeEncoding(originalMethod))
        } else {
            method_exchangeImplementations(originalMethod, targetSwizzledMethod)
        }

        swizzledMethodKeys.insert(swizzleKey)
        return true
    }

    @objc dynamic func swizz_setTitle(_ title: AnyObject?) {
        // 调用原实现 (已被交换)
        swizz_setTitle(title)
        avInfoPanelActionTitle = (title as? String).flatMap { $0.isEmpty ? nil : $0 }
        contentView.subviews.compactMap { $0 as? UILabel }.forEach { $0.textColor = .white }
    }

    @objc dynamic func swizz_didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        // 调用原实现
        swizz_didUpdateFocus(in: context, with: coordinator)

        let className = NSStringFromClass(type(of: self))
        guard className.contains("AVInfoPanel") else { return }

        // 强制白色文字 (视觉一致性)
        var firstTitle: String?
        applyWhiteText(to: self, firstTitle: &firstTitle)

        guard isFocused else { return }

        // 尝试多种方式提取标题
        let title = avInfoPanelActionTitle ??
            accessibilityLabel.flatMap { $0.isEmpty ? nil : $0 } ??
            firstTitle

        if let title = title {
            NotificationCenter.default.post(name: Self.infoActionFocusedNotification,
                                            object: nil,
                                            userInfo: ["title": title])
        }
    }

    private func applyWhiteText(to view: UIView, firstTitle: inout String?) {
        if let label = view as? UILabel {
            label.textColor = .white
            if firstTitle == nil, let text = label.text, !text.isEmpty {
                firstTitle = text
            }
        }
        for subview in view.subviews {
            applyWhiteText(to: subview, firstTitle: &firstTitle)
        }
    }

    var avInfoPanelActionTitle: String? {
        get {
            objc_getAssociatedObject(self, &Self.avInfoPanelActionTitleKey) as? String
        }
        set {
            objc_setAssociatedObject(self, &Self.avInfoPanelActionTitleKey, newValue, .OBJC_ASSOCIATION_COPY_NONATOMIC)
        }
    }
}
