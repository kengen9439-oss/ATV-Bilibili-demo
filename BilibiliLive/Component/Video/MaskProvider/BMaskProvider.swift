//
//  BMaskProvider.swift
//  BilibiliLive
//
//  Created by yicheng on 2022/11/9.
//

import Alamofire
import AVFoundation
import Foundation
import Gzip
import PocketSVG
import UIKit

class BMaskProvider: MaskProvider {
    let info: PlayerInfo.MaskInfo
    let videoSize: CGSize
    private let maskFramesLock = NSLock()
    private var rawData: Data?
    private var segmentRanges = [SegmentRange]()
    private var decodedSegments = [Int: [MaskFrame]]()
    private var pendingDecodeIndices = [Int]()
    private var isDecodingSegment = false
    private var currentSegmentIndex = 0

    private var targetSize: CGSize = .zero
    private var fittedVideoSize: CGSize = .zero
    private var offsetX: CGFloat = 0
    private var offsetY: CGFloat = 0
    private var paddingPaths = [UIBezierPath]()

    private lazy var shapeLayer: CAShapeLayer = {
        let layer = CAShapeLayer()
        layer.fillColor = UIColor.white.cgColor
        layer.strokeColor = UIColor.white.cgColor
        layer.backgroundColor = UIColor.clear.cgColor
        layer.actions = [
            "path": NSNull(),
            "bounds": NSNull(),
            "position": NSNull(),
            "frame": NSNull(),
        ]
        return layer
    }()

    private var lastTime: TimeInterval = -1
    private var lastAppliedPath: CGPath?
    private var lastAppliedFrame: CGRect = .zero
    private var downloadTask: Task<Void, Never>?
    private var decodeTask: Task<Void, Never>?

    init(info: PlayerInfo.MaskInfo, videoSize: CGSize) {
        self.info = info
        self.videoSize = videoSize
        downloadTask = Task(priority: .utility) { [weak self] in
            guard let self else { return }
            try? await self.download()
        }
    }

    deinit {
        downloadTask?.cancel()
        decodeTask?.cancel()
    }

    private func download() async throws {
        guard let url = info.mask_url?.addSchemeIfNeed() else { return }
        let data = try await AF.request(url).serializingData().value
        guard !Task.isCancelled, data.count >= 16 else { return }

        let header = WebMaskInfoHeader.decode(data: data)
        let segmentCount = Int(header.segments)
        let headerTableEnd = 16 * (segmentCount + 1)
        guard segmentCount > 0, headerTableEnd <= data.count else { return }

        var segmentsData = [SegmentData]()
        segmentsData.reserveCapacity(segmentCount)
        for i in 0..<segmentCount {
            let entryOffset = 16 * (i + 1)
            let start = readBigEndianUInt32(from: data, at: entryOffset)
            let end = readBigEndianUInt32(from: data, at: entryOffset + 8)
            if start == 0 && end == 0 {
                let time = readBigEndianUInt32(from: data, at: entryOffset + 4)
                let offset = readBigEndianUInt32(from: data, at: entryOffset + 12)
                segmentsData.append(SegmentData(time: time, offset: offset))
            }
        }
        guard !segmentsData.isEmpty else { return }

        var ranges = [SegmentRange]()
        ranges.reserveCapacity(segmentsData.count)
        var payloadOffset = headerTableEnd
        for i in 0..<segmentsData.count {
            let seg = segmentsData[i]
            let nextOffset = (i < segmentsData.count - 1) ? Int(segmentsData[i + 1].offset) : data.count
            let segOffset = Int(seg.offset)
            guard nextOffset > segOffset else { continue }
            let length = nextOffset - segOffset
            guard payloadOffset >= 0, length > 0, payloadOffset + length <= data.count else { break }
            ranges.append(SegmentRange(time: seg.time, byteRange: payloadOffset..<(payloadOffset + length)))
            payloadOffset += length
        }
        guard !ranges.isEmpty else { return }

        let size = await UIScreen.main.bounds.size
        let fitted = CGSize.aspectFit(aspectRatio: videoSize, boundingSize: size)
        let x = (size.width - fitted.width) / 2.0
        let y = (size.height - fitted.height) / 2.0

        var paddings = [UIBezierPath]()
        if x > 0 {
            paddings.append(UIBezierPath(rect: CGRect(x: 0, y: 0, width: x, height: size.height)))
            paddings.append(UIBezierPath(rect: CGRect(x: size.width - x, y: 0, width: x, height: size.height)))
        } else if y > 0 {
            paddings.append(UIBezierPath(rect: CGRect(x: 0, y: 0, width: size.width, height: y)))
            paddings.append(UIBezierPath(rect: CGRect(x: 0, y: size.height - y, width: size.width, height: y)))
        }

        maskFramesLock.lock()
        rawData = data
        segmentRanges = ranges
        targetSize = size
        fittedVideoSize = fitted
        offsetX = x
        offsetY = y
        paddingPaths = paddings
        maskFramesLock.unlock()

        // 仅预解第 0 段，避免起播时一口气解压解析整条视频造成 CPU/内存尖峰
        enqueueDecode(segmentIndex: 0, prioritize: true)
    }

