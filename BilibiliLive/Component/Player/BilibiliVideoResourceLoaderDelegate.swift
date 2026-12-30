//
//  BilibiliVideoResourceLoaderDelegate.swift
//  MPEGDASHAVPlayerDemo
//
//  Created by yicheng on 2022/08/20.
//  Copyright © 2022 yicheng. All rights reserved.
//

import Alamofire
import AVFoundation
import Swifter
import SwiftyJSON
import UIKit

enum HDRPlaybackStrategy: Hashable, Sendable {
    case patchedHvc1
    case rawUpstreamCompat
}

private enum MP4InitPatcher {
    struct InspectionResult {
        let patchedData: Data?
        let originalFourCC: String?
        let patchedToHvc1: Bool
        let profileIdc: Int?
        let levelIdc: Int?
        let hasParameterSets: Bool
        let transferCharacteristics: Int?

        var summary: String {
            let fourCC = originalFourCC ?? "?"
            let patchTag = patchedToHvc1 ? "->hvc1" : ""
            let profile = profileIdc.map { "p\($0)" } ?? "p?"
            let level = levelIdc.map { "L\($0)" } ?? "L?"
            let ps = hasParameterSets ? "ps=ok" : "ps=missing"
            let transfer: String
            switch transferCharacteristics {
            case 16:
                transfer = "tr=PQ(16)"
            case 18:
                transfer = "tr=HLG(18)"
            case 1:
                transfer = "tr=BT709(1)"
            case let value?:
                transfer = "tr=\(value)"
            case nil:
                transfer = "tr=?"
            }
            return "\(fourCC)\(patchTag) \(profile).\(level) \(ps) \(transfer)"
        }
    }

    private struct BoxHeader {
        let type: String
        let payloadStart: Int
        let end: Int
        let start: Int
        let headerSize: Int
    }

    private static let supportedVideoFourCCs: Set<String> = ["hev1", "hvc1", "dvh1", "dvhe"]

    private static func readUInt16BE(in bytes: [UInt8], at offset: Int) -> UInt16? {
        guard offset >= 0, offset + 2 <= bytes.count else { return nil }
        return (UInt16(bytes[offset]) << 8) | UInt16(bytes[offset + 1])
    }

    private static func readUInt32BE(in bytes: [UInt8], at offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= bytes.count else { return nil }
        return (UInt32(bytes[offset]) << 24)
            | (UInt32(bytes[offset + 1]) << 16)
            | (UInt32(bytes[offset + 2]) << 8)
            | UInt32(bytes[offset + 3])
    }

    private static func readUInt64BE(in bytes: [UInt8], at offset: Int) -> UInt64? {
        guard offset >= 0, offset + 8 <= bytes.count else { return nil }
        var value: UInt64 = 0
        for idx in 0..<8 {
            value = (value << 8) | UInt64(bytes[offset + idx])
        }
        return value
    }

    private static func readFourCC(in bytes: [UInt8], at offset: Int) -> String? {
        guard offset >= 0, offset + 4 <= bytes.count else { return nil }
        return String(bytes: bytes[offset..<(offset + 4)], encoding: .ascii)
    }

    private static func iterateBoxes(in bytes: [UInt8], range: Range<Int>, body: (BoxHeader) -> Void) {
        var cursor = range.lowerBound
        while cursor + 8 <= range.upperBound {
            guard let rawSize = readUInt32BE(in: bytes, at: cursor),
                  let type = readFourCC(in: bytes, at: cursor + 4)
            else {
                break
            }
            let headerSize: Int
            let boxSize: Int
            if rawSize == 1 {
                guard cursor + 16 <= range.upperBound,
                      let extSize = readUInt64BE(in: bytes, at: cursor + 8),
                      extSize <= UInt64(Int.max)
                else {
                    break
                }
                headerSize = 16
                boxSize = Int(extSize)
            } else if rawSize == 0 {
                headerSize = 8
                boxSize = range.upperBound - cursor
            } else {
                headerSize = 8
                boxSize = Int(rawSize)
            }
            guard boxSize >= headerSize else { break }
            let boxEnd = cursor + boxSize
            guard boxEnd <= range.upperBound else { break }
            body(BoxHeader(type: type, payloadStart: cursor + headerSize, end: boxEnd, start: cursor, headerSize: headerSize))
            cursor = boxEnd
        }
    }

    private static func parseHvcC(in bytes: [UInt8], range: Range<Int>) -> (profileIdc: Int?, levelIdc: Int?, hasParameterSets: Bool) {
        let p = range.lowerBound
        guard range.upperBound - p >= 23 else {
            return (nil, nil, false)
        }
        let profileIdc = Int(bytes[p + 1] & 0x1F)
        let levelIdc = Int(bytes[p + 12])
        let numOfArrays = Int(bytes[p + 22])

        var cursor = p + 23
        var hasVPS = false
        var hasSPS = false
        var hasPPS = false
        for _ in 0..<numOfArrays {
            guard cursor + 3 <= range.upperBound,
                  let numNalus = readUInt16BE(in: bytes, at: cursor + 1)
            else {
                break
            }
            let nalType = bytes[cursor] & 0x3F
            cursor += 3
            var arrayValid = true
            for _ in 0..<Int(numNalus) {
                guard cursor + 2 <= range.upperBound,
                      let naluLen = readUInt16BE(in: bytes, at: cursor)
                else {
                    arrayValid = false
                    break
                }
                cursor += 2 + Int(naluLen)
                guard cursor <= range.upperBound else {
                    arrayValid = false
                    break
                }
            }
            guard arrayValid else { break }
            if numNalus > 0 {
                if nalType == 32 {
                    hasVPS = true
                } else if nalType == 33 {
                    hasSPS = true
                } else if nalType == 34 {
                    hasPPS = true
                }
            }
        }
        return (profileIdc, levelIdc, hasVPS && hasSPS && hasPPS)
    }

