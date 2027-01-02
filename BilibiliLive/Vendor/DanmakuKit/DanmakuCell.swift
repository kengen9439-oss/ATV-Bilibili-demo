//
//  DanmakuCell.swift
//  DanmakuKit
//
//  Created by Q YiZhong on 2020/8/16.
//

import UIKit

open class DanmakuCell: UIView {
    public var model: DanmakuCellModel?

    public internal(set) var animationTime: TimeInterval = 0

    var animationBeginTime: TimeInterval = 0
    var animationStartX: CGFloat = 0
    var animationEndX: CGFloat = 0
    var animationDuration: TimeInterval = 0
    var animationMediaBeginTime: CFTimeInterval = 0
    var animationDeadline: CFTimeInterval = 0
    var animationToken: UInt64 = 0

    override public class var layerClass: AnyClass {
        return DanmakuAsyncLayer.self
    }

    override public required init(frame: CGRect) {
        super.init(frame: frame)
        setupLayer()
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    open func willDisplay() {}

    open func displaying(_ context: CGContext, _ size: CGSize, _ isCancelled: Bool) {}

    open func didDisplay(_ finished: Bool) {}

    public var displayAsync = true {
        didSet {
            guard let layer = layer as? DanmakuAsyncLayer else { return }
            layer.displayAsync = displayAsync
        }
    }
}

extension DanmakuCell {
    var realFrame: CGRect {
        return layer.presentation()?.frame ?? frame
    }

    func estimatedCenterX(at now: CFTimeInterval) -> CGFloat {
        if animationMediaBeginTime > 0, animationDuration > 0 {
            let progress = min(max((now - animationMediaBeginTime) / animationDuration, 0), 1)
            return animationStartX + (animationEndX - animationStartX) * CGFloat(progress)
        }
        return layer.position.x.isFinite ? layer.position.x : frame.midX
    }

    func estimatedMaxX(at now: CFTimeInterval) -> CGFloat {
        return estimatedCenterX(at: now) + bounds.width / 2.0
    }

    func remainingAnimationTime(at now: CFTimeInterval) -> TimeInterval {
        if animationMediaBeginTime > 0, animationDuration > 0 {
            return max(0, (animationMediaBeginTime + animationDuration) - now)
        }
        return 0
    }

    func isAnimationExpired(at now: CFTimeInterval) -> Bool {
        return animationMediaBeginTime > 0 && animationDeadline > 0 && now > animationDeadline
    }

    func removeFromTrack() {
        animationToken &+= 1
        animationTime = 0
        animationBeginTime = 0
        animationStartX = 0
        animationEndX = 0
        animationDuration = 0
        animationMediaBeginTime = 0
        animationDeadline = 0
        layer.removeAllAnimations()
        (layer as? DanmakuAsyncLayer)?.cancelPendingDisplay()
        layer.contents = nil
        isHidden = true
        removeFromSuperview()
        model = nil
    }

    func setupLayer() {
        guard let layer = layer as? DanmakuAsyncLayer else { return }
        #if os(tvOS)
        contentScaleFactor = 1.0
        #endif

        layer.willDisplay = { [weak self] layer in
            guard let strongSelf = self else { return }
            strongSelf.willDisplay()
        }

        layer.displaying = { [weak self] context, size, isCancelled in
            guard let strongSelf = self else { return }
            strongSelf.displaying(context, size, isCancelled())
        }

        layer.didDisplay = { [weak self] layer, finished in
            guard let strongSelf = self else { return }
            strongSelf.didDisplay(finished)
        }
    }
}