    func getMask(for time: CMTime, frame: CGRect, onGet: (CALayer) -> Void) {
        let adjustedTime = time.seconds + 0.1
        guard adjustedTime.isFinite, adjustedTime >= 0 else { return }
        guard adjustedTime != lastTime || frame != lastAppliedFrame else { return }
        lastTime = adjustedTime

        let path = getLatestMaskFrame(byMiliSeconds: UInt32(adjustedTime * 1000.0))
        guard let path else { return }
        if path !== lastAppliedPath || frame != lastAppliedFrame {
            lastAppliedPath = path
            lastAppliedFrame = frame
            shapeLayer.path = path
            shapeLayer.frame = frame
            onGet(shapeLayer)
        }
    }

    private func getLatestMaskFrame(byMiliSeconds time: UInt32) -> CGPath? {
        var toDecodePrimary: Int?
        var toDecodePrefetch: Int?
        var resultPath: CGPath?

        maskFramesLock.lock()
        guard !segmentRanges.isEmpty else {
            maskFramesLock.unlock()
            return nil
        }

        let activeIdx = findSegmentIndex(for: time)
        currentSegmentIndex = activeIdx
        evictOutsideWindow(around: activeIdx)

        if decodedSegments[activeIdx] == nil {
            toDecodePrimary = activeIdx
        }
        let nextIdx = activeIdx + 1
        if nextIdx < segmentRanges.count && decodedSegments[nextIdx] == nil {
            toDecodePrefetch = nextIdx
        }

        if let frames = decodedSegments[activeIdx], let path = findLatestFrame(in: frames, at: time) {
            resultPath = path
        } else if activeIdx > 0, let prevFrames = decodedSegments[activeIdx - 1] {
            resultPath = findLatestFrame(in: prevFrames, at: time)
        }
        maskFramesLock.unlock()

        if let toDecodePrimary {
            enqueueDecode(segmentIndex: toDecodePrimary, prioritize: true)
        }
        if let toDecodePrefetch {
            enqueueDecode(segmentIndex: toDecodePrefetch, prioritize: false)
        }
        return resultPath
    }

    private func findSegmentIndex(for target: UInt32) -> Int {
        var low = 0
        var high = segmentRanges.count
        while low < high {
            let mid = low + (high - low) / 2
            if segmentRanges[mid].time <= target {
                low = mid + 1
            } else {
                high = mid
            }
        }
        return max(0, low - 1)
    }

    private func findLatestFrame(in frames: [MaskFrame], at time: UInt32) -> CGPath? {
        guard !frames.isEmpty else { return nil }
        var low = 0
        var high = frames.count
        while low < high {
            let mid = low + (high - low) / 2
            if frames[mid].time < time {
                low = mid + 1
            } else {
                high = mid
            }
        }
        let idx = low - 1
        if idx >= 0 && time >= frames[idx].time && time - frames[idx].time < 1000 {
            return frames[idx].path
        }
        return nil
    }

    private func evictOutsideWindow(around center: Int) {
        let minKeep = center - 1
        let maxKeep = center + 1
        let keysToRemove = decodedSegments.keys.filter { $0 < minKeep || $0 > maxKeep }
        for key in keysToRemove {
            decodedSegments.removeValue(forKey: key)
        }
    }

