//
//  VideoDanmuProvider.swift
//  BilibiliLive
//
//  Created by yicheng on 2022/8/19.
//

import Alamofire
import Combine
import Foundation
import SwiftyXMLParser
import UIKit

struct Danmu: Codable {
    var text: String
    var time: TimeInterval
    var mode: Int32 = 1
    var fontSize: Int32 = 25
    var color: UInt32 = 16_777_215
    var isUp: Bool = false
    var aiLevel: Int32 = 0

    init(dm: DanmakuElem) {
        text = dm.content
        time = TimeInterval(dm.progress) / 1000.0
        mode = dm.mode
        fontSize = dm.fontsize
        color = dm.color
        aiLevel = dm.weight
    }

    init(upDm dm: CommandDm) {
        text = dm.content
        time = TimeInterval(dm.progress) / 1000.0
        isUp = true
    }
}

class VideoDanmuProvider: DanmuProviderProtocol {
    // Playback time callbacks and asynchronous initial/segment requests can overlap.
    private let stateLock = NSRecursiveLock()
    private var videoGeneration = 0
    private var cid: Int?
    private let enableDanmuFilter: Bool
    private let enableDanmuRemoveDup: Bool
    let observerPlayerTime: Bool = true
    let onSendTextModel = PassthroughSubject<DanmakuTextCellModel, Never>()
    let onSendTextModels: PassthroughSubject<[DanmakuTextCellModel], Never>? =
        PassthroughSubject<[DanmakuTextCellModel], Never>()

    var onShowDanmu: ((DanmakuTextCellModel) -> Void)?

    private var upDanmus = [Danmu]()
    private var segmentDanmus = [Int: [Danmu]]()
    // A seek can evict and request the same segment before its old reply arrives.
    private var segmentStatuses = [Int: UUID]()
    private var segmentTasks = [Int: Task<Void, Never>]()

    private var lastTime: TimeInterval = 0
    private var lastSegmentIdx: Int = 0
    private var upDanmuIdx: Int = 0
    private var danmuIdx: Int = 0

    private let segmentDuration = 60 * 6
    private func getSegmentIdx(time: TimeInterval) -> Int { Int(time) / segmentDuration + 1 }

    init(enableDanmuFilter: Bool, enableDanmuRemoveDup: Bool) {
        self.enableDanmuFilter = enableDanmuFilter
        self.enableDanmuRemoveDup = enableDanmuRemoveDup
    }

    deinit {
        segmentTasks.values.forEach { $0.cancel() }
    }

    func initVideo(cid id: Int, startPos: Int) async {
        prepareVideo(cid: id, startPos: startPos)
        await loadInitialDanmu(startPos: startPos)
    }

    func prepareVideo(cid id: Int, startPos: Int) {
        stateLock.withLock {
            videoGeneration += 1
            cid = id
            upDanmus.removeAll()
            segmentTasks.values.forEach { $0.cancel() }
            segmentTasks.removeAll()
            segmentDanmus.removeAll(keepingCapacity: true)
            segmentStatuses.removeAll(keepingCapacity: true)
            lastTime = 0
            lastSegmentIdx = 0
            upDanmuIdx = 0
            danmuIdx = 0
            // Reserve before the loading task starts so early time callbacks do
            // not send a duplicate request for the initial segment.
            segmentStatuses[max(0, startPos) / segmentDuration + 1] = UUID()
        }
    }

    func loadInitialDanmu(startPos: Int) async {
        guard !Task.isCancelled else { return }
        let idx = max(0, startPos) / segmentDuration + 1
        let context = stateLock.withLock { (cid: cid, id: segmentStatuses[idx], generation: videoGeneration) }
        guard let cid = context.cid else { return }
        async let view: () = fetchDanmuView(cid: cid, generation: context.generation)
        if let requestID = context.id {
            let reply = await VideoDanmuProvider.fetchDanmuList(cid: cid, idx: idx)
            receiveDanmuList(reply, idx: idx, requestID: requestID)
        }
        await view
    }

    private func fetchDanmuView(cid: Int, generation: Int) async {
        var reply: DmWebViewReply
        do {
            reply = try await WebRequest.requestDanmuWebView(cid: cid)
        } catch let err {
            Logger.warn("[dm] cid:\(cid) requestDanmuWebView error: \(err)")
            return
        }

        var dms = reply.commandDms
            .filter { $0.command == "#UP#" }
            .map { Danmu(upDm: $0) }
        dms.sort { $0.time < $1.time }
        stateLock.withLock {
            guard !Task.isCancelled, videoGeneration == generation else { return }
            upDanmus = dms
        }

        Logger.debug("[dm] cid:\(cid) up danmu cnt: \(dms.count)")
    }