    static func inspectAndPatch(data: Data, allowPatchHev1ToHvc1: Bool) -> InspectionResult {
        let bytes = [UInt8](data)
        var originalFourCC: String?
        var fourCCOffset: Int?
        var profileIdc: Int?
        var levelIdc: Int?
        var hasParameterSets = false
        var transferCharacteristics: Int?

        iterateBoxes(in: bytes, range: 0..<bytes.count) { moov in
            guard moov.type == "moov" else { return }
            iterateBoxes(in: bytes, range: moov.payloadStart..<moov.end) { trak in
                guard trak.type == "trak", originalFourCC == nil else { return }
                iterateBoxes(in: bytes, range: trak.payloadStart..<trak.end) { mdia in
                    guard mdia.type == "mdia", originalFourCC == nil else { return }
                    iterateBoxes(in: bytes, range: mdia.payloadStart..<mdia.end) { minf in
                        guard minf.type == "minf", originalFourCC == nil else { return }
                        iterateBoxes(in: bytes, range: minf.payloadStart..<minf.end) { stbl in
                            guard stbl.type == "stbl", originalFourCC == nil else { return }
                            iterateBoxes(in: bytes, range: stbl.payloadStart..<stbl.end) { stsd in
                                guard stsd.type == "stsd", originalFourCC == nil else { return }
                                let entriesStart = stsd.payloadStart + 8
                                guard entriesStart <= stsd.end,
                                      let rawEntryCount = readUInt32BE(in: bytes, at: stsd.payloadStart + 4)
                                else {
                                    return
                                }
                                let maxEntries = Int(min(rawEntryCount, 8))
                                var seenEntries = 0
                                iterateBoxes(in: bytes, range: entriesStart..<stsd.end) { entry in
                                    guard seenEntries < maxEntries, originalFourCC == nil else { return }
                                    seenEntries += 1
                                    guard supportedVideoFourCCs.contains(entry.type) else { return }
                                    originalFourCC = entry.type
                                    fourCCOffset = entry.start + 4

                                    let childStart = entry.payloadStart + 78
                                    guard childStart <= entry.end else { return }
                                    iterateBoxes(in: bytes, range: childStart..<entry.end) { child in
                                        if child.type == "hvcC" {
                                            let parsed = parseHvcC(in: bytes, range: child.payloadStart..<child.end)
                                            profileIdc = parsed.profileIdc
                                            levelIdc = parsed.levelIdc
                                            hasParameterSets = parsed.hasParameterSets
                                        } else if child.type == "colr" {
                                            let p = child.payloadStart
                                            if child.end - p >= 10,
                                               readFourCC(in: bytes, at: p) == "nclx",
                                               let transfer = readUInt16BE(in: bytes, at: p + 6)
                                            {
                                                transferCharacteristics = Int(transfer)
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        if allowPatchHev1ToHvc1,
           originalFourCC == "hev1",
           hasParameterSets,
           let offset = fourCCOffset,
           offset + 4 <= data.count
        {
            var mutable = data
            let base = mutable.startIndex
            mutable.replaceSubrange((base + offset)..<(base + offset + 4), with: [0x68, 0x76, 0x63, 0x31])
            return InspectionResult(
                patchedData: mutable,
                originalFourCC: originalFourCC,
                patchedToHvc1: true,
                profileIdc: profileIdc,
                levelIdc: levelIdc,
                hasParameterSets: hasParameterSets,
                transferCharacteristics: transferCharacteristics
            )
        }

        return InspectionResult(
            patchedData: nil,
            originalFourCC: originalFourCC,
            patchedToHvc1: false,
            profileIdc: profileIdc,
            levelIdc: levelIdc,
            hasParameterSets: hasParameterSets,
            transferCharacteristics: transferCharacteristics
        )
    }
}

class BilibiliVideoResourceLoaderDelegate: NSObject, AVAssetResourceLoaderDelegate {
    enum URLs {
        static let customScheme = "atv"
        static let customPrefix = customScheme + "://list/"
        static let play = customPrefix + "play"
        static let customSubtitlePrefix = customScheme + "://subtitle/"
        static let customDashPrefix = customScheme + "://dash/"
    }

    struct PlaybackInfo {
        let info: VideoPlayURLInfo.DashInfo.DashMediaInfo
        let url: String
        let duration: Int
        let isVideo: Bool
        let isIFrameOnly: Bool

        init(info: VideoPlayURLInfo.DashInfo.DashMediaInfo,
             url: String,
             duration: Int,
             isVideo: Bool,
             isIFrameOnly: Bool = false)
        {
            self.info = info
            self.url = url
            self.duration = duration
            self.isVideo = isVideo
            self.isIFrameOnly = isIFrameOnly
        }
    }

    private struct VideoStreamSpec {
        let videoInfoIndex: Int
        let info: VideoPlayURLInfo.DashInfo.DashMediaInfo
        let url: String
        let isHDR10: Bool
        let isDolby: Bool
        var patchedToHvc1: Bool
        var detectedTransfer: Int?
    }

    private var audioPlaylist = ""
    private var videoPlaylist = ""
    private var backupVideoPlaylist = ""
    private var masterPlaylist = ""
    private var masterPlaylistTail = ""
    private var videoStreamSpecs = [VideoStreamSpec]()
    private var hdrStrategy: HDRPlaybackStrategy = .patchedHvc1

    private let badRequestErrorCode = 455

    private var playlists = [String]()
    private var subtitles = [String: String]()
    private let subtitleLock = NSLock()

    private func cachedSubtitle(for key: String) -> String? {
        subtitleLock.lock()
        defer { subtitleLock.unlock() }
        return subtitles[key]
    }

    private func cacheSubtitle(_ content: String, for key: String) {
        subtitleLock.lock()
        subtitles[key] = content
        subtitleLock.unlock()
    }
    private var videoInfo = [PlaybackInfo]()
    private var primaryAudioInfo: VideoPlayURLInfo.DashInfo.DashMediaInfo?
    private var iframeStreamInfo: VideoPlayURLInfo.DashInfo.DashMediaInfo?
    // Keep SIDX selection scoped to this playback session. A shared cache can
    // leak the CDN chosen for one player into another concurrent player (for
    // example, picture-in-picture) because preferredHost is not part of the
    // media-info cache key.
    private let segmentInfoCache = SidxDownloader(maxEntries: 16)
    var didEncounterForbiddenError: Bool { segmentInfoCache.forbidden.wasSeen }
    private var hasAudioInMasterListAdded = false
    private var audioRenditionIndex = 0
    private(set) var playInfo: VideoPlayURLInfo?
    private(set) var hasSubtitle = false
    private var hasPreferSubtitleAdded = false
    private var httpServer = HttpServer()
    private var httpServerStarted = false
    private var aid = 0
    private var epid: Int?
    private(set) var httpPort = 0
    private(set) var isHDR = false
    private(set) var primaryVideoCodecSummary = ""
    private(set) var primaryVideoWidth: Int = 0
    private(set) var primaryVideoHeight: Int = 0
    private(set) var primaryVideoFrameRate: Float = 0
    private(set) var primaryHDRTransfer: Int?
    private(set) var isDolbyVision = false
    /// 首选视频流的全部 CDN 候选，按 host 去重，供 CDNDiagnostics 实测
    private(set) var cdnCandidates = [String]()
    /// 首选视频流的声明带宽（bps），access log 的 indicatedBitrate 尚未就绪时作健康检测兜底
    private(set) var primaryVideoBandwidth = 0
    /// 最近一次生成媒体播放列表时实际选用的分片 host
    private var segmentHost: String?
    private(set) var currentSegmentHost: String? {
        get {
            diagLock.lock()
            defer { diagLock.unlock() }
            return segmentHost
        }
        set {
            diagLock.lock()
            segmentHost = newValue
            diagLock.unlock()
        }
    }
    /// 实际传输模式（内部执行模式，非用户设置）。默认 .direct 保持原行为。
    private(set) var transportMode: MediaTransportMode = .direct
    /// 播放器实际生效的传输模式：代理启动失败时播放列表已回退直连 URI，
    /// 此时按 .direct 处理，避免错误进入加速恢复流程。
    var effectiveTransportMode: MediaTransportMode {
        transportMode == .direct ? .direct : (proxyAvailable ? transportMode : .direct)
    }

    /// 本地代理是否可用（服务器启动成功且已注册媒体）。不可用时播放列表回退直连。
    private(set) var proxyAvailable = false
    /// 媒体代理注册表（线程安全，Swifter 同步 handler 与播放列表生成并发访问）。
    private let proxyRegistry = MediaProxyRegistry()
    private let diagLock = NSLock()
    private var _accelerationText = ""
    private let initLock = NSLock()
    private var initSegments = [String: Data]()
    private var _hdrInitDiagnostic = ""
    /// 播放中途检测到当前 host 吞吐撑不住时，外部（BVideoPlayPlugin）指定的优先 host，
    /// sidx 探测会把它排到候选队首，覆盖默认 URL 顺序
    private var preferredHost: String?
    deinit {
        cancelPendingIndexLoads()
        httpServer.stop()
    }

    /// 加速诊断文本（同步读取，供 DebugPlugin 展示；敏感签名已剔除）。
    var accelerationDebugInfo: String {
        diagLock.lock()
        defer { diagLock.unlock() }
        return _accelerationText
    }

    private func updateAccelerationText(_ text: String) {
        diagLock.lock()
        _accelerationText = text
        diagLock.unlock()
    }

    var hdrInitDiagnostic: String {
        initLock.lock()
        defer { initLock.unlock() }
        return _hdrInitDiagnostic
    }

    private func setHDRInitDiagnostic(_ text: String) {
        initLock.lock()
        _hdrInitDiagnostic = text
        initLock.unlock()
    }

    private func storeInitSegment(_ data: Data, forKey key: String) {
        initLock.lock()
        initSegments[key] = data
        initLock.unlock()
    }

    private func initSegment(forKey key: String) -> Data? {
        initLock.lock()
        defer { initLock.unlock() }
        return initSegments[key]
    }

    private func clearInitSegments() {
        initLock.lock()
        initSegments.removeAll()
        initLock.unlock()
    }

    private func ensureHttpServerStarted() -> Bool {
        if httpServerStarted && httpPort > 0 {
            return true
        }
        httpServer.listenAddressIPv4 = "127.0.0.1"
        do {
            try httpServer.start(0, forceIPv4: true)
            bindHttpServer()
            httpPort = (try? httpServer.port()) ?? 0
            httpServerStarted = httpPort > 0
            return httpServerStarted
        } catch {
            Logger.warn("local http server failed: \(error)")
            httpServerStarted = false
            return false
        }
    }

    var infoDebugText: String {
        let videoCodec = playInfo?.dash.video.map({ $0.codecs }).prefix(5).joined(separator: ",") ?? "nil"
        let audioCodec = playInfo?.dash.audio?.map({ $0.codecs }).prefix(5).joined(separator: ",") ?? "nil"
        return "video codecs: \(videoCodec), audio: \(audioCodec)"
    }

    // 黑名单：不支持的编码
    // 注：经过测试，avc1.640034 (H.264 High 5.2) 在现代设备上是支持的，已移除
    let videoCodecBlackList: [String] = []

    private func reset() {
        currentSegmentHost = nil
        playlists.removeAll()
        videoInfo.removeAll()
        videoStreamSpecs.removeAll()
        audioRenditionIndex = 0
        hasAudioInMasterListAdded = false
        hasPreferSubtitleAdded = false
        primaryAudioInfo = nil
        iframeStreamInfo = nil
        isHDR = false
        primaryVideoCodecSummary = ""
        primaryVideoWidth = 0
        primaryVideoHeight = 0
        primaryVideoFrameRate = 0
        primaryHDRTransfer = nil
        isDolbyVision = false
        proxyAvailable = false
        proxyRegistry.removeAll()
        clearInitSegments()
        setHDRInitDiagnostic("")
        updateAccelerationText("")
        masterPlaylistTail = ""
        masterPlaylist = """
        #EXTM3U
        #EXT-X-VERSION:6
        #EXT-X-INDEPENDENT-SEGMENTS


        """
    }

    /// DASH manifest 的 bandwidth 是平均码率，而 HLS 的 BANDWIDTH 要求的是分片峰值码率。
    /// 直接照搬会让 CoreMedia 每拉一个分片都判定 "Segment exceeds specified bandwidth for
    /// variant" (-12318) 并自行上调内部估计，ABR 从起播起就在用错误的依据决策。
    ///
    /// 实测 B 站分片的峰值约为平均的 1.5 倍：785kbps 的流被上调到 1.21Mbps，
    /// 3.17Mbps 的流被上调到 4.81Mbps。真实平均值仍通过 AVERAGE-BANDWIDTH 如实声明，
    /// 稳态选流靠它，所以这里的峰值宁可略高。
    private static func peakBandwidth(forAverage average: Int) -> Int {
        guard average > 0 else { return 1 }
        return average + min(average / 2, Int.max - average)
    }

    private static func normalizedHLSFrameRate(_ raw: String?) -> String {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return "30"
        }
        let parsed: Double?
        if trimmed.contains("/") {
            let parts = trimmed.split(separator: "/", omittingEmptySubsequences: true)
            if parts.count == 2,
               let num = Double(parts[0]),
               let den = Double(parts[1]),
               den > 0
            {
                parsed = num / den
            } else {
                parsed = nil
            }
        } else {
            parsed = Double(trimmed)
        }
        guard let fps = parsed, fps.isFinite, fps > 0 else {
            return "30"
        }
        let clamped = min(max(fps, 1.0), 60.0)
        if abs(clamped - clamped.rounded()) < 0.02 {
            return "\(Int(clamped.rounded()))"
        }
        return String(format: "%.3f", clamped)
    }

    private static func clampHEVCLevelIfNeeded(_ codecs: String, maxLevel: Int = 153) -> String {
        var parts = codecs.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        for idx in parts.indices {
            let token = parts[idx]
            if token.hasPrefix("L"), let level = Int(token.dropFirst()), level > maxLevel {
                parts[idx] = "L\(maxLevel)"
            }
        }
        return parts.joined(separator: ".")
    }

    private static func normalizedHLSVideoCodec(_ raw: String,
                                                isHDR10: Bool,
                                                hdrStrategy: HDRPlaybackStrategy,
                                                patchedToHvc1: Bool,
                                                detectedTransfer: Int?) -> (codecs: String, supplemental: String, videoRange: String)
    {
        let lower = raw.lowercased()
        if lower == "dvh1.08.07" || lower == "dvh1.08.03" || lower == "dvhe.08.07" || lower == "dvhe.08.03" {
            return ("hvc1.2.4.L153.b0", "\(raw)/db4h", "HLG")
        }
        if lower.hasPrefix("dvh1.08") || lower.hasPrefix("dvhe.08") {
            return ("hvc1.2.4.L153.b0", "\(raw)/db1p", "PQ")
        }
        if lower.hasPrefix("dvh1.05") || lower.hasPrefix("dvhe.05") {
            return (raw, "", "PQ")
        }
        if isHDR10 {
            if hdrStrategy == .rawUpstreamCompat {
                return (raw, "", "PQ")
            }
            let range = (detectedTransfer == 18) ? "HLG" : "PQ"
            if patchedToHvc1, lower.hasPrefix("hev1.") {
                let clamped = clampHEVCLevelIfNeeded(raw, maxLevel: 153)
                return ("hvc1." + clamped.dropFirst(5), "", range)
            }
            if lower.hasPrefix("hvc1.") {
                return (clampHEVCLevelIfNeeded(raw, maxLevel: 153), "", range)
            }
            return (raw, "", range)
        }
        if lower.hasPrefix("hev1.") || lower.hasPrefix("hvc1.") {
            return (clampHEVCLevelIfNeeded(raw, maxLevel: 153), "", "SDR")
        }
        return (raw, "", "SDR")
    }

    private func addVideoPlayBackInfo(info: VideoPlayURLInfo.DashInfo.DashMediaInfo, url: String, duration: Int) {
        let isDolby = info.id == MediaQualityEnum.quality_hdr_dolby.qn
        let isHDR10 = info.id == 125
        if isDolby || isHDR10 {
            self.isHDR = true
        }
        let index = videoInfo.count
        videoStreamSpecs.append(VideoStreamSpec(videoInfoIndex: index,
                                                info: info,
                                                url: url,
                                                isHDR10: isHDR10,
                                                isDolby: isDolby,
                                                patchedToHvc1: false,
                                                detectedTransfer: nil))
        videoInfo.append(PlaybackInfo(info: info, url: url, duration: duration, isVideo: true))
    }

    private func rebuildMasterPlaylist() {
        let subtitlePlaceHolder = hasSubtitle ? ",SUBTITLES=\"subs\"" : ""
        var playlist = """
        #EXTM3U
        #EXT-X-VERSION:6
        #EXT-X-INDEPENDENT-SEGMENTS


        """
        for spec in videoStreamSpecs {
            let info = spec.info
            let isHDR = spec.isDolby || spec.isHDR10
            let normalized = Self.normalizedHLSVideoCodec(info.codecs,
                                                          isHDR10: spec.isHDR10,
                                                          hdrStrategy: hdrStrategy,
                                                          patchedToHvc1: spec.patchedToHvc1,
                                                          detectedTransfer: spec.detectedTransfer)
            let codecs = normalized.codecs
            var supplementCodecs = normalized.supplemental
            let videoRange = normalized.videoRange
            var framerate = Self.normalizedHLSFrameRate(info.frame_rate)
            if spec.isHDR10 {
                if let value = Double(framerate), value > 30 {
                    framerate = "30"
                }
            }
            if isHDR && supplementCodecs.isEmpty && !info.codecs.lowercased().hasPrefix("hvc1") && !info.codecs.lowercased().hasPrefix("hev1") && !info.codecs.lowercased().hasPrefix("dvh1.05") && !info.codecs.lowercased().hasPrefix("dvhe.05") {
                Logger.warn("unknown hdr codecs: \(info.codecs)")
            }
            if !supplementCodecs.isEmpty {
                supplementCodecs = ",SUPPLEMENTAL-CODECS=\"\(supplementCodecs)\""
            }
            let streamIndexParam = playInfo?.dash.video.firstIndex(of: info).map { "&streamIndex=\($0)" } ?? ""
            let content = """
            #EXT-X-STREAM-INF:AUDIO="audio"\(subtitlePlaceHolder),CODECS="\(codecs)"\(supplementCodecs),RESOLUTION=\(info.width ?? 0)x\(info.height ?? 0),FRAME-RATE=\(framerate),BANDWIDTH=\(Self.peakBandwidth(forAverage: info.bandwidth)),AVERAGE-BANDWIDTH=\(info.bandwidth),VIDEO-RANGE=\(videoRange)
            \(URLs.customDashPrefix)\(spec.videoInfoIndex)?codec=\(info.codecs)&rate=\(info.frame_rate ?? framerate)&width=\(info.width ?? 0)&host=\(URL(string: spec.url)?.host ?? "none")&range=\(info.id)\(streamIndexParam)

            """
            playlist.append(content)
        }
        playlist.append(masterPlaylistTail)
        playlist.append("\n")
        masterPlaylist = playlist
    }

    /// Also available before AVAsset preparation completes (or times out).
    static func primaryStream(from info: VideoPlayURLInfo, maxQuality: Int?, streamIndex: Int?) -> VideoPlayURLInfo.DashInfo.DashMediaInfo? {
        var videos = info.dash.video
        let supported = videos.filter {
            StreamMenuFormatting.isDeviceSupportedVODStream(id: $0.id, width: $0.width, height: $0.height, codecs: $0.codecs)
        }
        if !supported.isEmpty {
            videos = supported
        }
        let preferAvc = Settings.preferAvc
        if preferAvc {
            let videosMap = Dictionary(grouping: videos, by: { $0.id })
            for (key, values) in videosMap {
                if values.contains(where: { !$0.isHevc }) {
                    videos.removeAll(where: { $0.id == key && $0.isHevc })
                }
            }
        }
        if let streamIndex, info.dash.video.indices.contains(streamIndex) {
            videos = [info.dash.video[streamIndex]]
        } else if let maxQuality {
            let matching = videos.filter { $0.id == maxQuality }.sorted { lhs, rhs in
                StreamMenuFormatting.isPreferredVODStream(
                    lhsId: lhs.id, lhsCodecs: lhs.codecs, lhsBandwidth: lhs.bandwidth,
                    rhsId: rhs.id, rhsCodecs: rhs.codecs, rhsBandwidth: rhs.bandwidth,
                    preferAvc: preferAvc
                )
            }
            if let best = matching.first {
                videos = [best]
            } else {
                videos = matching
            }
        } else {
            let qualityLimit = Settings.mediaQuality.qn
            let limitedVideos = videos.filter { $0.id <= qualityLimit }
            let pool = limitedVideos.isEmpty ? videos : limitedVideos
            videos = pool.sorted { lhs, rhs in
                StreamMenuFormatting.isPreferredVODStream(
                    lhsId: lhs.id, lhsCodecs: lhs.codecs, lhsBandwidth: lhs.bandwidth,
                    rhsId: rhs.id, rhsCodecs: rhs.codecs, rhsBandwidth: rhs.bandwidth,
                    preferAvc: preferAvc
                )
            }
        }
        videos.sort { lhs, rhs in
            StreamMenuFormatting.isPreferredVODStream(
                lhsId: lhs.id, lhsCodecs: lhs.codecs, lhsBandwidth: lhs.bandwidth,
                rhsId: rhs.id, rhsCodecs: rhs.codecs, rhsBandwidth: rhs.bandwidth,
                preferAvc: preferAvc
            )
        }
        return videos.first
    }

    static func primaryCDNCandidates(from info: VideoPlayURLInfo, maxQuality: Int? = nil, streamIndex: Int? = nil) -> [String] {
        guard let primary = primaryStream(from: info, maxQuality: maxQuality, streamIndex: streamIndex) else { return [] }
        var seenHosts = Set<String>()
        let candidates = primary.playableURLs.filter { url in
            guard let host = URLComponents(string: url)?.host else { return false }
            return seenHosts.insert(host).inserted
        }
        return SidxDownloader.probeCandidates(candidates)
    }

    private func collectCDNCandidates(from video: VideoPlayURLInfo.DashInfo.DashMediaInfo?) {
        guard let video else {
            cdnCandidates = []
            primaryVideoBandwidth = 0
            return
        }
        primaryVideoBandwidth = video.bandwidth
        var seenHosts = Set<String>()
        cdnCandidates = video.playableURLs.filter { url in
            guard let host = URLComponents(string: url)?.host else { return false }
            return seenHosts.insert(host).inserted
        }

        let detail = cdnCandidates
            .map { url in
                let host = URLComponents(string: url)?.host ?? "?"
                return BVideoUrlUtils.isPCDN(url) ? "  PCDN \(host)" : "  \(host)"
            }
            .joined(separator: "\n")
        Logger.info("cdn candidates for qn \(video.id) (\(video.bandwidth / 1000)kbps):\n\(detail)")
    }

    private func getVideoPlayList(info: PlaybackInfo, videoInfoIndex: Int) async -> String {
        let referer = Keys.referer(for: aid, epid: epid)
        let sidxResult = await segmentInfoCache.sidx(from: info.info, preferredHost: preferredHost, referer: referer)
        let inits = info.info.segment_base.initialization.components(separatedBy: "-")
        guard let moovIdxStr = inits.last,
              let moovIdx = Int(moovIdxStr), moovIdx >= 0, moovIdx < Int.max,
              let moovOffset = inits.first,
              let offsetStr = info.info.segment_base.index_range.components(separatedBy: "-").last,
              var offset = Int(offsetStr),
              let sidxResult = sidxResult, sidxResult.sidx.canAddressSegments(after: offset)
        else {
            if info.isVideo {
                currentSegmentHost = URLComponents(string: info.url)?.host
            }
            return """
            #EXTM3U
            #EXT-X-VERSION:7
            #EXT-X-TARGETDURATION:\(info.duration)
            #EXT-X-MEDIA-SEQUENCE:1
            #EXT-X-INDEPENDENT-SEGMENTS
            #EXT-X-PLAYLIST-TYPE:VOD
            #EXTINF:\(info.duration),
            \(info.url)
            #EXT-X-ENDLIST
            """
        }

        // 使用 sidx 实际下载成功的 URL——它已经完成了对 CDN 可用性的探测，
        // 首选 CDN 挂掉时 segment 会整体切到探测成功的备用 URL
        let segment = sidxResult.sidx
        let segmentURL = sidxResult.url
        let segmentHost = URLComponents(string: segmentURL)?.host
        if info.isVideo {
            currentSegmentHost = segmentHost
        }
        // sidx 索引字节作为跨 CDN 等价性验证的信任锚点，同时把实际命中的 host
        // 标为已验证并回填总长度，避免代理首包 206 出现额外往返和 Content-Range: /*
        if !info.isIFrameOnly,
           let anchorRange = Self.indexRange(info.info),
           sidxResult.indexBytes.count == anchorRange.length,
           let downloader = proxyRegistry.downloader(for: info.info)
        {
            await downloader.setTrustAnchor(range: anchorRange, bytes: sidxResult.indexBytes, verifiedHost: segmentHost)
            if let total = sidxResult.totalLength {
                await downloader.updateKnownTotal(total)
                if let id = proxyRegistry.id(for: info.info) {
                    proxyRegistry.updateTotalLength(total, for: id)
                }
            }
        }
        // I-frame 缩略图流固定走直连轻流，避免抢占主视频代理通道；
        // 主音视频流保留原 Range、分段持续时间和全部 HLS 标签。
        let mediaURL = info.isIFrameOnly ? segmentURL : (mediaTransportURL(for: info.info) ?? segmentURL)
        let iframeTag = info.isIFrameOnly ? "#EXT-X-I-FRAMES-ONLY\n" : ""
        let mapLine: String
        if !info.isIFrameOnly && httpPort > 0 && initSegment(forKey: "\(videoInfoIndex)") != nil {
            mapLine = "#EXT-X-MAP:URI=\"http://127.0.0.1:\(httpPort)/init/\(videoInfoIndex)\""
        } else {
            mapLine = "#EXT-X-MAP:URI=\"\(mediaURL)\",BYTERANGE=\"\(moovIdx + 1)@\(moovOffset)\""
        }
        var playList = """
        #EXTM3U
        #EXT-X-VERSION:7
        #EXT-X-TARGETDURATION:\(segment.maxSegmentDuration() ?? info.duration)
        #EXT-X-MEDIA-SEQUENCE:1
        #EXT-X-INDEPENDENT-SEGMENTS
        #EXT-X-PLAYLIST-TYPE:VOD
        \(iframeTag)\(mapLine)

        """
        offset += 1
        if segment.firstOffset > 0 {
            offset += segment.firstOffset
        }
        for segInfo in segment.segments {
            let segStr = """
            #EXTINF:\(Double(segInfo.duration) / Double(segment.timescale)),
            #EXT-X-BYTERANGE:\(segInfo.size)@\(offset)
            \(mediaURL)

            """
            playList.append(segStr)
            offset += (segInfo.size)
        }

        playList.append("\n#EXT-X-ENDLIST")

        return playList
    }

    private func addAudioPlayBackInfo(info: VideoPlayURLInfo.DashInfo.DashMediaInfo, url: String, duration: Int) {
        guard !videoCodecBlackList.contains(info.codecs) else { return }
        let isFirst = !hasAudioInMasterListAdded
        let defaultStr = isFirst ? "YES" : "NO"

        // 构建音轨名称
        let bitrateKbps = info.bandwidth / 1000
        let name = "音轨 (\(bitrateKbps)kbps)"

        let content = """
        #EXT-X-MEDIA:TYPE=AUDIO,DEFAULT=\(defaultStr),AUTOSELECT=YES,GROUP-ID="audio",LANGUAGE="zh",NAME="\(name)",URI="\(URLs.customDashPrefix)\(videoInfo.count)"

        """

        masterPlaylistTail.append(content)

        // 只有在真正添加音轨时才更新状态
        if isFirst {
            primaryAudioInfo = info
        }
        hasAudioInMasterListAdded = true
        audioRenditionIndex += 1
        videoInfo.append(PlaybackInfo(info: info, url: url, duration: duration, isVideo: false))
    }

    private func addAudioPlayBackInfo(codec: String, bandwidth: Int, duration: Int, url: String) {
        let isFirst = !hasAudioInMasterListAdded
        let defaultStr = isFirst ? "YES" : "NO"

        // 构建音轨名称
        let bitrateKbps = bandwidth / 1000
        let name = "音轨 (\(bitrateKbps)kbps)"

        let content = """
        #EXT-X-MEDIA:TYPE=AUDIO,DEFAULT=\(defaultStr),AUTOSELECT=YES,GROUP-ID="audio",LANGUAGE="zh",NAME="\(name)",URI="\(URLs.customPrefix)\(playlists.count)"

        """
        masterPlaylistTail.append(content)

        // 只有在真正添加音轨时才更新状态
        hasAudioInMasterListAdded = true
        audioRenditionIndex += 1

        let playList = """
        #EXTM3U
        #EXT-X-VERSION:6
        #EXT-X-TARGETDURATION:\(duration)
        #EXT-X-INDEPENDENT-SEGMENTS
        #EXT-X-MEDIA-SEQUENCE:1
        #EXT-X-PLAYLIST-TYPE:VOD
        #EXTINF:\(duration),
        \(url)
        #EXT-X-ENDLIST
        """
        playlists.append(playList)
    }

    private func addSubtitleData(lang: String, name: String, duration: Int, url: String) {
        var lang = lang
        var canBeDefault = !hasPreferSubtitleAdded
        if lang.hasPrefix("ai-") {
            lang = String(lang.dropFirst(3))
            canBeDefault = false
        }
        if canBeDefault {
            hasPreferSubtitleAdded = true
        }
        let defaultStr = canBeDefault ? "YES" : "NO"

        let master = """
        #EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="subs",LANGUAGE="\(lang)",NAME="\(name)",AUTOSELECT=\(defaultStr),DEFAULT=\(defaultStr),URI="\(URLs.customPrefix)\(playlists.count)"

        """
        masterPlaylistTail.append(master)

        let playList = """
        #EXTM3U
        #EXT-X-TARGETDURATION:\(duration)
        #EXT-X-VERSION:3
        #EXT-X-MEDIA-SEQUENCE:0
        #EXT-X-PLAYLIST-TYPE:VOD
        #EXTINF:\(duration),

        \(URLs.customSubtitlePrefix)\(url.addingPercentEncoding(withAllowedCharacters: .afURLQueryAllowed) ?? url)
        #EXT-X-ENDLIST

        """
        playlists.append(playList)
    }

    func setBilibili(info: VideoPlayURLInfo,
                     subtitles: [SubtitleData],
                     aid: Int,
                     maxQuality: Int? = nil,
                     streamIndex: Int? = nil,
                     preferredHost: String? = nil,
                     transportMode: MediaTransportMode = .direct,
                     epid: Int? = nil,
                     forceStandardAudio: Bool = false,
                     enableIFrameThumbnails: Bool = Settings.scrubThumbnailEnabled,
                     hdrStrategy: HDRPlaybackStrategy = .patchedHvc1)
    {
        playInfo = info
        self.aid = aid
        self.epid = epid
        self.preferredHost = preferredHost
        self.transportMode = transportMode
        self.hdrStrategy = hdrStrategy
        reset()
        // reset() 会清 proxyAvailable；恢复本会话的模式（reset 后设置，避免被清掉）
        self.transportMode = transportMode
        hasSubtitle = subtitles.count > 0
        var videos = info.dash.video
        let deviceSupportedVideos = videos.filter {
            StreamMenuFormatting.isDeviceSupportedVODStream(id: $0.id, width: $0.width, height: $0.height, codecs: $0.codecs)
        }
        if !deviceSupportedVideos.isEmpty {
            videos = deviceSupportedVideos
        }
        if Settings.preferAvc {
            let videosMap = Dictionary(grouping: videos, by: { $0.id })
            for (key, values) in videosMap {
                if values.contains(where: { !$0.isHevc }) {
                    videos.removeAll(where: { $0.id == key && $0.isHevc })
                }
            }
        }

        // 先过滤黑名单编码（避免后续强制模式选择了被黑名单的流）
        videos = videos.filter { !videoCodecBlackList.contains($0.codecs) }

        // 智能画质模式：
        // 1. 如果用户手动选择了具体的流（streamIndex 不为 nil），只使用该流
        // 2. 如果用户手动选择了画质（maxQuality 不为 nil），只保留该画质的流（强制模式）
        // 3. 如果是默认模式，使用设置限制并保留多级画质作为后备（自适应模式）
        if let streamIndex, info.dash.video.indices.contains(streamIndex) {
            // 用户选择了具体的流，直接使用该流
            videos = [info.dash.video[streamIndex]]
        } else if let maxQuality = maxQuality {
            // 用户选择了画质，按编码优先级（默认 HEVC 优先）及码率选择最优流
            // （手动切画质时一般会带 streamIndex，走上面精确选流；这里是无 streamIndex 的兜底）
            let preferAvc = Settings.preferAvc
            let matchingStreams = videos.filter { $0.id == maxQuality }.sorted { lhs, rhs in
                StreamMenuFormatting.isPreferredVODStream(
                    lhsId: lhs.id, lhsCodecs: lhs.codecs, lhsBandwidth: lhs.bandwidth,
                    rhsId: rhs.id, rhsCodecs: rhs.codecs, rhsBandwidth: rhs.bandwidth,
                    preferAvc: preferAvc
                )
            }
            if let preferredStream = matchingStreams.first {
                videos = [preferredStream]
            } else {
                videos = matchingStreams
            }
        } else {
            // 默认模式：使用设置中的画质限制
            let qualityLimit = Settings.mediaQuality.qn
            let limitedVideos = videos.filter { $0.id <= qualityLimit }
            let pool = limitedVideos.isEmpty ? videos : limitedVideos
            let preferAvc = Settings.preferAvc
            let sortedPool = pool.sorted { lhs, rhs in
                StreamMenuFormatting.isPreferredVODStream(
                    lhsId: lhs.id, lhsCodecs: lhs.codecs, lhsBandwidth: lhs.bandwidth,
                    rhsId: rhs.id, rhsCodecs: rhs.codecs, rhsBandwidth: rhs.bandwidth,
                    preferAvc: preferAvc
                )
            }

            if Settings.lockInitialStream, let best = sortedPool.first {
                // 起播锁定单一首选清晰度，与 BVideoQualityPlugin 初始选中一致，避免起播 ABR 频繁切流
                videos = [best]
            } else {
                // 自适应模式：每档画质仅保留 1 条最优编码，避免同分辨率下在 HEVC/AVC 之间反复横跳
                let highestQuality = sortedPool.map { $0.id }.max() ?? qualityLimit
                var selected = [VideoPlayURLInfo.DashInfo.DashMediaInfo]()
                var seenQualities = Set<Int>()
                for video in sortedPool where video.id == highestQuality || video.id >= 64 {
                    if seenQualities.insert(video.id).inserted {
                        selected.append(video)
                    }
                }
                videos = selected
            }
        }

        // 按画质等级降序，同画质按编码优先级（默认 HEVC 优先，开启 Avc优先 时 AVC 优先）及码率降序排序
        let preferAvc = Settings.preferAvc
        videos.sort { lhs, rhs in
            StreamMenuFormatting.isPreferredVODStream(
                lhsId: lhs.id, lhsCodecs: lhs.codecs, lhsBandwidth: lhs.bandwidth,
                rhsId: rhs.id, rhsCodecs: rhs.codecs, rhsBandwidth: rhs.bandwidth,
                preferAvc: preferAvc
            )
        }

        collectCDNCandidates(from: videos.first)
        if let primary = videos.first {
            primaryVideoCodecSummary = "qn=\(primary.id) \(primary.width ?? 0)x\(primary.height ?? 0) \(primary.codecs) fps=\(primary.frame_rate ?? "-") \(primary.bandwidth / 1000)kbps"
            primaryVideoWidth = primary.width ?? 0
            primaryVideoHeight = primary.height ?? 0
            primaryVideoFrameRate = Float(Double(Self.normalizedHLSFrameRate(primary.frame_rate)) ?? 0)
            isDolbyVision = (primary.id == MediaQualityEnum.quality_hdr_dolby.qn) || primary.codecs.lowercased().hasPrefix("dvh")
        }

        // 每条视频流在播放列表中只添加 1 次（优先匹配 preferredHost），避免重复条目干扰 AVPlayer ABR；
        // CDN 候选测速与故障切换仍由 collectCDNCandidates 和 SidxDownloader 负责。
        func chosenUrl(for media: VideoPlayURLInfo.DashInfo.DashMediaInfo) -> String? {
            SidxDownloader.orderedURLs(media.playableURLs, preferredHost: preferredHost).first
        }
        for video in videos {
            if let url = chosenUrl(for: video) {
                if videoStreamSpecs.isEmpty { currentSegmentHost = URLComponents(string: url)?.host }
                addVideoPlayBackInfo(info: video, url: url, duration: info.dash.duration)
            }
        }

        if Settings.losslessAudio && !forceStandardAudio {
            if let audios = info.dash.dolby?.audio {
                // 只添加第一个杜比音频流（优先匹配 preferredHost）
                if let firstAudio = audios.first, let url = chosenUrl(for: firstAudio) {
                    addAudioPlayBackInfo(info: firstAudio, url: url, duration: info.dash.duration)
                }
            } else if let audio = info.dash.flac?.audio {
                // 只添加第一个 FLAC 音频流（优先匹配 preferredHost）
                if let url = chosenUrl(for: audio) {
                    addAudioPlayBackInfo(info: audio, url: url, duration: info.dash.duration)
                }
            }
        }

        // Match the preview's standard AAC rendition on a recovery attempt.
        let standardAudio = forceStandardAudio ? info.dash.audio?.first(where: { $0.id == 30232 }) : nil
        if let audio = standardAudio ?? info.dash.audio?.first, let url = chosenUrl(for: audio) {
            addAudioPlayBackInfo(info: audio, url: url, duration: info.dash.duration)
        }

        if hasSubtitle || transportMode != .direct {
            if ensureHttpServerStarted() {
                if transportMode != .direct, httpPort > 0 {
                    registerProxyMedia(aid: aid)
                    proxyAvailable = true
                }
            } else {
                Logger.warn("media proxy http server failed, fallback direct")
                proxyAvailable = false
            }
        }
        for subtitle in subtitles {
            if let url = subtitle.url {
                addSubtitleData(lang: subtitle.lan, name: subtitle.lan_doc, duration: info.dash.duration, url: url.absoluteString)
            }
        }

        // 轻量级拖动进度条预览图：仅在非 HDR 流上启用，选用低码率 AVC 小流（<= 2.5Mbps）并声明 #EXT-X-I-FRAMES-ONLY，
        // 避免 HDR 播放列表异常时 tvOS 回退到低清关键帧造成画面模糊跳帧。
        if enableIFrameThumbnails && !isHDR {
            let candidates = info.dash.video.filter {
                !$0.codecs.lowercased().hasPrefix("av01") &&
                    $0.bandwidth > 0 &&
                    $0.bandwidth <= 2_500_000 &&
                    ($0.width ?? 0) > 0 &&
                    ($0.height ?? 0) > 0
            }
            let avcCandidates = candidates.filter { $0.codecs.lowercased().hasPrefix("avc") }
            let pool = avcCandidates.isEmpty ? candidates : avcCandidates
            if let iframeVideo = pool.min(by: { $0.bandwidth < $1.bandwidth }),
               let width = iframeVideo.width,
               let height = iframeVideo.height,
               let url = chosenUrl(for: iframeVideo)
            {
                iframeStreamInfo = iframeVideo
                let media = """
                #EXT-X-I-FRAME-STREAM-INF:BANDWIDTH=\(Self.peakBandwidth(forAverage: iframeVideo.bandwidth)),CODECS="\(iframeVideo.codecs)",RESOLUTION=\(width)x\(height),URI="\(URLs.customDashPrefix)\(videoInfo.count)?iframe=1"

                """
                masterPlaylistTail.append(media)
                videoInfo.append(PlaybackInfo(info: iframeVideo, url: url, duration: info.dash.duration, isVideo: false, isIFrameOnly: true))
            }
        }

        rebuildMasterPlaylist()

        Logger.debug("masterPlaylist: \(masterPlaylist)")
    }

    func prepareHDRInitSegmentsIfNeeded() async {
        guard isHDR, hdrStrategy == .patchedHvc1 else { return }
        let specs = videoStreamSpecs
        let host = preferredHost
        let referer = Keys.referer(for: aid, epid: epid)
        var updates = [(specIdx: Int, videoInfoIndex: Int, patchedData: Data?, detectedTransfer: Int?, diagnostic: String)]()
        for (specIdx, spec) in specs.enumerated() where spec.isHDR10 || spec.isDolby {
            guard !Task.isCancelled else { return }
            let initRange = spec.info.segment_base.initialization
            guard let rawInit = await SidxDownloader.downloadRawRange(
                urls: spec.info.playableURLs,
                range: initRange,
                preferredHost: host,
                referer: referer
            ) else {
                updates.append((specIdx, spec.videoInfoIndex, nil, nil, "init=dl-fail"))
                continue
            }
            let result = MP4InitPatcher.inspectAndPatch(data: rawInit, allowPatchHev1ToHvc1: spec.isHDR10)
            updates.append((specIdx, spec.videoInfoIndex, result.patchedToHvc1 ? result.patchedData : nil, result.transferCharacteristics, result.summary))
        }
        guard !Task.isCancelled, !updates.isEmpty else { return }
        var diagnostics = [String]()
        for item in updates {
            diagnostics.append(item.diagnostic)
            if item.specIdx < videoStreamSpecs.count {
                videoStreamSpecs[item.specIdx].detectedTransfer = item.detectedTransfer
            }
            if let patched = item.patchedData, ensureHttpServerStarted() {
                storeInitSegment(patched, forKey: "\(item.videoInfoIndex)")
                if item.specIdx < videoStreamSpecs.count {
                    videoStreamSpecs[item.specIdx].patchedToHvc1 = true
                }
            }
        }
        if !diagnostics.isEmpty {
            let summary = diagnostics.joined(separator: "; ")
            setHDRInitDiagnostic(summary)
            Logger.info("[hdr] init inspection: \(summary)")
        }
        primaryHDRTransfer = videoStreamSpecs.first?.detectedTransfer
        rebuildMasterPlaylist()
        Logger.debug("rebuilt masterPlaylist after hdr init patch: \(masterPlaylist)")
    }

    func prewarmPrimaryVideoIndex() async {
        var targets = [VideoPlayURLInfo.DashInfo.DashMediaInfo]()
        if let firstVideo = videoInfo.first(where: { $0.isVideo })?.info {
            targets.append(firstVideo)
        }
        if let primaryAudioInfo, !targets.contains(primaryAudioInfo) {
            targets.append(primaryAudioInfo)
        }
        guard !targets.isEmpty else { return }
        let cache = segmentInfoCache
        let host = preferredHost
        let referer = Keys.referer(for: aid, epid: epid)
        await withTaskGroup(of: Void.self) { group in
            for target in targets {
                group.addTask {
                    _ = await cache.sidx(from: target, preferredHost: host, referer: referer)
                }
            }
        }
    }

    func prewarmIFrameIndexInBackground() {
        guard let iframeStreamInfo else { return }
        let cache = segmentInfoCache
        let host = preferredHost
        let referer = Keys.referer(for: aid, epid: epid)
        Task.detached(priority: .utility) {
            _ = await cache.sidx(from: iframeStreamInfo, preferredHost: host, referer: referer)
        }
    }

    func cancelPendingIndexLoads() {
        let cache = segmentInfoCache
        Task {
            await cache.cancelAll()
        }
    }

    private func reportError(_ loadingRequest: AVAssetResourceLoadingRequest, withErrorCode error: Int) {
        loadingRequest.finishLoading(with: NSError(domain: NSURLErrorDomain, code: error, userInfo: nil))
    }

    private func report(_ loadingRequest: AVAssetResourceLoadingRequest, content: String) {
        if let data = content.data(using: .utf8) {
            loadingRequest.dataRequest?.respond(with: data)
            loadingRequest.finishLoading()
        } else {
            reportError(loadingRequest, withErrorCode: badRequestErrorCode)
        }
    }

    func resourceLoader(_: AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest) -> Bool
    {
        guard let scheme = loadingRequest.request.url?.scheme, scheme == URLs.customScheme else {
            return false
        }

        // 直接在 loader 串行队列处理，避免被主线程（弹幕渲染等）阻塞。
        // playlist 相关状态在 setBilibili 中写入且发生在 setDelegate 之前，此处只读，无竞争。
        handleCustomPlaylistRequest(loadingRequest)
        return true
    }
}

private extension BilibiliVideoResourceLoaderDelegate {
    func handleCustomPlaylistRequest(_ loadingRequest: AVAssetResourceLoadingRequest) {
        guard let customUrl = loadingRequest.request.url else {
            reportError(loadingRequest, withErrorCode: badRequestErrorCode)
            return
        }
        let urlStr = customUrl.absoluteString
        if urlStr == URLs.play {
            report(loadingRequest, content: masterPlaylist)
            return
        }

        if urlStr.hasPrefix(URLs.customPrefix), let index = Int(customUrl.lastPathComponent),
           playlists.indices.contains(index) {
            let playlist = playlists[index]
            report(loadingRequest, content: playlist)
            return
        }
        if urlStr.hasPrefix(URLs.customDashPrefix), let index = Int(customUrl.lastPathComponent),
           videoInfo.indices.contains(index) {
            let info = videoInfo[index]
            Task {
                report(loadingRequest, content: await getVideoPlayList(info: info, videoInfoIndex: index))
            }
            return
        }
        if urlStr.hasPrefix(URLs.customSubtitlePrefix) {
            let url = String(urlStr.dropFirst(URLs.customSubtitlePrefix.count))
            let req = url.removingPercentEncoding ?? url
            guard let source = URL(string: req), source.host != nil,
                  ["http", "https"].contains(source.scheme?.lowercased() ?? "") else {
                reportError(loadingRequest, withErrorCode: badRequestErrorCode)
                return
            }
            Task {
                do {
                    if cachedSubtitle(for: req) == nil {
                        let content = try await WebRequest.requestSubtitle(url: source)
                        let vtt = BVideoUrlUtils.convertToVTT(subtitle: content)
                        cacheSubtitle(vtt, for: req)
                    }
                    let port = try self.httpServer.port()
                    guard let redirectURL = URL(string: "http://127.0.0.1:\(port)/subtitle?u=" + url),
                          let redirectResponse = HTTPURLResponse(url: redirectURL, statusCode: 302, httpVersion: nil, headerFields: nil)
                    else { throw URLError(.badURL) }

                    loadingRequest.redirect = URLRequest(url: redirectURL)
                    loadingRequest.response = redirectResponse
                    loadingRequest.finishLoading()
                    return
                } catch let err {
                    loadingRequest.finishLoading(with: err)
                }
            }
            return
        }
        reportError(loadingRequest, withErrorCode: badRequestErrorCode)
    }

    func bindHttpServer() {
        httpServer["/subtitle"] = { [weak self] req in
            if let url = req.queryParams.first(where: { $0.0 == "u" })?.1 {
                let req = url.removingPercentEncoding ?? url
                if let content = self?.cachedSubtitle(for: url) ?? self?.cachedSubtitle(for: req) {
                    return HttpResponse.ok(.text(content))
                }
            }
            return HttpResponse.notFound()
        }
        httpServer["/init/:id"] = { [weak self] req in
            guard let self else { return HttpResponse.internalServerError(nil) }
            return self.handleInitSegmentRequest(req)
        }
        // 只接受当前播放会话媒体标识的 /media/:id，不接受请求直接指定外部 URL，
        // 不将带签名的真实 CDN URL 编码到本地路径中。
        httpServer["/media/:id"] = { [weak self] req in
            guard let self else { return HttpResponse.internalServerError(nil) }
            return self.handleMediaProxyRequest(req)
        }
    }

    private func handleInitSegmentRequest(_ req: HttpRequest) -> HttpResponse {
        guard let id = req.params[":id"], !id.isEmpty,
              let data = initSegment(forKey: id)
        else {
            return HttpResponse.notFound()
        }
        let total = Int64(data.count)
        let method = req.method.uppercased()
        if method == "HEAD" {
            let headers = MediaRangeResponseHeaders.head(totalLength: total)
            return HttpResponse.raw(200, "OK", headers, nil)
        }
        guard method == "GET" else {
            return HttpResponse.badRequest(nil)
        }
        let rangeHeader = req.headers["range"]
        let parsed = MediaRangeParsing.parse(header: rangeHeader, fileLength: total)
        switch parsed {
        case .missing:
            let headers = [
                "Content-Length": "\(data.count)",
                "Accept-Ranges": "bytes",
                "Content-Type": "video/mp4",
            ]
            return HttpResponse.raw(200, "OK", headers) { writer in
                try writer.write(data)
            }
        case let .single(range):
            let base = data.startIndex
            let slice = Data(data[(base + Int(range.start))..<(base + Int(range.end) + 1)])
            let headers = MediaRangeResponseHeaders.partialContent(range: range, totalLength: total)
            return HttpResponse.raw(206, "Partial Content", headers) { writer in
                try writer.write(slice)
            }
        case .multiUnsupported, .unsatisfiable:
            let headers = MediaRangeResponseHeaders.rangeNotSatisfiable(totalLength: total)
            return HttpResponse.raw(416, "Range Not Satisfiable", headers, nil)
        case .openEnded, .suffix:
            let normalized = MediaRangeParsing.normalizeUnbounded(parsed, fileLength: total)
            if case let .single(range) = normalized {
                let base = data.startIndex
                let slice = Data(data[(base + Int(range.start))..<(base + Int(range.end) + 1)])
                let headers = MediaRangeResponseHeaders.partialContent(range: range, totalLength: total)
                return HttpResponse.raw(206, "Partial Content", headers) { writer in
                    try writer.write(slice)
                }
            }
            let headers = MediaRangeResponseHeaders.rangeNotSatisfiable(totalLength: total)
            return HttpResponse.raw(416, "Range Not Satisfiable", headers, nil)
        case .invalid:
            return HttpResponse.badRequest(nil)
        }
    }

    // MARK: - 本地媒体代理

    /// 解析 DASH segment_base.index_range（"start-end"），供信任锚点使用。
    private static func indexRange(_ media: VideoPlayURLInfo.DashInfo.DashMediaInfo) -> MediaByteRange? {
        let parts = media.segment_base.index_range.components(separatedBy: "-")
        guard parts.count == 2,
              let start = Int64(parts[0].trimmingCharacters(in: .whitespaces)),
              let end = Int64(parts[1].trimmingCharacters(in: .whitespaces)),
              let range = try? MediaByteRange(start: start, end: end)
        else { return nil }
        return range
    }

    /// 为当前会话已注册的媒体流生成本地 URL；未注册/不可用时返回 nil（调用方回退直连）。
    func mediaTransportURL(for media: VideoPlayURLInfo.DashInfo.DashMediaInfo) -> String? {
        guard transportMode != .direct, proxyAvailable, httpPort > 0 else { return nil }
        guard let id = proxyRegistry.id(for: media) else { return nil }
        return "http://127.0.0.1:\(httpPort)/media/\(id)"
    }

    private func registerProxyMedia(aid: Int) {
        let referer = Keys.referer(for: aid, epid: epid)
        // 同一 DashMediaInfo 的多 CDN URL 共享同一媒体 ID；不同清晰度/codec/音视频轨道
        // 因 DashMediaInfo 不同而自然隔离，不会共用错误标识。
        var seen = Set<VideoPlayURLInfo.DashInfo.DashMediaInfo>()
        for entry in videoInfo {
            let media = entry.info
            guard seen.insert(media).inserted else { continue }
            let all = media.playableURLs
            let nonPCDN = all.filter { !BVideoUrlUtils.isPCDN($0) }
            let candidates = nonPCDN.isEmpty ? all : nonPCDN
            guard !candidates.isEmpty else { continue }
            let mode: MediaTransportMode = transportMode == .accelerated ? .accelerated : .proxy
            let downloader = MediaRangeDownloader(candidates: candidates, referer: referer, mode: mode)
            proxyRegistry.register(media: media, candidates: candidates, referer: referer, downloader: downloader)
        }
    }

    /// Swifter 同步 handler（运行在后台连接队列，禁止阻塞主线程）。
    /// 响应头发送前完成元信息验证；206 发送后只允许补齐剩余字节或截断触发播放器级恢复。
    /// 注意：handler 只持有注册表的不可变元信息快照（锁内一次性拷贝），
    /// 不直接读取可变的 Entry，避免与 totalLength 更新竞争。
    private func handleMediaProxyRequest(_ req: HttpRequest) -> HttpResponse {
        guard let mediaID = req.params[":id"], !mediaID.isEmpty else {
            return HttpResponse.badRequest(nil)
        }
        guard let entry = proxyRegistry.snapshot(for: mediaID) else {
            return HttpResponse.notFound(nil)
        }
        let method = req.method.uppercased()
        if method == "HEAD" {
            // 返回与当前可用元信息一致的头，不传 body
            let headers = MediaRangeResponseHeaders.head(totalLength: entry.totalLength)
            return HttpResponse.raw(200, "OK", headers, nil)
        }
        guard method == "GET" else {
            return HttpResponse.badRequest(nil)
        }
        let rangeHeader = req.headers["range"]
        let parsed = MediaRangeParsing.parse(header: rangeHeader, fileLength: entry.totalLength)
        switch parsed {
        case .missing:
            // 无 Range 的整文件请求：307 重定向回原 CDN，不伪造 206。
            // 注意：Swifter 的 movedTemporarily 实际发送 307；AVPlayer 是否保留
            // Range 语义跟随跳转仍需真机验证（见验收 P2）。
            if let fallback = entry.candidates.first, URL(string: fallback) != nil {
                return HttpResponse.movedTemporarily(fallback)
            }
            return HttpResponse.badRequest(nil)
        case .multiUnsupported:
            let headers = MediaRangeResponseHeaders.rangeNotSatisfiable(totalLength: entry.totalLength)
            return HttpResponse.raw(416, "Range Not Satisfiable", headers, nil)
        case .invalid:
            return HttpResponse.badRequest(nil)
        case let .unsatisfiable(total):
            let headers = MediaRangeResponseHeaders.rangeNotSatisfiable(totalLength: total ?? entry.totalLength)
            return HttpResponse.raw(416, "Range Not Satisfiable", headers, nil)
        case .openEnded, .suffix:
            // 需 total 归一化；未知 total 时走直连重定向降级，不阻塞等待探测
            if let total = entry.totalLength {
                let normalized = MediaRangeParsing.normalizeUnbounded(parsed, fileLength: total)
                if case let .single(range) = normalized {
                    return serveVerifiedRange(range, entry: entry, mediaID: mediaID)
                }
                let headers = MediaRangeResponseHeaders.rangeNotSatisfiable(totalLength: total)
                return HttpResponse.raw(416, "Range Not Satisfiable", headers, nil)
            }
            if let fallback = entry.candidates.first {
                return HttpResponse.movedTemporarily(fallback)
            }
            return HttpResponse.badRequest(nil)
        case let .single(range):
            // 超出安全容量的请求降级直连（PR2 的流式输出仍以 16MiB 为单请求上限）
            if range.length > 16 * 1024 * 1024 {
                if let fallback = entry.candidates.first {
                    return HttpResponse.movedTemporarily(fallback)
                }
                return HttpResponse.badRequest(nil)
            }
            return serveVerifiedRange(range, entry: entry, mediaID: mediaID)
        }
    }

    private func serveVerifiedRange(_ range: MediaByteRange, entry: MediaProxyRegistry.MediaSnapshot, mediaID: String) -> HttpResponse {
        // 首次请求时 total 通常未知，按 RFC 以 * 声明；AVPlayer 在当前 HLS 链路
        // 是否接受 bytes start-end/* 仍需真机验证（见验收 P2）。后续请求复用已缓存的 total。
        let headers = MediaRangeResponseHeaders.partialContent(range: range, totalLength: entry.totalLength)
        let downloader = entry.downloader
        let candidates = entry.candidates
        weak var weakSelf = self
        return HttpResponse.raw(206, "Partial Content", headers) { writer in
            let pipe = MediaBytePipe()
            let streamTask = Task {
                await downloader.stream(range: range, to: pipe)
            }
            // 后台同步排空：不阻塞主线程或 URLSession 回调线程
            assert(!Thread.isMainThread, "media proxy writer must not run on main thread")
            do {
                while true {
                    let chunk: Data?
                    do {
                        chunk = try pipe.readSync(maxLength: 64 * 1024, timeout: 30)
                    } catch {
                        streamTask.cancel()
                        throw error
                    }
                    guard let chunk else { break }
                    do {
                        try writer.write(chunk)
                    } catch {
                        // 读取方关闭/超时/写入失败：立即取消生产者（幂等），截断连接
                        streamTask.cancel()
                        throw error
                    }
                }
            } catch {
                streamTask.cancel()
                // 206 已发送：不能改写状态码，只能截断；播放器级恢复由 BVideoPlayPlugin 触发
                throw error
            }
            // 成功交付后异步更新诊断与 total 缓存（不阻塞 writer）
            Task { [weakSelf, downloader, candidates, mediaID] in
                if let total = await downloader.knownTotal() {
                    weakSelf?.proxyRegistry.updateTotalLength(total, for: mediaID)
                }
                if let diag = await weakSelf?.buildAccelerationText(downloader: downloader) {
                    weakSelf?.updateAccelerationText(diag)
                }
                _ = candidates
            }
        }
    }

    private func buildAccelerationText(downloader: MediaRangeDownloader) async -> String {
        let diag = await downloader.diagnostics()
        let modeText: String
        switch diag.transportMode {
        case .direct: modeText = "direct"
        case .proxy: modeText = "proxy"
        case .accelerated: modeText = "accel"
        }
        // 不输出 URL 查询参数/签名/Cookie；Mbps 为估计聚合值，仅供参考
        return String(format: "accel mode:%@ hosts:%d est %.1fMbps sub:%d fail:%d retry:%d ratio:%.2f%@",
                      modeText, diag.activeHosts, diag.estimatedAggregateMbps,
                      diag.activeSubrequests, diag.failures, diag.retries,
                      diag.redundancyRatio,
                      diag.downgradedToDirect ? " downgraded" : "")
    }
}

/// 当前播放会话内的媒体代理注册表（同步线程安全）。
/// 媒体 ID 映射到当前会话已注册的媒体流及其 CDN 候选；不接受外部 URL，不跨会话共享。
/// 对外只提供不可变的元信息快照：totalLength 的写入（锁内）与读取（快照拷贝）
/// 不会竞争；downloader 自身是 actor，跨线程引用安全。
final class MediaProxyRegistry: @unchecked Sendable {
    /// 不可变的单次请求视图。downloader 为 actor 引用，可在 handler 线程使用；
    /// totalLength/candidates 为读取时刻的拷贝。
    struct MediaSnapshot {
        let candidates: [String]
        let referer: String
        let downloader: MediaRangeDownloader
        let totalLength: Int64?
    }

    private final class Entry {
        let candidates: [String]
        let referer: String
        let downloader: MediaRangeDownloader
        var totalLength: Int64?
        init(candidates: [String], referer: String, downloader: MediaRangeDownloader) {
            self.candidates = candidates
            self.referer = referer
            self.downloader = downloader
        }

        func snapshot() -> MediaSnapshot {
            MediaSnapshot(candidates: candidates, referer: referer,
                          downloader: downloader, totalLength: totalLength)
        }
    }

    private let lock = NSLock()
    private var entries = [String: Entry]()
    private var idByMedia = [VideoPlayURLInfo.DashInfo.DashMediaInfo: String]()

    func register(media: VideoPlayURLInfo.DashInfo.DashMediaInfo, candidates: [String], referer: String, downloader: MediaRangeDownloader) {
        lock.lock()
        defer { lock.unlock() }
        if idByMedia[media] != nil { return }
        let id = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        idByMedia[media] = id
        entries[id] = Entry(candidates: candidates, referer: referer, downloader: downloader)
    }

    func id(for media: VideoPlayURLInfo.DashInfo.DashMediaInfo) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return idByMedia[media]
    }

    /// 锁内一次性拷贝，后续读取不再触碰共享可变状态。
    func snapshot(for id: String) -> MediaSnapshot? {
        lock.lock()
        defer { lock.unlock() }
        return entries[id]?.snapshot()
    }

    /// 取指定媒体的下载器引用（actor，跨线程使用安全），用于设置信任锚点等。
    func downloader(for media: VideoPlayURLInfo.DashInfo.DashMediaInfo) -> MediaRangeDownloader? {
        lock.lock()
        defer { lock.unlock() }
        guard let id = idByMedia[media] else { return nil }
        return entries[id]?.downloader
    }

    func updateTotalLength(_ total: Int64, for id: String) {
        lock.lock()
        defer { lock.unlock() }
        entries[id]?.totalLength = total
    }

    func removeAll() {
        lock.lock()
        entries.removeAll()
        idByMedia.removeAll()
        lock.unlock()
    }
}

enum BVideoUrlUtils {
    static func sortUrls(base: String, backup: [String]?) -> [String] {
        var urls = [base]
        if let backup {
            urls.append(contentsOf: backup)
        }
        // 只把 PCDN 垫底；其余保持 API 返回顺序，具体快慢交给动态测速
        return urls.enumerated()
            .sorted { (tier($0.element), $0.offset) < (tier($1.element), $1.offset) }
            .map(\.element)
    }

    // PCDN 特征：带端口，或已知的 P2P CDN 域名（部分 PCDN 域名不带端口，仅靠端口判断会漏）
    static func isPCDN(_ urlString: String) -> Bool {
        guard let components = URLComponents(string: urlString) else {
            return false
        }
        if components.port != nil {
            return true
        }
        guard let host = components.host?.lowercased() else {
            return false
        }
        return host.hasSuffix("szbdyd.com") || host.hasSuffix("mcdn.bilivideo.cn")
    }

    /// 0 = 普通 CDN，1 = PCDN（仅作安全策略垫底，不再做 upos/akam 等静态速度假设）
    static func tier(_ urlString: String) -> Int {
        isPCDN(urlString) ? 1 : 0
    }

    static func convertVTTFormate(_ time: CGFloat) -> String {
        let seconds = Int(time)
        let hour = seconds / 3600
        let min = (seconds % 3600) / 60
        let second = CGFloat((seconds % 3600) % 60) + time - CGFloat(Int(time))
        return String(format: "%02d:%02d:%06.3f", hour, min, second)
    }

    static func convertToVTT(subtitle: [SubtitleContent]) -> String {
        var vtt = "WEBVTT\n\n"
        for model in subtitle where model.from >= 0 && model.to > model.from && model.to < CGFloat(Int.max) {
            let from = convertVTTFormate(model.from)
            let to = convertVTTFormate(model.to)
            // hours:minutes:seconds.millisecond
            vtt.append("\(from) --> \(to)\n\(model.content)\n\n")
        }
        return vtt
    }
}

extension VideoPlayURLInfo.DashInfo.DashMediaInfo {
    var playableURLs: [String] {
        BVideoUrlUtils.sortUrls(base: base_url, backup: backup_url)
    }

    var isHevc: Bool {
        return codecs.starts(with: "hev") || codecs.starts(with: "hvc") || codecs.starts(with: "dvh1") || codecs.starts(with: "dvhe")
    }
}

private final class HostPenaltyStore: @unchecked Sendable {
    private let lock = NSLock()
    private var expiry = [String: TimeInterval]()

    func record(_ host: String) {
        lock.lock()
        defer { lock.unlock() }
        expiry[host.lowercased()] = ProcessInfo.processInfo.systemUptime + 120
    }

    func snapshot() -> Set<String> {
        lock.lock()
        defer { lock.unlock() }
        let now = ProcessInfo.processInfo.systemUptime
        expiry = expiry.filter { $0.value > now }
        return Set(expiry.keys)
    }
}

private final class ForbiddenResponseFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var seen = false

    var wasSeen: Bool {
        lock.lock()
        defer { lock.unlock() }
        return seen
    }

    func record() {
        lock.lock()
        seen = true
        lock.unlock()
    }
}

actor SidxDownloader {
    fileprivate nonisolated let forbidden = ForbiddenResponseFlag()
    private static let penalties = HostPenaltyStore()

    static func penalizeHost(_ host: String) {
        guard !host.isEmpty else { return }
        penalties.record(host)
        CDNDiagnostics.invalidateHostCache(host: host)
    }

    // Use one snapshot per sort. Neither concurrent failures nor a TTL
    // expiring midway through a sort may change the comparison order.
    static func orderedURLs(_ urls: [String], preferredHost: String? = nil, excludePenalized: Bool = false) -> [String] {
        let penalized = penalties.snapshot()
        let preferred = preferredHost?.lowercased()
        func rank(_ url: String) -> Int {
            let host = URLComponents(string: url)?.host?.lowercased() ?? ""
            if host == preferred { return -1 }
            return BVideoUrlUtils.tier(url) * 2 + (penalized.contains(host) ? 1 : 0)
        }
        let candidates = excludePenalized ? urls.filter {
            !penalized.contains(URLComponents(string: $0)?.host?.lowercased() ?? "")
        } : urls
        return candidates.enumerated().sorted {
            (rank($0.element), $0.offset) < (rank($1.element), $1.offset)
        }.map(\.element)
    }

    static func probeCandidates(_ urls: [String]) -> [String] {
        let penalized = penalties.snapshot()
        let healthy = urls.filter {
            !BVideoUrlUtils.isPCDN($0) && !penalized.contains(URLComponents(string: $0)?.host?.lowercased() ?? "")
        }
        return healthy.isEmpty ? orderedURLs(urls) : healthy
    }

    struct SidxResult {
        let sidx: SidxParseUtil.Sidx
        let url: String
        /// 索引区间的原始字节（等价性验证的信任锚点，不参与播放数据）。
        let indexBytes: Data
        /// 从 Content-Range 解析到的文件总长度，供本地代理首包使用。
        let totalLength: Int64?
    }

    private enum CacheEntry {
        case inProgress(token: UUID, task: Task<SidxResult?, Never>)
        case ready(SidxResult)
    }

    // sidx 只有几 KB，用短超时的独立 Session，避免默认 60s 超时把起播卡死
    private static let session: Session = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 6
        config.timeoutIntervalForResource = 10
        config.headers = HTTPHeaders(["User-Agent": Keys.userAgent])
        return Session(configuration: config)
    }()

    private let maxEntries: Int
    private var cache: [VideoPlayURLInfo.DashInfo.DashMediaInfo: CacheEntry] = [:]
    private var accessOrder: [VideoPlayURLInfo.DashInfo.DashMediaInfo] = []

    init(maxEntries: Int = 16) {
        self.maxEntries = maxEntries
    }

    func sidx(from info: VideoPlayURLInfo.DashInfo.DashMediaInfo, preferredHost: String? = nil, referer: String = "https://www.bilibili.com/") async -> SidxResult? {
        if let cached = cache[info] {
            touch(info)
            switch cached {
            case let .ready(sidx):
                Logger.debug("sidx cache hit \(info.id)")
                return sidx
            case let .inProgress(_, task):
                Logger.debug("sidx cache wait \(info.id)")
                return await task.value
            }
        }

        let token = UUID()
        let task = Task<SidxResult?, Never> {
            guard !Task.isCancelled else { return nil }
            return await downloadSidx(info: info, preferredHost: preferredHost, referer: referer)
        }

        cache[info] = .inProgress(token: token, task: task)
        touch(info)

        let sidx = await task.value
        guard case let .inProgress(currentToken, _) = cache[info],
              currentToken == token
        else {
            return nil
        }
        if let sidx {
            cache[info] = .ready(sidx)
        } else {
            cache[info] = nil
            accessOrder.removeAll { $0 == info }
        }
        trimToCapacity()
        Logger.debug("get sidx \(info.id)")
        return sidx
    }

    func cancelAll() {
        for entry in cache.values {
            if case let .inProgress(_, task) = entry {
                task.cancel()
            }
        }
        cache.removeAll()
        accessOrder.removeAll()
    }

    private func elapsedMs(since date: Date) -> Int {
        Int(Date().timeIntervalSince(date) * 1000)
    }

    private func touch(_ info: VideoPlayURLInfo.DashInfo.DashMediaInfo) {
        accessOrder.removeAll { $0 == info }
        accessOrder.append(info)
    }

    private func trimToCapacity() {
        while cache.count > maxEntries, let oldest = accessOrder.first {
            accessOrder.removeFirst()
            if case let .inProgress(_, task) = cache[oldest] {
                task.cancel()
            }
            cache[oldest] = nil
        }
    }

    static func downloadRawRange(urls: [String],
                                 range: String,
                                 preferredHost: String? = nil,
                                 referer: String = "https://www.bilibili.com/") async -> Data?
    {
        guard case let .single(expected) = MediaRangeParsing.parse(header: "bytes=\(range)", fileLength: nil),
              expected.length <= 8 * 1024 * 1024 else { return nil }
        let ordered = orderedURLs(urls, preferredHost: preferredHost)
        for url in ordered.prefix(3) {
            guard !Task.isCancelled else { return nil }
            guard let host = URLComponents(string: url)?.host else { continue }
            let response = await Self.session.request(url,
                                                      headers: ["Range": "bytes=\(range)",
                                                                "Accept-Encoding": "identity",
                                                                "Referer": referer])
                .validateMediaRange(expected)
                .serializingData().response
            let statusCode = response.response?.statusCode ?? 0
            if case let .success(data) = response.result,
               !Task.isCancelled,
               statusCode == 206,
               Int64(data.count) == expected.length
            {
                return data
            }
            guard !Task.isCancelled else { return nil }
            if statusCode == 403 {
                forbidden.record()
            } else {
                Self.penalizeHost(host)
            }
            Logger.warn("[hdr] init range download failed (status=\(statusCode)) on \(host), try next url")
        }
        return nil
    }

    private func downloadSidx(info: VideoPlayURLInfo.DashInfo.DashMediaInfo, preferredHost: String? = nil, referer: String = "https://www.bilibili.com/") async -> SidxResult? {
        let range = info.segment_base.index_range
        guard case let .single(expected) = MediaRangeParsing.parse(header: "bytes=\(range)", fileLength: nil),
              expected.length <= 8 * 1024 * 1024 else { return nil }
        let urls = Self.orderedURLs(info.playableURLs, preferredHost: preferredHost)
        for url in urls.prefix(3) {
            guard !Task.isCancelled else { return nil }
            guard let host = URLComponents(string: url)?.host else { continue }
            let start = Date()
            let response = await Self.session.request(url,
                                                      headers: ["Range": "bytes=\(range)",
                                                                "Accept-Encoding": "identity",
                                                                "Referer": referer])
                .validateMediaRange(expected)
                .serializingData().response
            if case let .success(res) = response.result,
               !Task.isCancelled,
               response.response?.statusCode == 206, Int64(res.count) == expected.length,
               let segment = SidxParseUtil.processIndexData(data: res),
               !segment.segments.isEmpty
            {
                let totalLength = response.response?
                    .value(forHTTPHeaderField: "Content-Range")
                    .flatMap { MediaRangeParsing.parseContentRange($0)?.total }
                Logger.info("sidx ok in \(elapsedMs(since: start))ms from \(host)")
                return SidxResult(sidx: segment, url: url, indexBytes: res, totalLength: totalLength)
            }
            guard !Task.isCancelled else { return nil }
            let status = response.response?.statusCode ?? 0
            if status == 403 {
                forbidden.record()
            } else {
                Self.penalizeHost(host)
            }
            Logger.warn("sidx download failed (HTTP \(status)) in \(elapsedMs(since: start))ms on \(host), try next url")
        }
        return nil
    }
}
