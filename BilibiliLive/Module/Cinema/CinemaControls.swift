//
//  CinemaControls.swift
//  BilibiliLive
//

import Kingfisher
import SnapKit
import UIKit

/// Capsule control used for category pills and hero actions.
final class CinemaPillControl: UIControl {
    var onSelect: (() -> Void)?

    override var isSelected: Bool {
        didSet { applyAppearance() }
    }

    override var canBecomeFocused: Bool { isEnabled }

    private let idleFill: UIColor
    private let capsuleView = UIView()
    private let titleLabel = UILabel()
    private let iconView = UIImageView()
    private var isPressing = false

    init(title: String?, symbol: String? = nil, accessibilityTitle: String? = nil, idleFill: UIColor = .clear) {
        self.idleFill = idleFill
        super.init(frame: .zero)

        addSubview(capsuleView)
        capsuleView.isUserInteractionEnabled = false
        capsuleView.layer.cornerCurve = .continuous
        capsuleView.snp.makeConstraints { make in
            make.edges.equalToSuperview()
        }

        let stack = UIStackView()
        stack.isUserInteractionEnabled = false
        stack.alignment = .center
        stack.spacing = 14
        addSubview(stack)
        if let symbol {
            iconView.image = UIImage(systemName: symbol,
                                     withConfiguration: UIImage.SymbolConfiguration(pointSize: 28, weight: .bold))
            iconView.contentMode = .center
            stack.addArrangedSubview(iconView)
        }
        if let title {
            titleLabel.text = title
            titleLabel.font = .systemFont(ofSize: 30, weight: .semibold)
            stack.addArrangedSubview(titleLabel)
            stack.snp.makeConstraints { make in
                make.centerY.equalToSuperview()
                make.leading.trailing.equalToSuperview().inset(34)
            }
        } else {
            stack.snp.makeConstraints { make in
                make.center.equalToSuperview()
            }
        }

        isAccessibilityElement = true
        accessibilityLabel = accessibilityTitle ?? title
        applyAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let radius = bounds.height / 2
        capsuleView.layer.cornerRadius = radius
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: radius).cgPath
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        if !isFocused { isPressing = false }
        coordinator.addCoordinatedAnimations {
            self.applyAppearance()
            self.applyTransform()
        }
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        super.pressesBegan(presses, with: event)
        if presses.contains(where: { $0.type == .select }) { setPressing(true) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        super.pressesEnded(presses, with: event)
        guard presses.contains(where: { $0.type == .select }) else { return }
        setPressing(false)
        onSelect?()
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        super.pressesCancelled(presses, with: event)
        setPressing(false)
    }

    private func setPressing(_ pressing: Bool) {
        isPressing = pressing
        UIView.animate(withDuration: 0.12, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
            self.applyTransform()
        }
    }

    private func applyTransform() {
        let scale: CGFloat = (isFocused ? 1.08 : 1.0) * (isPressing ? 0.96 : 1.0)
        transform = CGAffineTransform(scaleX: scale, y: scale)
    }

    private func applyAppearance() {
        let foreground: UIColor
        if isFocused {
            capsuleView.backgroundColor = .white
            foreground = CinemaStyle.textOnFocus
        } else if isSelected {
            capsuleView.backgroundColor = UIColor(white: 1.0, alpha: 0.24)
            foreground = CinemaStyle.textPrimary
        } else {
            capsuleView.backgroundColor = idleFill
            foreground = idleFill == .clear ? CinemaStyle.textSecondary : CinemaStyle.textPrimary
        }
        titleLabel.textColor = foreground
        iconView.tintColor = foreground
        layer.shadowColor = CinemaStyle.glow.cgColor
        layer.shadowOffset = CGSize(width: 0, height: 8)
        layer.shadowRadius = 20
        layer.shadowOpacity = isFocused ? 0.4 : 0
        accessibilityTraits = isSelected ? [.button, .selected] : .button
    }
}

/// Full-screen hero artwork melted into the page with layered gradients.
final class CinemaBackdropView: UIView {
    private let imageView = UIImageView()
    private let shadeView = UIView()
    private let leadingShade = CAGradientLayer()
    private let bottomShade = CAGradientLayer()
    private let topShade = CAGradientLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        clipsToBounds = true

        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        for child in [imageView, shadeView] {
            addSubview(child)
            child.snp.makeConstraints { make in
                make.edges.equalToSuperview()
            }
        }

        let base = CinemaStyle.base
        leadingShade.startPoint = CGPoint(x: 0, y: 0.5)
        leadingShade.endPoint = CGPoint(x: 1, y: 0.5)
        leadingShade.colors = [0.9, 0.72, 0.3, 0].map { base.withAlphaComponent($0).cgColor }
        leadingShade.locations = [0, 0.28, 0.55, 0.8]

        bottomShade.colors = [0, 0.35, 0.86, 1].map { base.withAlphaComponent($0).cgColor }
        bottomShade.locations = [0.3, 0.52, 0.74, 0.95]

