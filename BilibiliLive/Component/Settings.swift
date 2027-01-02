//
//  Settings.swift
//  BilibiliLive
//
//  Created by whw on 2022/10/19.
//

import Combine
import Foundation
import SwiftUI

enum FeedDisplayStyle: Codable, CaseIterable {
    case large
    case normal
    case sideBar

    var hideInSetting: Bool {
        self == .sideBar
    }
}

enum ThemeAccentStyle: String, Codable, CaseIterable {
    case pink
    case blue
    case white

    var title: String {
        switch self {
        case .pink:
            return "B站粉"
        case .blue:
            return "B站蓝"
        case .white:
            return "纯净白"
        }
    }
}

enum ThemeAppearanceMode: String, Codable, CaseIterable {
    case dark
    case light
    case system

    var title: String {
        switch self {
        case .dark:
            return "深色模式"
        case .light:
            return "浅色模式"
        case .system:
            return "跟随系统"
        }
    }
}

extension Notification.Name {
    static let themeAccentDidChange = Notification.Name("BLThemeAccentDidChange")
}

class Defaults {
    static let shared = Defaults()
    private init() {}

    @Published(key: "Settings.danmuStatus") var showDanmu = true
}

enum Settings {
    @UserDefaultCodable("Settings.displayStyle", defaultValue: .normal)
    static var displayStyle: FeedDisplayStyle

    @UserDefaultCodable("Settings.themeAccentStyle", defaultValue: .pink)
    static var themeAccentStyle: ThemeAccentStyle

    @UserDefaultCodable("Settings.themeAppearanceMode", defaultValue: .dark)
    static var themeAppearanceMode: ThemeAppearanceMode

    @UserDefault("Settings.direatlyEnterVideo", defaultValue: false)
    static var direatlyEnterVideo: Bool

    @UserDefaultCodable("Settings.defaultMediaQuality", defaultValue: .quality_auto_highest)
    static var mediaQuality: MediaQualityEnum

    @UserDefaultCodable("Settings.mediaPlayerSpeed", defaultValue: PlaySpeed.default)
    static var mediaPlayerSpeed: PlaySpeed

    @UserDefaultCodable("Settings.danmuArea", defaultValue: .style_75)
    static var danmuArea: DanmuArea

    @UserDefaultCodable("Settings.danmuSize", defaultValue: .size_36)
    static var danmuSize: DanmuSize

    @UserDefaultCodable("Settings.danmuAILevel", defaultValue: 1)
    static var danmuAILevel: Int32

    @UserDefaultCodable("Settings.danmuDuration", defaultValue: 8)
    static var danmuDuration: Double

    @UserDefault("Settings.losslessAudio", defaultValue: false)
    static var losslessAudio: Bool

    @UserDefault("Settings.preferAvc", defaultValue: false)
    static var preferAvc: Bool

    @UserDefault("Settings.lockInitialStream", defaultValue: true)
    static var lockInitialStream: Bool

    @UserDefault("Settings.multiCDNEnabled", defaultValue: false)
    static var multiCDNEnabled: Bool

    @UserDefault("Settings.autoCDNProbeEnabled", defaultValue: false)
    static var autoCDNProbeEnabled: Bool

    @UserDefault("Settings.danmuMask", defaultValue: false)
    static var danmuMask: Bool

    @UserDefault("Settings.vnMask", defaultValue: false)
    static var vnMask: Bool

    @UserDefault("Settings.loadHighestVideoOnly", defaultValue: false)
    static var loadHighestVideoOnly: Bool

    @UserDefault("Settings.contentMatch", defaultValue: true)
    static var contentMatch: Bool

    @UserDefault("Settings.contentMatchOnlyInHDR", defaultValue: true)
    static var contentMatchOnlyInHDR: Bool

    @UserDefault("Settings.compositorKeepAliveEnabled", defaultValue: true)
    static var compositorKeepAliveEnabled: Bool