    private func enqueueDecode(segmentIndex: Int, prioritize: Bool) {
        var shouldStart = false
        maskFramesLock.lock()
        guard segmentIndex >= 0,
              segmentIndex < segmentRanges.count,
              decodedSegments[segmentIndex] == nil
        else {
            maskFramesLock.unlock()
            return
        }
        if let existing = pendingDecodeIndices.firstIndex(of: segmentIndex) {
            if prioritize && existing != 0 {
                pendingDecodeIndices.remove(at: existing)
                pendingDecodeIndices.insert(segmentIndex, at: 0)
            }
        } else {
            if prioritize {
                pendingDecodeIndices.insert(segmentIndex, at: 0)
            } else {
                pendingDecodeIndices.append(segmentIndex)
            }
        }
        if !isDecodingSegment {
            isDecodingSegment = true
            shouldStart = true
        }
        maskFramesLock.unlock()

        if shouldStart {
            decodeTask = Task(priority: .background) { [weak self] in
                await self?.drainDecodeQueue()
            }
        }
    }

    private func drainDecodeQueue() async {
        while !Task.isCancelled {
            maskFramesLock.lock()
            guard !pendingDecodeIndices.isEmpty else {
                isDecodingSegment = false
                maskFramesLock.unlock()
                return
            }
            let nextIdx = pendingDecodeIndices.removeFirst()
            let activeIdx = currentSegmentIndex
            guard nextIdx >= 0,
                  nextIdx < segmentRanges.count,
                  decodedSegments[nextIdx] == nil,
                  let data = rawData
            else {
                maskFramesLock.unlock()
                continue
            }
            // 丢弃已经远离当前播放位置的过期请求
            if nextIdx < activeIdx - 1 || nextIdx > activeIdx + 1 {
                maskFramesLock.unlock()
                continue
            }
            let range = segmentRanges[nextIdx].byteRange
            let size = targetSize
            let fitted = fittedVideoSize
            let x = offsetX
            let y = offsetY
            let paddings = paddingPaths
            maskFramesLock.unlock()

            let frames = await decodeSegment(data: data,
                                             byteRange: range,
                                             targetSize: size,
                                             fittedVideoSize: fitted,
                                             offsetX: x,
                                             offsetY: y,
                                             paddingPaths: paddings)
            if Task.isCancelled { return }

            maskFramesLock.lock()
            if nextIdx >= currentSegmentIndex - 1 && nextIdx <= currentSegmentIndex + 1 {
                decodedSegments[nextIdx] = frames
            }
            evictOutsideWindow(around: currentSegmentIndex)
            maskFramesLock.unlock()
        }
    }