    private static func fetchDanmuList(cid: Int, idx: Int) async -> DmSegMobileReply? {
        guard !Task.isCancelled else { return nil }
        do {
            return try await WebRequest.requestDanmuList(cid: cid, segmentIdx: idx)
        } catch {
            if !Task.isCancelled {
                Logger.warn("[dm] cid:\(cid) sidx:\(idx) requestDanmuList error: \(error)")
            }
            return nil
        }
    }

    private func receiveDanmuList(_ reply: DmSegMobileReply?, idx: Int, requestID: UUID) {
        defer {
            stateLock.withLock {
                guard segmentStatuses[idx] == requestID else { return }
                segmentTasks[idx] = nil
                if segmentDanmus[idx] == nil { segmentStatuses[idx] = nil }
            }
        }
        guard let reply, !Task.isCancelled, stateLock.withLock({ segmentStatuses[idx] == requestID }) else { return }
        var dms = reply.elems
            .filter { $0.mode <= 5 && $0.content.utf8.count <= 4096 }

        if enableDanmuRemoveDup {
            var set = Set<String>()
            dms = dms.filter { set.insert($0.content).inserted }
        }

        if enableDanmuFilter {
            dms = dms.filter {
                VideoDanmuFilter.shared.accept($0.content)
            }
        }

        var models = dms
            .map { Danmu(dm: $0) }
        models.sort { $0.time < $1.time }
        stateLock.withLock {
            guard !Task.isCancelled, segmentStatuses[idx] == requestID, let cid else { return }
            segmentDanmus[idx] = models
            Logger.debug("[dm] cid:\(cid) sidx:\(idx) danmu cnt: \(dms.count)")
        }
    }

    private let advancedDuration = 30 // 提前x秒加载下段弹幕
    private func fetchMoreDanmuInBackground(time: TimeInterval) {
        func fetchDanmuInBackground(_ idx: Int) {
            guard let cid else { return }
            let requestID = UUID()
            segmentStatuses[idx] = requestID
            segmentTasks[idx] = Task.detached(priority: .utility) { [weak self] in
                let reply = await VideoDanmuProvider.fetchDanmuList(cid: cid, idx: idx)
                self?.receiveDanmuList(reply, idx: idx, requestID: requestID)
            }
            Logger.debug("[dm] cid:\(cid) time:\(Int(time)) fetching sidx:\(idx)")
        }

        let sidx = getSegmentIdx(time: time)

        for idx in segmentStatuses.keys.filter({ $0 < sidx - 1 || $0 > sidx + 1 }) {
            segmentTasks.removeValue(forKey: idx)?.cancel()
            segmentStatuses[idx] = nil
            segmentDanmus[idx] = nil
        }
        if segmentStatuses[sidx] == nil {
            fetchDanmuInBackground(sidx)
        }

        if sidx > 1, segmentStatuses[sidx - 1] == nil,
           Int(time) % segmentDuration < advancedDuration
        {
            fetchDanmuInBackground(sidx - 1)
        }

        if segmentStatuses[sidx + 1] == nil,
           segmentDuration - Int(time) % segmentDuration < advancedDuration
        {
            fetchDanmuInBackground(sidx + 1)
        }
    }

    func playerTimeChange(time: TimeInterval) {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard cid != nil, time.isFinite, time >= 0, time < Double(Int.max) else { return }

        fetchMoreDanmuInBackground(time: time)
        let sidx = getSegmentIdx(time: time)
        guard let dms = segmentDanmus[sidx] else { return }

        let diff = time - lastTime
        if diff > 2.5 || diff < 0 {
            let resyncTime = max(0, time - 0.5)
            danmuIdx = dms.firstIndex(where: { $0.time >= resyncTime }) ?? dms.count
            upDanmuIdx = upDanmus.firstIndex(where: { $0.time >= resyncTime }) ?? upDanmus.count
        } else if sidx == lastSegmentIdx + 1 {
            danmuIdx = 0
        }
        lastTime = time
        lastSegmentIdx = sidx

        let maxDanmuPerTick = 8
        var models = [DanmakuTextCellModel]()
        while upDanmuIdx < upDanmus.count {
            let dm = upDanmus[upDanmuIdx]
            guard dm.time < time else { break }
            upDanmuIdx += 1
            guard models.count < maxDanmuPerTick else { continue }
            models.append(DanmakuTextCellModel(dm: dm))
        }

        let aiLevel = Settings.danmuAILevel
        while danmuIdx < dms.count {
            let dm = dms[danmuIdx]
            guard dm.time < time else { break }
            danmuIdx += 1
            guard dm.aiLevel >= aiLevel, models.count < maxDanmuPerTick else { continue }
            models.append(DanmakuTextCellModel(dm: dm))
        }
        if !models.isEmpty {
            if let onShowDanmu { models.forEach(onShowDanmu) }
            onSendTextModels?.send(models)
        }
    }
}