        topShade.colors = [0.7, 0.3, 0].map { base.withAlphaComponent($0).cgColor }
        topShade.locations = [0, 0.14, 0.3]

        for shade in [leadingShade, bottomShade, topShade] {
            shadeView.layer.addSublayer(shade)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for shade in [leadingShade, bottomShade, topShade] {
            shade.frame = bounds
        }
        CATransaction.commit()
    }

    func show(_ url: URL?) {
        guard let url else {
            imageView.kf.cancelDownloadTask()
            imageView.kf.setImage(with: nil as URL?)
            return
        }
        // Keep the old frame until the new one is ready, but never leave it behind a failed load.
        imageView.kf.setImage(with: url, options: [
            .processor(DownsamplingImageProcessor(size: CGSize(width: 1920, height: 1080))),
            .keepCurrentImageWhileLoading,
            .onFailureImage(nil),
            .transition(.fade(0.4)),
            .forceTransition,
        ])
    }
}

/// Skeleton, empty and failure states shown below the category pills.
final class CinemaStatusView: UIView {
    enum State {
        case loading
        case empty(String)
        case failed(String)
    }

    let retryButton = CinemaPillControl(title: "重新加载", symbol: "arrow.clockwise", idleFill: UIColor(white: 1.0, alpha: 0.18))

    var showsRetry: Bool { !messageStack.isHidden }

    private let skeletonView = UIView()
    private let spinner = UIActivityIndicatorView(style: .large)
    private let messageStack = UIStackView()
    private let iconView = UIImageView()
    private let messageLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupSkeleton()
        setupMessage()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func apply(_ state: State) {
        switch state {
        case .loading:
            setLoading(true)
        case let .empty(message):
            setLoading(false)
            showMessage(message, symbol: "film")
        case let .failed(message):
            setLoading(false)
            showMessage(message, symbol: "wifi.exclamationmark")
        }
    }

    func stop() {
        spinner.stopAnimating()
        skeletonView.layer.removeAnimation(forKey: "pulse")
    }

    private func setLoading(_ loading: Bool) {
        skeletonView.isHidden = !loading
        messageStack.isHidden = loading
        guard loading else {
            stop()
            return
        }
        spinner.startAnimating()
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        let pulse = CABasicAnimation(keyPath: "opacity")
        pulse.fromValue = 1.0
        pulse.toValue = 0.5
        pulse.duration = 0.9
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        pulse.isRemovedOnCompletion = false
        pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        skeletonView.layer.add(pulse, forKey: "pulse")
    }

    private func showMessage(_ message: String, symbol: String) {
        iconView.image = UIImage(systemName: symbol)
        messageLabel.text = message
    }

    private func addBlock(x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat, radius: CGFloat) {
        let block = UIView(frame: CGRect(x: x, y: y, width: width, height: height))
        block.backgroundColor = UIColor(white: 1.0, alpha: 0.1)
        block.layer.cornerRadius = radius
        block.layer.cornerCurve = .continuous
        skeletonView.addSubview(block)
    }

    private func setupSkeleton() {
        addSubview(skeletonView)
        skeletonView.snp.makeConstraints { make in
            make.edges.equalToSuperview()
        }
        let margin = CinemaStyle.margin
        addBlock(x: margin, y: 130, width: 560, height: 84, radius: 16)
        addBlock(x: margin, y: 236, width: 400, height: 30, radius: 8)
        addBlock(x: margin, y: 282, width: 760, height: 26, radius: 8)
        addBlock(x: margin, y: 360, width: 240, height: CinemaStyle.actionHeight, radius: CinemaStyle.actionHeight / 2)
        for index in 0..<4 {
            addBlock(x: margin + 150 + CGFloat(index) * 438, y: 532, width: CinemaRankCell.posterWidth, height: 352, radius: 16)
        }

        addSubview(spinner)
        spinner.color = .white
        spinner.hidesWhenStopped = true
        spinner.snp.makeConstraints { make in
            make.centerX.equalToSuperview()
            make.top.equalToSuperview().offset(300)
        }
    }

    private func setupMessage() {
        messageStack.axis = .vertical
        messageStack.alignment = .center
        messageStack.spacing = 28
        addSubview(messageStack)
        messageStack.snp.makeConstraints { make in
            make.centerX.equalToSuperview()
            make.top.equalToSuperview().offset(190)
            make.width.lessThanOrEqualTo(1100)
        }

        iconView.tintColor = CinemaStyle.textTertiary
        iconView.contentMode = .scaleAspectFit
        iconView.snp.makeConstraints { make in
            make.width.height.equalTo(88)
        }
        messageLabel.font = .systemFont(ofSize: 32, weight: .medium)
        messageLabel.textColor = CinemaStyle.textSecondary
        messageLabel.textAlignment = .center
        messageLabel.numberOfLines = 0
        retryButton.snp.makeConstraints { make in
            make.height.equalTo(CinemaStyle.actionHeight)
        }

        messageStack.addArrangedSubview(iconView)
        messageStack.addArrangedSubview(messageLabel)
        messageStack.addArrangedSubview(retryButton)
        messageStack.isHidden = true
    }
}
