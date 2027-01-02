//
//  DanmakuAsyncLayer.swift
//  DanmakuKit
//
//  Created by Q YiZhong on 2020/8/16.
//

import UIKit

class Sentinel {
    private let lock = NSLock()
    private var value: Int32 = 0

    public func getValue() -> Int32 {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    public func increase() {
        lock.lock()
        defer { lock.unlock() }
        value &+= 1
    }
}

var pool: DanmakuQueuePool!

class DanmakuAsyncLayer: CALayer {
    public typealias DisplayTask = (_ context: CGContext, _ size: CGSize, _ isCancelled: () -> Bool) -> Void

    /// When true, draw asynchronously.
    public var displayAsync = true

    public var willDisplay: ((_ layer: DanmakuAsyncLayer) -> Void)?

    public var displaying: DisplayTask?

    /// Called on the main thread to capture a draw operation independent of cell reuse.
    public var makeDisplayTask: (() -> DisplayTask?)?

    public var didDisplay: ((_ layer: DanmakuAsyncLayer, _ finished: Bool) -> Void)?

    private let sentinel = Sentinel()

    override init() {
        super.init()
        #if os(tvOS)
        contentsScale = 1.0
        #else
        contentsScale = UIScreen.main.scale
        #endif
    }

    override init(layer: Any) {
        super.init(layer: layer)
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        #if os(tvOS)
        contentsScale = 1.0
        #endif
    }

    deinit {
        sentinel.increase()
    }

    public func cancelPendingDisplay() {
        sentinel.increase()
        contents = nil
    }

    override func setNeedsDisplay() {
        // 1. Cancel the last drawing
        sentinel.increase()
        // 2. call super
        super.setNeedsDisplay()
    }

    override func display() {
        guard Thread.isMainThread else {
            let value = sentinel.getValue()
            DispatchQueue.main.async { [weak self] in
                guard let self, self.sentinel.getValue() == value else { return }
                self.display(async: self.displayAsync)
            }
            return
        }
        display(async: displayAsync)
    }

    private func display(async: Bool) {
        sentinel.increase()
        willDisplay?(self)
        let drawBlock = makeDisplayTask == nil ? displaying : makeDisplayTask?()
        guard let drawBlock else {
            contents = nil
            didDisplay?(self, true)
            return
        }

        let size = bounds.size
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0,
              size.width <= 8192, size.height <= 512 else {
            didDisplay?(self, false)
            return
        }
        if async {
            let sentinel = self.sentinel
            let value = sentinel.getValue()
            let isCancelled = { () -> Bool in
                return value != sentinel.getValue()
            }
            let scale = contentsScale
            let opaque = isOpaque
            let backgroundColor = (opaque && self.backgroundColor != nil) ? self.backgroundColor : nil
            pool.queue.async { [weak self] in
                guard !isCancelled() else { return }
                let cgImage: CGImage? = autoreleasepool {
                    let format = UIGraphicsImageRendererFormat.preferred()
                    format.opaque = opaque
                    format.scale = scale
                    format.preferredRange = .standard
                    let render = UIGraphicsImageRenderer(size: size, format: format)
                    let image = render.image { rendererContext in
                        if opaque {
                            rendererContext.cgContext.saveGState()
                            if backgroundColor == nil || (backgroundColor?.alpha ?? 0) < 1 {
                                UIColor.white.setFill()
                                rendererContext.fill(CGRect(x: 0, y: 0, width: size.width * scale, height: size.height * scale))
                            }
                            if let backgroundColor = backgroundColor {
                                UIColor(cgColor: backgroundColor).setFill()
                                rendererContext.fill(CGRect(x: 0, y: 0, width: size.width * scale, height: size.height * scale))
                            }
                            rendererContext.cgContext.restoreGState()
                        }
                        drawBlock(rendererContext.cgContext, size, isCancelled)
                    }
                    guard !isCancelled() else { return nil }
                    return image.cgImage
                }
                guard let cgImage, !isCancelled() else { return }
                DispatchQueue.main.async { [weak self] in
                    guard let self, !isCancelled() else { return }
                    self.contents = cgImage
                    self.didDisplay?(self, true)
                }
            }

        } else {
            let cgImage: CGImage? = autoreleasepool {
                let format = UIGraphicsImageRendererFormat.preferred()
                format.opaque = isOpaque
                format.scale = contentsScale
                format.preferredRange = .standard
                let render = UIGraphicsImageRenderer(size: size, format: format)
                let image = render.image { rendererContext in
                    drawBlock(rendererContext.cgContext, size, { false })
                }
                return image.cgImage
            }
            contents = cgImage
            didDisplay?(self, true)
        }
    }
}