    private func decodeSegment(data: Data,
                               byteRange: Range<Int>,
                               targetSize: CGSize,
                               fittedVideoSize: CGSize,
                               offsetX: CGFloat,
                               offsetY: CGFloat,
                               paddingPaths: [UIBezierPath]) async -> [MaskFrame]
    {
        guard byteRange.lowerBound >= 0, byteRange.upperBound <= data.count else { return [] }
        let startIdx = data.index(data.startIndex, offsetBy: byteRange.lowerBound)
        let endIdx = data.index(data.startIndex, offsetBy: byteRange.upperBound)
        let compressed = Data(data[startIdx..<endIdx])
        guard let gunzipped = try? compressed.gunzipped() else { return [] }

        var segmentFrames = [MaskFrame]()
        var lastFrameTime: UInt32?
        var cursor = 0
        var frameCounter = 0

        while cursor + 12 <= gunzipped.count {
            if Task.isCancelled { return [] }
            let payloadLen = Int(readBigEndianUInt32(from: gunzipped, at: cursor))
            let time = readBigEndianUInt32(from: gunzipped, at: cursor + 8)
            let frameStart = cursor + 12
            let frameEnd = frameStart + payloadLen
            guard payloadLen >= 0, frameEnd <= gunzipped.count else { break }
            cursor = frameEnd

            if time == lastFrameTime {
                continue
            }
            lastFrameTime = time

            autoreleasepool {
                let sIdx = gunzipped.index(gunzipped.startIndex, offsetBy: frameStart)
                let eIdx = gunzipped.index(gunzipped.startIndex, offsetBy: frameEnd)
                guard let rawStr = String(data: gunzipped[sIdx..<eIdx], encoding: .utf8) else { return }
                var b64String = rawStr.replacingOccurrences(of: "\n", with: "")
                if let lastPart = b64String.components(separatedBy: ";base64,").last {
                    b64String = lastPart
                }
                guard let newb64Data = Data(base64Encoded: b64String),
                      let decodedString = String(data: newb64Data, encoding: .utf8)
                else { return }

                let paths = SVGBezierPath.paths(fromSVGString: decodedString)
                let mergedPath = paths.first ?? UIBezierPath(rect: CGRect(x: 0, y: 0, width: targetSize.width, height: targetSize.height))
                for path in paths.dropFirst() {
                    mergedPath.append(path)
                }

                let bounds = mergedPath.bounds
                guard bounds.width > 0, bounds.height > 0 else { return }
                let coordTransform = CGAffineTransform(translationX: offsetX, y: offsetY)
                    .scaledBy(x: fittedVideoSize.width / bounds.width, y: fittedVideoSize.height / bounds.height)
                let finalTransform = coordTransform
                    .scaledBy(x: 1, y: -1)
                    .translatedBy(x: 0, y: -bounds.height - bounds.origin.y)
                mergedPath.apply(finalTransform)
                paddingPaths.forEach { mergedPath.append($0) }
                let reversedPath = mergedPath.reversing()
                let cgPath = reversedPath.cgPath.copy() ?? reversedPath.cgPath
                segmentFrames.append(MaskFrame(time: time, path: cgPath))
            }

            frameCounter += 1
            if frameCounter % 15 == 0 {
                await Task.yield()
            }
        }

        SVGBezierPath.resetCache()
        segmentFrames.sort { $0.time < $1.time }
        return segmentFrames
    }

    private func readBigEndianUInt32(from data: Data, at offset: Int) -> UInt32 {
        let base = data.startIndex + offset
        let b0 = UInt32(data[base]) << 24
        let b1 = UInt32(data[base + 1]) << 16
        let b2 = UInt32(data[base + 2]) << 8
        let b3 = UInt32(data[base + 3])
        return b0 | b1 | b2 | b3
    }

    func needVideoOutput() -> Bool {
        return false
    }

    func setVideoOutout(ouput: AVPlayerItemVideoOutput) {}
    func preferFPS() -> Int {
        return min(max(info.fps, 1), 15)
    }
}

extension BMaskProvider {
    struct MaskFrame {
        let time: UInt32
        let path: CGPath
    }

    struct SegmentData {
        let time: UInt32
        let offset: UInt32
    }

    struct SegmentRange {
        let time: UInt32
        let byteRange: Range<Int>
    }

    struct WebMaskInfoHeader {
        var version: UInt32
        var checkcode: UInt8
        var segments: UInt32

        static func decode(data: Data) -> WebMaskInfoHeader {
            let base = data.startIndex
            let version = (UInt32(data[base + 4]) << 24)
                | (UInt32(data[base + 5]) << 16)
                | (UInt32(data[base + 6]) << 8)
                | UInt32(data[base + 7])
            let checkcode = data[base + 8]
            let segments = (UInt32(data[base + 12]) << 24)
                | (UInt32(data[base + 13]) << 16)
                | (UInt32(data[base + 14]) << 8)
                | UInt32(data[base + 15])
            return WebMaskInfoHeader(version: version, checkcode: checkcode, segments: segments)
        }
    }
}

extension CGSize {
    static func aspectFit(aspectRatio: CGSize, boundingSize: CGSize) -> CGSize {
        var boundingSize = boundingSize
        let mW = boundingSize.width / aspectRatio.width
        let mH = boundingSize.height / aspectRatio.height

        if mH < mW {
            boundingSize.width = boundingSize.height / aspectRatio.height * aspectRatio.width
        } else if mW < mH {
            boundingSize.height = boundingSize.width / aspectRatio.width * aspectRatio.height
        }

        return boundingSize
    }
}
