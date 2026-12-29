//
//  LiveDanMuProvider.swift
//  BilibiliLive
//
//  Created by Etan on 2021/3/28.
//

import Combine
import Foundation
@_spi(WebSocket) import Alamofire
import SwiftyJSON

class LiveDanMuProvider: DanmuProviderProtocol {
    let observerPlayerTime = false
    let enableDanmuRemoveDup: Bool
    var onSendTextModel = PassthroughSubject<DanmakuTextCellModel, Never>()

    private var websocket: WebSocketRequest?
    private var heartBeatTimer: Timer?
    private let roomID: Int
    private var token = ""
    private var danmuSet = Set<String>()
    private var dedupWindowStart: TimeInterval = 0
    private var generation = UUID()
    private var queuedBytes = 0
    private let parseQueue = DispatchQueue(label: "LiveDanMuProvider.parse", qos: .userInitiated)
    private var throttleWindowStart: TimeInterval = 0
    private var throttleEmittedCount = 0
    private let maxNormalDanmuPerSecond = 24
    private let brotliDcompressor = BrotliDecompressor()
    var historyStore: LiveDanmuHistoryStore?

    init(roomID: Int, removeDup: Bool) {
        self.roomID = roomID
        enableDanmuRemoveDup = removeDup
    }

    deinit {
        heartBeatTimer?.invalidate()
        websocket?.close(sending: .normalClosure)
    }

    func playerTimeChange(time: TimeInterval) {}

    @MainActor func start() async throws {
        try Task.checkCancellation()
        stop()
        let session = generation
        let info = try await WebRequest.requestDanmuServerInfo(roomID: roomID)
        try Task.checkCancellation()
        guard session == generation else { return }
        guard let server = info.host_list.first(where: { !$0.host.isEmpty && (1...65535).contains($0.wss_port) }) else {
            Logger.info("Get room server info Fail")
            return
        }
        Logger.info("Get room server info \(server.host):\(server.wss_port)")
        token = info.token
        var afheaders = HTTPHeaders()
        afheaders.add(.userAgent(Keys.userAgent))
        afheaders.add(HTTPHeader(name: "Referer", value: Keys.referer))

        websocket = AF.webSocketRequest(to: "wss://\(server.host):\(server.wss_port)/sub", headers: afheaders).streamMessageEvents { [weak self] event in
            MainActor.callSafely { [weak self] in
                guard let self, self.generation == session else { return }
                self.handleWebsocketEvent(event: event)
            }
        }
    }

    @MainActor func stop() {
        generation = UUID()
        heartBeatTimer?.invalidate()
        heartBeatTimer = nil
        websocket?.close(sending: .normalClosure)
        websocket = nil
        token = ""
        queuedBytes = 0
        throttleEmittedCount = 0
        dedupWindowStart = ProcessInfo.processInfo.systemUptime
        danmuSet.removeAll()
        historyStore?.saveNow()
    }

    private func setupHeartBeat() {
        heartBeatTimer?.invalidate()
        heartBeatTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true, block: { [weak self] _ in
            self?.sendHeartBeat()
        })
        sendHeartBeat()
    }

    private func getHeartbeatPackage() -> Data {
        let data = Data("[object Object]".utf8)
        let header = LiveWSHeader.encode(operatorType: .heartBeat, data: data)
        return header
    }

    @objc private func sendHeartBeat() {
        websocket?.send(.data(getHeartbeatPackage()), completionHandler: { _ in })
    }

    private func sendJoinLiveRoom() {
        let mid = ApiRequest.getToken()?.mid ?? 0
        let package = AuthPackage(uid: mid, roomid: roomID, buvid: CookieHandler.shared.buvid3(), key: token)
        let data = LiveWSHeader.encode(operatorType: .auth, data: package.encode())
        websocket?.send(.data(data), completionHandler: { _ in })
    }
}

// MARK: Data parse

extension LiveDanMuProvider {
    private struct Message {
        let text: String
        let history: LiveDanmuHistoryItem?
    }

    // Keep decompression and JSON decoding off the render thread. Only the main queue
    // mutates connection state, deduplication windows and the observable history.
    private func enqueue(_ data: Data) {
        let cost = max(64 * 1024, data.count)
        guard !data.isEmpty, cost <= 4 * 1024 * 1024 - queuedBytes else { return }
        queuedBytes += cost
        let session = generation
        let decoder = brotliDcompressor
        parseQueue.async { [weak self] in
            guard self != nil else { return }
            var budget = 4 * 1024 * 1024
            var messages = [Message]()
            Self.parseData(data, decoder: decoder, depth: 0, budget: &budget, messages: &messages)
            DispatchQueue.main.async { [weak self, messages] in
                guard let self, session == self.generation else { return }
                self.queuedBytes -= cost
                for message in messages {
                    if let history = message.history { self.historyStore?.append(history) }
                    self.sendText(message.text, pinned: message.history?.isSuperChat == true)
                }
            }
        }
    }

    private static func parseData(_ data: Data, decoder: BrotliDecompressor, depth: Int,
                                  budget: inout Int, messages: inout [Message]) {
        guard depth <= 2, data.count <= budget else { return }
        budget -= data.count
        var offset = data.startIndex
        while let header = LiveWSHeader.decode(data: data, at: offset) {
            let size = Int(header.size)
            let start = Int(header.headerSize)
            guard start >= MemoryLayout<LiveWSHeader>.size, size >= start, size <= data.endIndex - offset else { return }
            let content = data[(offset + start)..<(offset + size)]
            offset += size
            guard header.operatorType == OperatorType.normal.rawValue, !content.isEmpty else { continue }
            if header.protocolType == 3 {
                guard depth < 2, budget > 0,
                      let decoded = decoder.decompressed(compressed: content) else { continue }
                parseData(decoded, decoder: decoder, depth: depth + 1, budget: &budget, messages: &messages)
            } else {
                parseNormalData(content, messages: &messages)
            }
        }
    }

