//
//  NVASocket.swift
//  BilibiliLive
//
//  Created by yicheng on 2022/11/25.
//

import Foundation
import Swifter
import SwiftyJSON

public func nvasocket(
    uuid: String,
    didConnect: ((NVASession) -> Void)? = nil,
    didDisconnect: ((NVASession) -> Void)? = nil,
    processor: ((NVASession, NVASession.NVAFrame) -> Void)? = nil
) -> ((HttpRequest) -> HttpResponse) {
    return { request in
        guard request.method == "SETUP", let connectSession = request.headers["session"] else {
            return .badRequest(.text("No setup"))
        }

        let protocolSessionClosure: ((Socket) -> Void) = { socket in
            let session = NVASession(socket)
            didConnect?(session)
            defer {
                session.close()
                didDisconnect?(session)
            }
            do {
                while true {
                    let frame = try session.readFrame()
                    if frame.isCommand && frame.paramCount >= 2 {
                        processor?(session, frame)
                    }
                }
            } catch {
                Logger.debug("NVA connection ended")
            }
        }
        let header = ["Session": connectSession,
                      "NvaVersion": "1",
                      "Connection": "Keep-Alive",
                      "UUID": uuid,
                      "User-Agent": "Linux/3.0.0 UPnP/1.0 Platinum/1.0.5.13"]
        return HttpResponse.rawProtocol(200, "OK", header, "NVA", protocolSessionClosure)
    }
}

public class NVASession: Hashable, Equatable {
    public static func == (lhs: NVASession, rhs: NVASession) -> Bool {
        lhs === rhs
    }

    private enum FrameError: Error {
        case malformed, closed
    }

    private let stateLock = NSLock()
    private let socketQueue = DispatchQueue(label: "nva-socket")
    private var currentVersion: UInt32 = 1
    private var pendingWrites = 0
    private var closed = false
    private static let maxBodyLength = 1024 * 1024

    public struct NVAFrame {
        // e0
        var isCommand = false
        var paramCount: Int = 0 // 2 or 3  0 menans ping
        var number: UInt32 = 0
        var version = 0x01
        var commandLength: UInt8 = 0
        var command: String = ""
        var actionLength: UInt8 = 0
        var action: String = ""
        var bodyLength: UInt32 = 0
        var body: String = ""
    }

    private func readUInt32() throws -> UInt32 {
        let bytes = try socket.read(length: 4)
        guard bytes.count == 4 else { throw FrameError.malformed }
        return bytes.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    }

    private func readText(length: Int) throws -> String {
        guard length <= Self.maxBodyLength else { throw FrameError.malformed }
        guard length > 0 else { return "" }
        let bytes = try socket.read(length: length)
        guard bytes.count == length, let text = String(bytes: bytes, encoding: .utf8) else {
            throw FrameError.malformed
        }
        return text
    }

    func readFrame() throws -> NVAFrame {
        var frame = NVAFrame()
        let fst = try socket.read()
        frame.isCommand = fst == 0xe0
        frame.paramCount = try Int(socket.read())
        let version = try readUInt32()
        frame.version = Int(version)
        guard frame.paramCount <= 3 else { throw FrameError.malformed }

        if frame.paramCount > 0 {
            if frame.isCommand {
                _ = try socket.read() // command marker
                frame.commandLength = try socket.read()
                frame.command = try readText(length: Int(frame.commandLength))
                if frame.paramCount >= 2 {
                    frame.actionLength = try socket.read()
                    frame.action = try readText(length: Int(frame.actionLength))
                }
            } else if fst != 0xc0 || frame.paramCount != 1 {
                throw FrameError.malformed
            }
            // A reply carries a length-prefixed body only, without command/action.
            if !frame.isCommand || frame.paramCount == 3 {
                frame.bodyLength = try readUInt32()
                frame.body = try readText(length: Int(frame.bodyLength))
            }
        }

        stateLock.lock()
        defer { stateLock.unlock() }
        guard !closed else { throw FrameError.closed }
        currentVersion = version
        return frame
    }

    private func send(_ type: UInt8, count: UInt8, payload: Data = Data()) {
        stateLock.lock()
        guard !closed else {
            stateLock.unlock()
            return
        }
        // A stalled peer must not keep accumulating playback updates.
        guard pendingWrites < 64 else {
            stateLock.unlock()
            close()
            return
        }
        pendingWrites += 1
        currentVersion &+= 1
        let sequence = currentVersion
        socketQueue.async { [weak self] in
            guard let self else { return }
            self.stateLock.lock()
            self.pendingWrites -= 1
            let canWrite = !self.closed
            self.stateLock.unlock()
            guard canWrite else { return }
            var data = Data([type, count])
            data.append(contentsOf: sequence.toUInt8s)
            data.append(payload)
            do {
                try self.socket.writeData(data)
            } catch {
                self.close()
            }
        }
        stateLock.unlock()
    }

    func sendReply(content: [String: Any]) {
        guard let str = try? JSON(content).rawData(), str.count <= Self.maxBodyLength else { return }
        var data = Data(UInt32(str.count).toUInt8s)
        data.append(str)
        send(0xc0, count: 1, payload: data)
    }

    func sendPing() {
        send(0xe4, count: 0)
    }

    func sendCommand(action: String, content: [String: Any]) {
        guard let str = try? JSON(content).rawData(), str.count <= Self.maxBodyLength,
              let actionData = action.data(using: .ascii), let actionSize = UInt8(exactly: actionData.count) else { return }
        let length = UInt32(str.count)
        var arr = Data()
        let command = Data("Command".utf8)
        arr.append(0x01)
        arr.append(UInt8(command.count))
        arr.append(command)
        arr.append(actionSize)
        arr.append(actionData)

        arr.append(contentsOf: length.toUInt8s)
        arr.append(str)
        send(0xe0, count: 3, payload: arr)
    }

    func sendEmpty() {
        send(0xc0, count: 0)
    }

    private let socket: Socket

    init(_ socket: Socket) {
        self.socket = socket
    }

    fileprivate func close() {
        stateLock.lock()
        let shouldClose = !closed
        closed = true
        stateLock.unlock()
        if shouldClose { socket.close() }
    }

    deinit { close() }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(ObjectIdentifier(self))
    }
}