    @UserDefault("Settings.continuePlay", defaultValue: true)
    static var continuePlay: Bool

    @UserDefault("DLNA.uuid", defaultValue: "")
    static var uuid: String

    @UserDefault("DLNA.enable", defaultValue: true)
    static var enableDLNA: Bool

    @UserDefault("Settings.continouslyPlay", defaultValue: true)
    static var continouslyPlay: Bool

    @UserDefault("Settings.scrubThumbnailEnabled", defaultValue: true)
    static var scrubThumbnailEnabled: Bool

    @UserDefault("Settings.loopPlay", defaultValue: false)
    static var loopPlay: Bool

    @UserDefault("Settings.play.autoSkip", defaultValue: true)
    static var autoSkip: Bool

    @UserDefault("Settings.showRelatedVideoInCurrentVC", defaultValue: true)
    static var showRelatedVideoInCurrentVC: Bool

    @UserDefault("Settings.requestHotWithoutCookie", defaultValue: false)
    static var requestHotWithoutCookie: Bool

    @UserDefault("Settings.arealimit.unlock", defaultValue: false)
    static var areaLimitUnlock: Bool

    @UserDefault("Settings.arealimit.customServer", defaultValue: "")
    static var areaLimitCustomServer: String

    @UserDefault("Settings.ui.sideMenuAutoSelectChange", defaultValue: false)
    static var sideMenuAutoSelectChange: Bool

    @UserDefaultCodable("Settings.featuredDurationLimit", defaultValue: .minutes10)
    static var featuredDurationLimit: FeaturedDurationLimit

    @UserDefault("Settings.recommendFeedFlowEnabled", defaultValue: false)
    static var recommendFeedFlowEnabled: Bool

    @UserDefault("Settings.recommendAutoPreviewEnabled", defaultValue: true)
    static var recommendAutoPreviewEnabled: Bool

    @UserDefault("Settings.featuredContentSafetyFilterEnabled", defaultValue: true)
    static var featuredContentSafetyFilterEnabled: Bool

    @UserDefault("Settings.followsFeedFlowEnabled", defaultValue: false)
    static var followsFeedFlowEnabled: Bool

    @UserDefaultCodable("Settings.SponsorBlockType", defaultValue: SponsorBlockType.none)
    static var enableSponsorBlock: SponsorBlockType

    @UserDefault("Settings.danmuFilter", defaultValue: false)
    static var enableDanmuFilter: Bool

    @UserDefault("Settings.danmuRemoveDup", defaultValue: false)
    static var enableDanmuRemoveDup: Bool

    @UserDefaultCodable("Settings.danmuAlpha", defaultValue: .alpha_10)
    static var danmuAlpha: DanmuAlpha

    @UserDefaultCodable("Settings.danmuStrokeWidth", defaultValue: .width_20)
    static var danmuStrokeWidth: DanmuStrokeWidth

    @UserDefaultCodable("Settings.danmuStrokeAlpha", defaultValue: .alpha_08)
    static var danmuStrokeAlpha: DanmuStrokeAlpha

    @UserDefaultCodable("Search.histories", defaultValue: [])
    static var searchHistories: [String]
}

extension Settings {
    static func addHistory(_ query: String, limitSize: Int = 6) {
        if query.isEmpty {
            return
        }

        var histories = Settings.searchHistories
        if histories.first == query {
            return
        }

        if let i = histories.firstIndex(of: query) {
            histories.remove(at: i)
        }

        histories.insert(query, at: 0)
        if histories.count > limitSize {
            histories.removeLast()
        }
        Settings.searchHistories = histories
    }

    static func clearHistory() {
        Settings.searchHistories = []
    }
}

struct MediaQuality {
    var qn: Int
    var fnval: Int
}

enum SponsorBlockType: String, Codable, CaseIterable {
    case none
    case jump
    case tip

    var title: String {
        switch self {
        case .none:
            return "关"
        case .jump:
            return "自动跳过"
        case .tip:
            return "手动跳过"
        }
    }
}