    private static func parseNormalData(_ data: Data, messages: inout [Message]) {
        let parts: [Data] = data.split(maxSplits: 1024, whereSeparator: { $0 < 0x20 })
        for part in parts {
            guard let json = try? JSON(data: part) else { continue }
            switch json["cmd"].stringValue {
            case "DANMU_MSG":
                if let item = LiveDanmuHistoryItem(danmuMsgInfo: json["info"]) {
                    messages.append(Message(text: item.text, history: item))
                }
            case "DM_INTERACTION":
                guard let value = json["data"]["data"].string else { continue }
                for combo in JSON(parseJSON: value)["combo"].arrayValue {
                    if let text = combo["content"].string {
                        messages.append(Message(text: text, history: nil))
                    }
                }
            case "SUPER_CHAT_MESSAGE":
                if let item = LiveDanmuHistoryItem(superChat: json["data"]) {
                    messages.append(Message(text: item.text, history: item))
                }
            default:
                break
            }
        }
    }

    private func sendText(_ text: String, pinned: Bool) {
        guard !text.isEmpty, text.utf8.count <= 4096 else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if enableDanmuRemoveDup {
            if now - dedupWindowStart >= 60 || danmuSet.count >= 2048 {
                dedupWindowStart = now
                danmuSet.removeAll(keepingCapacity: true)
            }
            guard danmuSet.insert(text).inserted else { return }
        }
        if !pinned {
            if now - throttleWindowStart >= 1 {
                throttleWindowStart = now
                throttleEmittedCount = 0
            }
            guard throttleEmittedCount < maxNormalDanmuPerSecond else { return }
            throttleEmittedCount += 1
        }
        // Constructing the model measures the text and allocates fonts.
        let model = DanmakuTextCellModel(str: text)
        if pinned {
            model.type = .top
            model.displayTime = 60
        }
        onSendTextModel.send(model)
    }
}

// MARK: WebSocketDelegate

extension LiveDanMuProvider {
    @MainActor private func handleWebsocketEvent(event: WebSocketRequest.Event<URLSessionWebSocketTask.Message, Never>) {
        switch event.kind {
        case .connected:
            sendJoinLiveRoom()
            setupHeartBeat()
        case let .receivedMessage(message):
            if case let .data(data) = message {
                enqueue(data)
            }
        default:
            // Raw message streams have no serializer errors. The remaining
            // events are disconnect and completion (including network failure).
            stop()
        }
    }
}

private struct LiveWSHeader {
    var size: UInt32
    var headerSize: UInt16 = .init(UInt16(16).bigEndian)
    var protocolType: UInt16 = .init(UInt16(1).bigEndian)
    var operatorType: UInt32
    var sequence: UInt32 = .init(UInt32(1).bigEndian)

    static func encode(operatorType: OperatorType, data: Data) -> Data {
        guard data.count <= Int(UInt32.max) - MemoryLayout<LiveWSHeader>.size else { return Data() }
        let size = UInt32(data.count + MemoryLayout<LiveWSHeader>.size)
        let header = LiveWSHeader(size: size.bigEndian, operatorType: operatorType.value)
        var headerData = withUnsafePointer(to: header) { p in
            return Data(bytes: p, count: MemoryLayout<LiveWSHeader>.size)
        }
        headerData.append(data)
        return headerData
    }

    static func decode(data: Data, at offset: Int) -> LiveWSHeader? {
        let size = MemoryLayout<LiveWSHeader>.size
        guard offset >= data.startIndex, data.endIndex - offset >= size else { return nil }
        var header = LiveWSHeader(size: 0, operatorType: 0)
        withUnsafeMutableBytes(of: &header) { bytes in
            _ = data.copyBytes(to: bytes, from: offset..<(offset + size))
        }
        header.headerSize = header.headerSize.bigEndian
        header.protocolType = header.protocolType.bigEndian
        header.operatorType = header.operatorType.bigEndian
        header.sequence = header.sequence.bigEndian
        header.size = header.size.bigEndian
        return header
    }
}

private enum OperatorType: UInt32 {
    case heartBeat = 2
    case heaerBeatReply = 3
    case normal = 5
    case auth = 7
    case authReply = 8

    var value: UInt32 { rawValue.bigEndian }
}

private struct AuthPackage: Encodable {
    let uid: Int
    let roomid: Int
    let protover = 3
    let buvid: String
    let platform = "web"
    let type = 2
    let key: String

    func encode() -> Data {
        (try? JSONEncoder().encode(self)) ?? Data()
    }
}

extension WebRequest.EndPoint {
    static let getDanmuInfo = "https://api.live.bilibili.com/xlive/web-room/v1/index/getDanmuInfo"
}

extension WebRequest {
    struct DanmuServerInfo: Codable {
        struct Host: Codable {
            let host: String
            let port: Int
            let wss_port: Int
            let ws_port: Int
        }

        let token: String
        let host_list: [Host]
    }

    static func requestDanmuServerInfo(roomID: Int) async throws -> DanmuServerInfo {
        let resp: DanmuServerInfo = try await request(url: EndPoint.getDanmuInfo, parameters: ["id": roomID])
        return resp
    }
}
