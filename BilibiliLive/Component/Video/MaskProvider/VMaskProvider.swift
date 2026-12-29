//
//  VMaskProvider.swift
//  BilibiliLive
//
//  Created by yicheng on 2022/11/12.
//

import AVFoundation
import UIKit
import Vision

class VMaskProvider: PlaybackMaskProvider {
    private let queue = DispatchQueue(label: "bodydetect", qos: .utility)
    private weak var videoOutput: AVPlayerItemVideoOutput?
    private var processing = false
    private var generation = 0
    lazy var context: CIContext = .init(options: [.useSoftwareRenderer: false,
                                                  .cacheIntermediates: false,
                                                  .name: "vn"])

    private let requestHandler = VNSequenceRequestHandler()
    private lazy var segmentationRequest: VNGeneratePersonSegmentationRequest = {
        let segmentation = VNGeneratePersonSegmentationRequest()
        segmentation.qualityLevel = .balanced
        segmentation.outputPixelFormat = kCVPixelFormatType_OneComponent8
        return segmentation
    }()

    private var videoSize: CGSize?
    private lazy var layer = CALayer()
    private lazy var maskLayer = CALayer()

    func getMaskIfAvailable(for time: CMTime, frame: CGRect, onGet: @escaping (CALayer?) -> Void) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard !processing else { return }
        guard let videoOutput, videoOutput.hasNewPixelBuffer(forItemTime: time),
              let pixelBuffer = videoOutput.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil)
        else {
            onGet(nil)
            return
        }

        if videoSize == nil || layer.frame != frame {
            layer.sublayers = nil
            layer.frame = frame
            let width = CGFloat(CVPixelBufferGetWidth(pixelBuffer))
            let height = CGFloat(CVPixelBufferGetHeight(pixelBuffer))

            let size = frame.size
            let videoSize = CGSize.aspectFit(aspectRatio: CGSize(width: width, height: height), boundingSize: size)
            self.videoSize = videoSize
            let x = (size.width - videoSize.width) / 2.0
            let y = (size.height - videoSize.height) / 2.0

            var paddingPaths = [UIBezierPath]()
            if x > 0 {
                paddingPaths.append(UIBezierPath(rect: CGRect(x: 0, y: 0, width: x, height: size.height)))
                paddingPaths.append(UIBezierPath(rect: CGRect(x: size.width - x, y: 0, width: x, height: size.height)))
            } else if y > 0 {
                paddingPaths.append(UIBezierPath(rect: CGRect(x: 0, y: 0, width: size.width, height: y)))
                paddingPaths.append(UIBezierPath(rect: CGRect(x: 0, y: size.height - y, width: size.width, height: y)))
            }
            maskLayer.frame = CGRect(origin: CGPoint(x: x, y: y), size: videoSize)
            layer.insertSublayer(maskLayer, at: 0)
            paddingPaths.map({
                let layer = CAShapeLayer()
                layer.fillColor = UIColor.white.cgColor
                layer.strokeColor = UIColor.white.cgColor
                layer.path = $0.cgPath
                layer.frame = frame
                return layer
            }).forEach { layer.insertSublayer($0, at: 0) }
        }

        guard let videoSize else { onGet(nil); return }
        processing = true
        let requestGeneration = generation
        let ciImage = CIImage(cvImageBuffer: pixelBuffer)
        queue.async { [weak self] in
            let image = self?.bodyDetect(buffer: ciImage, videoSize: videoSize)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == requestGeneration else { return }
                self.processing = false
                self.maskLayer.contents = image
                onGet(image == nil ? nil : self.layer)
            }
        }
    }

    func cancel() {
        dispatchPrecondition(condition: .onQueue(.main))
        generation &+= 1
        processing = false
        videoOutput = nil
        if videoSize != nil {
            maskLayer.contents = nil
            layer.sublayers = nil
            videoSize = nil
        }
    }

    func needVideoOutput() -> Bool {
        return true
    }

    func setVideoOutout(ouput: AVPlayerItemVideoOutput) {
        cancel()
        videoOutput = ouput
    }

    func preferFPS() -> Int {
        return 10
    }

    func bodyDetect(buffer: CIImage, videoSize: CGSize) -> CGImage? {
        do {
            try requestHandler.perform([segmentationRequest], on: buffer)
            guard let mask = segmentationRequest.results?.first else { return nil }
            var maskImage = CIImage(cvPixelBuffer: mask.pixelBuffer)
            maskImage = maskImage.applyingFilter("CIColorInvert").applyingFilter("CIMaskToAlpha")
            maskImage = maskImage.transformed(by: CGAffineTransform(scaleX: videoSize.width / maskImage.extent.width + 0.2, y: videoSize.height / maskImage.extent.height + 0.2))

            let xInset = (maskImage.extent.width - videoSize.width) / 2.0
            let yInset = (maskImage.extent.height - videoSize.height) / 2.0

            if let cgImage = context.createCGImage(maskImage, from: CGRect(origin: CGPoint(x: xInset, y: yInset), size: videoSize)) {
                return cgImage
            }
            return nil
        } catch {
            Logger.warn("Vision error: \(error.localizedDescription)")
            return nil
        }
    }
}