enum DanmuArea: Codable, CaseIterable {
    case style_75
    case style_50
    case style_25
    case style_0
}

enum DanmuSize: String, Codable, CaseIterable {
    case size_25
    case size_31
    case size_36
    case size_42
    case size_48
    case size_57

    var title: String {
        return "\(Int(size)) pt"
    }

    var size: CGFloat {
        switch self {
        case .size_25:
            return 25
        case .size_31:
            return 31
        case .size_36:
            return 36
        case .size_42:
            return 42
        case .size_48:
            return 48
        case .size_57:
            return 57
        }
    }
}

enum DanmuAlpha: Double, Codable, CaseIterable {
    case alpha_03 = 0.3
    case alpha_04 = 0.4
    case alpha_05 = 0.5
    case alpha_06 = 0.6
    case alpha_07 = 0.7
    case alpha_08 = 0.8
    case alpha_09 = 0.9
    case alpha_10 = 1.0

    var title: String {
        return String(format: "%.1f", rawValue)
    }
}

enum DanmuStrokeWidth: Double, Codable, CaseIterable {
    case width_0 = 0.0
    case width_05 = 0.5
    case width_10 = 1.0
    case width_15 = 1.5
    case width_20 = 2.0

    var title: String {
        return String(format: "%.1f", rawValue)
    }
}

enum DanmuStrokeAlpha: Double, Codable, CaseIterable {
    case alpha_00 = 0.0
    case alpha_01 = 0.1
    case alpha_02 = 0.2
    case alpha_03 = 0.3
    case alpha_04 = 0.4
    case alpha_05 = 0.5
    case alpha_06 = 0.6
    case alpha_07 = 0.7
    case alpha_08 = 0.8
    case alpha_09 = 0.9
    case alpha_10 = 1.0

    var title: String {
        return String(format: "%.1f", rawValue)
    }
}

extension DanmuArea {
    var title: String {
        switch self {
        case .style_75:
            return "3/4屏"
        case .style_50:
            return "半屏"
        case .style_25:
            return "1/4屏"
        case .style_0:
            return "不限制"
        }
    }

    var percent: CGFloat {
        switch self {
        case .style_75:
            return 0.75
        case .style_50:
            return 0.5
        case .style_25:
            return 0.25
        case .style_0:
            return 1
        }
    }
}

enum FeaturedDurationLimit: Codable, CaseIterable, Equatable {
    case minutes3
    case minutes5
    case minutes10
    case minutes15
    case unlimited
}

extension FeaturedDurationLimit {
    var title: String {
        switch self {
        case .minutes3:
            return "3 分钟"
        case .minutes5:
            return "5 分钟"
        case .minutes10:
            return "10 分钟"
        case .minutes15:
            return "15 分钟"
        case .unlimited:
            return "不限"
        }
    }

    var maxDuration: Int? {
        switch self {
        case .minutes3:
            return 3 * 60
        case .minutes5:
            return 5 * 60
        case .minutes10:
            return 10 * 60
        case .minutes15:
            return 15 * 60
        case .unlimited:
            return nil
        }
    }
}

enum MediaQualityEnum: Codable, CaseIterable {
    case quality_auto_highest
    case quality_hdr_dolby
    case quality_hdr
    case quality_2160p
    case quality_1080p
    case quality_1080p_plus
    case quality_1080p_std
    case quality_720p
}

extension MediaQualityEnum {
    var desp: String {
        switch self {
        case .quality_auto_highest:
            return "最高画质 (自动最高)"
        case .quality_hdr_dolby:
            return "杜比视界 / 4K HDR"
        case .quality_hdr:
            return "HDR 真彩"
        case .quality_2160p:
            return "4K 超清"
        case .quality_1080p:
            return "1080P 60帧"
        case .quality_1080p_plus:
            return "1080P 高码率"
        case .quality_1080p_std:
            return "1080P 高清"
        case .quality_720p:
            return "720P 流畅"
        }
    }

