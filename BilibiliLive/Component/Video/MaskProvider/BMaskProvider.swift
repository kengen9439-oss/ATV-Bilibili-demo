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

class BMaskProvider: PlaybackMaskProvider {
    let info: PlayerInfo.MaskInfo
    let videoSize: CGSize
    // All mutable state is owned by the main queue. Workers only receive snapshots.
    private static let svgLock = NSLock() // PocketSVG's parser cache is shared across players.
    private var rawData: Data?
    private var segmentRanges = [SegmentRange]()
    private var decodedSegments = [Int: [MaskFrame]]()
    private var decodingIndex: Int?
    private var targetSize: CGSize = .zero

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

    private var lastAppliedPath: CGPath?
    private var lastAppliedFrame: CGRect = .zero
    private var downloadTask: Task<Void, Never>?
    private var decodeTask: Task<Void, Never>?

    init(info: PlayerInfo.MaskInfo, videoSize: CGSize) {
        self.info = info
        self.videoSize = videoSize
    }

    deinit {
        downloadTask?.cancel()
        decodeTask?.cancel()
    }

    func cancel() {
        dispatchPrecondition(condition: .onQueue(.main))
        downloadTask?.cancel()
        downloadTask = nil
        decodeTask?.cancel()
        decodeTask = nil
        decodingIndex = nil
        rawData = nil
        segmentRanges.removeAll()
        decodedSegments.removeAll()
        clearPath()
    }

    private func clearPath() {
        if lastAppliedPath != nil {
            shapeLayer.path = nil
            lastAppliedPath = nil
        }
    }

    private func startDownloadIfNeeded() {
        guard downloadTask == nil, let url = info.mask_url?.addSchemeIfNeed() else { return }
        downloadTask = Task.detached(priority: .utility) { [weak self] in
            guard let result = await BMaskProvider.download(url: url) else { return }
            await MainActor.run { [weak self] in
                guard let self, !Task.isCancelled else { return }
                self.rawData = result.data
                self.segmentRanges = result.ranges
            }
        }
    }

    private static func download(url: URL) async -> (data: Data, ranges: [SegmentRange])? {
        let response = await AF.request(url).serializingData().response
        guard !Task.isCancelled, let status = response.response?.statusCode,
              (200...299).contains(status), let data = try? response.result.get(),
              data.count >= 16 else { return nil }

        let header = WebMaskInfoHeader.decode(data: data)
        let segmentCount = Int(header.segments)
        let headerTableEnd = 16 * (segmentCount + 1)
        guard segmentCount > 0, headerTableEnd <= data.count else { return nil }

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
        guard !segmentsData.isEmpty else { return nil }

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
        guard !ranges.isEmpty else { return nil }

        return (data, ranges)
    }

    func getMaskIfAvailable(for time: CMTime, frame: CGRect, onGet: @escaping (CALayer?) -> Void) {
        dispatchPrecondition(condition: .onQueue(.main))
        let milliseconds = (time.seconds + 0.1) * 1000
        guard milliseconds.isFinite, milliseconds >= 0, milliseconds <= Double(UInt32.max),
              !frame.isEmpty, videoSize.width > 0, videoSize.height > 0 else {
            clearPath()
            onGet(nil)
            return
        }
        startDownloadIfNeeded()
        if frame.size != targetSize {
            targetSize = frame.size
            decodeTask?.cancel()
            decodeTask = nil
            decodingIndex = nil
            decodedSegments.removeAll()
        }
        guard let path = getLatestMaskFrame(byMiliSeconds: UInt32(milliseconds)) else {
            clearPath()
            onGet(nil)
            return
        }
        if path !== lastAppliedPath || frame != lastAppliedFrame {
            lastAppliedPath = path
            lastAppliedFrame = frame
            shapeLayer.path = path
            shapeLayer.frame = frame
        }
        // A temporarily hidden or empty overlay may have detached this same path.
        onGet(shapeLayer)
    }

