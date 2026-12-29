//
//  BLMotionCollectionViewCell.swift
//  BilibiliLive
//
//  Created by yicheng on 2022/10/23.
//

import TVUIKit
import UIKit

class BLMotionCollectionViewCell: UICollectionViewCell {
    private var motionEffectV: UIInterpolatingMotionEffect!
    private var motionEffectH: UIInterpolatingMotionEffect!
    var scaleFactor: CGFloat = 1.1
    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    func setup() {
        motionEffectV = UIInterpolatingMotionEffect(keyPath: "center.y", type: .tiltAlongVerticalAxis)
        motionEffectV.maximumRelativeValue = 8
        motionEffectV.minimumRelativeValue = -8
        motionEffectH = UIInterpolatingMotionEffect(keyPath: "center.x", type: .tiltAlongHorizontalAxis)
        motionEffectH.maximumRelativeValue = 8
        motionEffectH.minimumRelativeValue = -8
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        guard !isFocused else { return }
        removeMotionEffect(motionEffectH)
        removeMotionEffect(motionEffectV)
        updateTransform()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if layer.shadowOpacity > 0 { updateShadowPath() }
    }

    private func updateShadowPath() {
        // Use the card or cover outline instead of rasterizing all labels and blur layers.
        let surface = contentView.subviews.first ?? contentView
        let rect = surface.convert(surface.bounds, to: self)
        guard !rect.isEmpty, layer.shadowPath?.boundingBoxOfPath != rect else { return }
        layer.shadowPath = UIBezierPath(roundedRect: rect, cornerRadius: surface.layer.cornerRadius).cgPath
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        if isFocused {
            coordinator.addCoordinatedAnimations {
                self.updateTransform()
                self.addMotionEffect(self.motionEffectH)
                self.addMotionEffect(self.motionEffectV)
            }
        } else {
            coordinator.addCoordinatedAnimations {
                self.updateTransform()
                self.removeMotionEffect(self.motionEffectH)
                self.removeMotionEffect(self.motionEffectV)
            }
        }
    }

    func updateTransform() {
        if isFocused {
            layer.zPosition = 10
            transform = CGAffineTransform(scaleX: scaleFactor, y: scaleFactor)
            updateShadowPath()
            layer.shadowColor = UIColor.black.cgColor
            layer.shadowOffset = CGSizeMake(0, 14)
            layer.shadowOpacity = 0.45
            layer.shadowRadius = 22.0
        } else {
            layer.zPosition = 0
            transform = CGAffineTransformIdentity
            layer.shadowOpacity = 0
            layer.shadowOffset = CGSizeMake(0, 0)
        }
    }
}