    var qn: Int {
        switch self {
        case .quality_auto_highest:
            return 127
        case .quality_hdr_dolby:
            return 126
        case .quality_hdr:
            return 125
        case .quality_2160p:
            return 120
        case .quality_1080p:
            return 116
        case .quality_1080p_plus:
            return 112
        case .quality_1080p_std:
            return 80
        case .quality_720p:
            return 64
        }
    }

    var fnval: Int {
        switch self {
        case .quality_auto_highest, .quality_hdr_dolby, .quality_hdr:
            return 976
        case .quality_2160p:
            return 144
        case .quality_1080p, .quality_1080p_plus, .quality_1080p_std, .quality_720p:
            return 16
        }
    }
}

final class LocalWatchProgressStore {
    static let shared = LocalWatchProgressStore()

    struct Entry: Codable {
        var seconds: Int
        var duration: Int
        var updatedAt: TimeInterval
        var completed: Bool
    }

    private let storageKey = "LocalWatchProgress.v1"
    private let maxEntries = 300
    private let freshWindowSeconds: TimeInterval = 900
    private let lock = NSLock()
    private let persistQueue = DispatchQueue(label: "com.bilibililive.watchprogress.persist", qos: .utility)
    private var entries: [String: Entry]

    private init() {
        if let data = UserDefaults.standard.data(forKey: storageKey),
           let decoded = try? JSONDecoder().decode([String: Entry].self, from: data)
        {
            entries = decoded
        } else {
            entries = [:]
        }
    }

    func record(cid: Int, seconds: Int, duration: Int) {
        guard cid > 0 else { return }
        let now = Date().timeIntervalSince1970
        let entry: Entry
        if duration > 10 && duration - seconds <= 5 {
            entry = Entry(seconds: 0, duration: duration, updatedAt: now, completed: true)
        } else if seconds >= 3 {
            entry = Entry(seconds: seconds, duration: duration, updatedAt: now, completed: false)
        } else {
            return
        }
        save(entry: entry, forCid: cid)
    }

    func markCompleted(cid: Int, duration: Int) {
        guard cid > 0 else { return }
        let entry = Entry(seconds: 0, duration: duration, updatedAt: Date().timeIntervalSince1970, completed: true)
        save(entry: entry, forCid: cid)
    }

    func entry(forCid cid: Int) -> Entry? {
        guard cid > 0 else { return nil }
        let key = String(cid)
        lock.lock()
        defer { lock.unlock() }
        return entries[key]
    }

    func resolvedResumeSeconds(cid: Int, serverCid: Int, serverSeconds: Int, duration: Int) -> Int? {
        guard Settings.continuePlay, cid > 0 else { return nil }
        let now = Date().timeIntervalSince1970
        let local = entry(forCid: cid)

        if let local, now - local.updatedAt <= freshWindowSeconds {
            if local.completed {
                return nil
            }
            if local.seconds > 2, duration <= 0 || duration - local.seconds > 5 {
                return local.seconds
            }
        }

        if serverCid == cid, serverSeconds > 2, duration <= 0 || duration - serverSeconds > 5 {
            return serverSeconds
        }

        if let local, !local.completed, local.seconds > 2, duration <= 0 || duration - local.seconds > 5 {
            return local.seconds
        }

        return nil
    }

    private func save(entry: Entry, forCid cid: Int) {
        let key = String(cid)
        let snapshot: [String: Entry]
        lock.lock()
        entries[key] = entry
        if entries.count > maxEntries {
            let sortedKeys = entries.sorted { $0.value.updatedAt > $1.value.updatedAt }.prefix(maxEntries).map(\.key)
            let keep = Set(sortedKeys)
            entries = entries.filter { keep.contains($0.key) }
        }
        snapshot = entries
        lock.unlock()

        persistQueue.async { [storageKey] in
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            UserDefaults.standard.set(data, forKey: storageKey)
        }
    }
}