    private func getLatestMaskFrame(byMiliSeconds time: UInt32) -> CGPath? {
        guard !segmentRanges.isEmpty else { return nil }
        let activeIdx = findSegmentIndex(for: time)
        evictOutsideWindow(around: activeIdx)
        guard let frames = decodedSegments[activeIdx] else {
            enqueueDecode(segmentIndex: activeIdx)
            return nil
        }
        let next = activeIdx + 1
        if next < segmentRanges.count && decodedSegments[next] == nil {
            enqueueDecode(segmentIndex: next)
        }
        return findLatestFrame(in: frames, at: time)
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
            if frames[mid].time <= time {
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
        if let decodingIndex, decodingIndex < minKeep || decodingIndex > maxKeep {
            decodeTask?.cancel()
            decodeTask = nil
            self.decodingIndex = nil
        }
        let keysToRemove = decodedSegments.keys.filter { $0 < minKeep || $0 > maxKeep }
        for key in keysToRemove {
            decodedSegments.removeValue(forKey: key)
        }
    }

    private func enqueueDecode(segmentIndex: Int) {
        guard decodingIndex != segmentIndex, let data = rawData else { return }
        decodeTask?.cancel()
        decodingIndex = segmentIndex
        let range = segmentRanges[segmentIndex].byteRange
        let size = targetSize
        let aspectRatio = videoSize
        decodeTask = Task.detached(priority: .background) { [weak self] in
            let frames = await BMaskProvider.decodeSegment(data: data, byteRange: range,
                                                           targetSize: size, videoSize: aspectRatio)
            await MainActor.run { [weak self] in
                guard let self, !Task.isCancelled, self.decodingIndex == segmentIndex else { return }
                self.decodedSegments[segmentIndex] = frames
                self.decodingIndex = nil
                self.decodeTask = nil
            }
        }
    }

    private static func decodeSegment(data: Data, byteRange: Range<Int>, targetSize: CGSize,
                                      videoSize: CGSize) async -> [MaskFrame]
    {
        guard !Task.isCancelled else { return [] }
        let fittedVideoSize = CGSize.aspectFit(aspectRatio: videoSize, boundingSize: targetSize)
        let offsetX = (targetSize.width - fittedVideoSize.width) / 2.0
        let offsetY = (targetSize.height - fittedVideoSize.height) / 2.0
        var paddingPaths = [UIBezierPath]()
        if offsetX > 0 {
            paddingPaths.append(UIBezierPath(rect: CGRect(x: 0, y: 0, width: offsetX, height: targetSize.height)))
            paddingPaths.append(UIBezierPath(rect: CGRect(x: targetSize.width - offsetX, y: 0, width: offsetX, height: targetSize.height)))
        } else if offsetY > 0 {
            paddingPaths.append(UIBezierPath(rect: CGRect(x: 0, y: 0, width: targetSize.width, height: offsetY)))
            paddingPaths.append(UIBezierPath(rect: CGRect(x: 0, y: targetSize.height - offsetY, width: targetSize.width, height: offsetY)))
        }

        guard byteRange.lowerBound >= 0, byteRange.upperBound <= data.count else { return [] }
        let startIdx = data.index(data.startIndex, offsetBy: byteRange.lowerBound)
        let endIdx = data.index(data.startIndex, offsetBy: byteRange.upperBound)
        let compressed = Data(data[startIdx..<endIdx])
        guard let gunzipped = try? compressed.gunzipped() else { return [] }

        defer { svgLock.withLock { SVGBezierPath.resetCache() } }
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

            var framePath: CGPath?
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

                let mergedPath = UIBezierPath()
                svgLock.withLock {
                    for path in SVGBezierPath.paths(fromSVGString: decodedString) {
                        mergedPath.append(path)
                    }
                }

                let bounds = mergedPath.bounds
                guard !bounds.isEmpty, !bounds.isInfinite else { return }
                let coordTransform = CGAffineTransform(translationX: offsetX, y: offsetY)
                    .scaledBy(x: fittedVideoSize.width / bounds.width, y: fittedVideoSize.height / bounds.height)
                let finalTransform = coordTransform
                    .scaledBy(x: 1, y: -1)
                    .translatedBy(x: 0, y: -bounds.height - bounds.origin.y)
                mergedPath.apply(finalTransform)
                paddingPaths.forEach { mergedPath.append($0) }
                let reversedPath = mergedPath.reversing()
                framePath = reversedPath.cgPath.copy() ?? reversedPath.cgPath
            }
            // Empty or invalid frames explicitly end the preceding silhouette.
            segmentFrames.append(MaskFrame(time: time, path: framePath))

            frameCounter += 1
            if frameCounter % 15 == 0 {
                await Task.yield()
            }
        }

        segmentFrames.sort { $0.time < $1.time }
        return segmentFrames
    }

    private static func readBigEndianUInt32(from data: Data, at offset: Int) -> UInt32 {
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
        return min(max(info.fps, 1), 8)
    }
}

extension BMaskProvider {
    struct MaskFrame {
        let time: UInt32
        let path: CGPath?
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
