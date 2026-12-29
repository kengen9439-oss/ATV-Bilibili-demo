//
//  BiliBiliUpnpDMR.swift
//  BilibiliLive
//
//  Created by yicheng on 2022/11/25.
//

import CocoaAsyncSocket
import CoreMedia
import Foundation
import Swifter
import SwiftyJSON
import UIKit

class BiliBiliUpnpDMR: NSObject {
    static let shared = BiliBiliUpnpDMR()

    private let ssdpHost = "239.255.255.250"
    private let ssdpPort: UInt16 = 1900
    private let httpPort: in_port_t = 9958
    private let mockServerName = "Linux/3.0.0, UPnP/1.0, Platinum/1.0.5.13"

    private let udpQueue = DispatchQueue(label: "com.bilibili.upnp.udp")

    weak var currentPlugin: BUpnpPlugin?

    private var httpServer = HttpServer()
    private var connectedSockets = [GCDAsyncSocket]()
    @MainActor private var sessions = Set<NVASession>()
    private var configured = false

    // Socket, timer and discover timestamps are confined to udpQueue.
    private var udp: GCDAsyncUdpSocket?
    private var ip: String?
    private var broadcastTimer: DispatchSourceTimer?
    private var lastDiscoverReplyByIP = [String: TimeInterval]()

    private lazy var serverInfo: String = {
        let content = Bundle.main.url(forResource: "DLNAInfo", withExtension: "xml")
            .flatMap { try? String(contentsOf: $0) } ?? ""
        return content.replacingOccurrences(of: "{{UUID}}", with: bUuid)
    }()

    private lazy var nirvanaControl: String = {
        Bundle.main.url(forResource: "NirvanaControl", withExtension: "xml")
            .flatMap { try? String(contentsOf: $0) } ?? ""
    }()

    private lazy var avTransportScpd: String = {
        Bundle.main.url(forResource: "AvTransportScpd", withExtension: "xml")
            .flatMap { try? String(contentsOf: $0) } ?? ""
    }()

    private lazy var bUuid: String = {
        if Settings.uuid.count > 0 {
            return Settings.uuid
        }
        let letters = "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"
        var randomString = ""
        for _ in 0..<35 {
            let rand = arc4random_uniform(36)
            let nextChar = letters[letters.index(letters.startIndex, offsetBy: Int(rand))]
            randomString.append(nextChar)
        }
        Settings.uuid = randomString
        return randomString
    }()

    override private init() { super.init() }
    func start() {
        if !configured {
            configure()
            configured = true
        }
        startIfNeed()
    }

    private func configure() {
        NotificationCenter.default.addObserver(self, selector: #selector(didEnterBackground), name: UIApplication.didEnterBackgroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(willEnterForeground), name: UIApplication.willEnterForegroundNotification, object: nil)

        httpServer["/description.xml"] = { [weak self] req in
            Logger.debug("handel serverInfo")
            return HttpResponse.ok(.text(self?.serverInfo ?? ""))
        }

        httpServer["/projection"] = nvasocket(uuid: bUuid, didConnect: { [weak self] session in
            Logger.info("session connected \(session)")
            DispatchQueue.main.async {
                self?.sessions.insert(session)
            }
        }, didDisconnect: { [weak self] session in
            Logger.info("session disconnect \(session)")
            DispatchQueue.main.async {
                self?.sessions.remove(session)
            }
        }, processor: { [weak self] session, frame in
            DispatchQueue.main.async {
                self?.handleEvent(frame: frame, session: session)
            }
        })

        httpServer["/dlna/NirvanaControl.xml"] = {
            [weak self] req in
            Logger.debug("handle NirvanaControl")
            let txt = self?.nirvanaControl ?? ""
            return HttpResponse.ok(.text(txt))
        }

        httpServer.get["/dlna/AVTransport.xml"] = {
            [weak self] req in
            Logger.debug("handle AVTransport.xml")
            let txt = self?.avTransportScpd ?? ""
            return HttpResponse.ok(.text(txt))
        }

        httpServer.post["/AVTransport/action"] = {
            req in
            let str = String(data: Data(req.body), encoding: .utf8) ?? ""
            Logger.debug("handle AVTransport.xml")
            return HttpResponse.ok(.text(str))
        }

        httpServer["/AVTransport/event"] = {
            req in
            return HttpResponse.internalServerError(nil)
        }

        httpServer["/debug/log"] = {
            req in
            if let path = Logger.latestLogPath(),
               let str = try? String(contentsOf: URL(fileURLWithPath: path))
            {
                return HttpResponse.ok(.text(str))
            }
            return HttpResponse.internalServerError(nil)
        }
    }

    func stop() {
        udpQueue.sync {
            broadcastTimer?.cancel()
            broadcastTimer = nil
            udp?.close()
            udp = nil
            ip = nil
            lastDiscoverReplyByIP.removeAll()
        }
        httpServer.stop()
        Logger.info("dmr stopped")
    }

    @objc func didEnterBackground() {
        stop()
    }

    @objc func willEnterForeground() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            guard UIApplication.shared.applicationState != .background else { return }
            self.startIfNeed()
        }
    }

    private func startIfNeed() {
        stop()
        guard Settings.enableDLNA else { return }
        do {
            try httpServer.start(httpPort)
        } catch let err {
            httpServer.stop()
            Logger.warn("dmr start fail: \(err.localizedDescription).")
            return
        }

        udpQueue.async { [weak self] in
            guard let self else { return }
            ip = getIPAddress()
            udp = GCDAsyncUdpSocket(delegate: self, delegateQueue: udpQueue)
            guard let socket = udp else { return }
            try? socket.enableBroadcast(true)
            try? socket.enableReusePort(true)
            try? socket.bind(toPort: ssdpPort)
            try? socket.joinMulticastGroup(ssdpHost)
            try? socket.beginReceiving()

            let timer = DispatchSource.makeTimerSource(queue: udpQueue)
            timer.setEventHandler { [weak self, weak socket] in
                guard let self, let socket, socket === self.udp,
                      let data = self.getSSDPNotify()?.data(using: .utf8) else { return }
                socket.send(data, toHost: self.ssdpHost, port: self.ssdpPort, withTimeout: 1, tag: 0)
            }
            timer.schedule(deadline: .now(), repeating: .seconds(15), leeway: .milliseconds(500))
            broadcastTimer = timer
            timer.resume()
            Logger.info("dmr started, http: \(httpPort), ssdp: \(ssdpPort)")
        }
    }

    private func getIPAddress() -> String? {
        var address: String?
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        if getifaddrs(&ifaddr) == 0 {
            var ptr = ifaddr
            while ptr != nil {
                defer { ptr = ptr?.pointee.ifa_next }
                guard let interface = ptr?.pointee, let addr = interface.ifa_addr else { continue }
                let addrFamily = addr.pointee.sa_family
                if addrFamily == UInt8(AF_INET) {
                    let name = String(cString: interface.ifa_name)
                    if name == "en0" || name == "en1" || name == "en2" || name == "en3" || name == "en4" {
                        var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                        guard getnameinfo(addr, socklen_t(addr.pointee.sa_len), &hostname, socklen_t(hostname.count),
                                          nil, 0, NI_NUMERICHOST) == 0 else { continue }
                        address = String(cString: hostname)
                        if name == "en0" {
                            break
                        }
                    }
                }
            }
            freeifaddrs(ifaddr)
        }
        return address
    }

    private func getSSDPResp() -> String {
        guard let ip = ip ?? getIPAddress() else {
            Logger.debug("no ip")
            return ""
        }

        return """
        HTTP/1.1 200 OK
        LOCATION: http://\(ip):\(httpPort)/description.xml
        CACHE-CONTROL: max-age=30
        SERVER: \(mockServerName)
        EXT:
        BOOTID.UPNP.ORG: 1669443520
        CONFIGID.UPNP.ORG: 10177363
        USN: uuid:atvbilibili&\(bUuid)::upnp:rootdevice
        ST: upnp:rootdevice
        DATE: \(ssdpDateString())

        """
    }

    private func getSSDPNotify() -> String? {
        guard let ip = ip ?? getIPAddress() else {
            Logger.debug("no ip")
            return nil
        }
        let text = """
        NOTIFY * HTTP/1.1
        Host: \(ssdpHost):\(ssdpPort)
        Location: http://\(ip):9958/description.xml
        Cache-Control: max-age=30
        Server: \(mockServerName)
        NTS: ssdp:alive
        USN: uuid:\(bUuid)::urn:schemas-upnp-org:device:MediaRenderer:1
        NT: urn:schemas-upnp-org:device:MediaRenderer:1

        """
        return text
    }

    private func ssdpDateString() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(abbreviation: "GMT")
        formatter.dateFormat = "E, dd MMM yyyy HH:mm:ss 'GMT'"
        return formatter.string(from: Date())
    }

    @MainActor func handleEvent(frame: NVASession.NVAFrame, session: NVASession) {
        let topMost = UIViewController.topMostViewController()
        switch frame.action {
        case "GetVolume":
            session.sendReply(content: ["volume": 30])
        case "Play":
            handlePlay(json: JSON(parseJSON: frame.body))
            session.sendEmpty()
        case "Pause":
            currentPlugin?.pause()
            session.sendEmpty()
        case "Resume":
            currentPlugin?.resume()
            session.sendEmpty()
        case "SwitchDanmaku":
            let json = JSON(parseJSON: frame.body)
            Defaults.shared.showDanmu = json["open"].boolValue
            session.sendEmpty()
        case "Seek":
            let json = JSON(parseJSON: frame.body)
            currentPlugin?.seek(to: json["seekTs"].doubleValue)
            session.sendEmpty()
        case "Stop":
            (topMost as? CommonPlayerViewController)?.dismiss(animated: true)
            session.sendEmpty()
        case "PlayUrl":
            let json = JSON(parseJSON: frame.body)
            session.sendEmpty()
            guard let url = json["url"].url,
                  let extStr = URLComponents(string: url.absoluteString)?.queryItems?
                  .first(where: { $0.name == "nva_ext" })?.value
            else {
                Logger.warn("Invalid PlayUrl metadata")
                return
            }
            let ext = JSON(parseJSON: extStr)
            handlePlay(json: ext["content"])
        default:
            Logger.debug("action: \(frame.action)")
            session.sendEmpty()
        }
    }

    @MainActor func handlePlay(json: JSON) {
        let roomId = json["roomId"].stringValue
        if roomId.count > 0, let room = Int(roomId), room > 0 {
            playLive(roomID: room)
        } else {
            playVideo(json: json)
        }
    }

    enum PlayStatus: Int {
        case loading = 3
        case playing = 4
        case paused = 5
        case end = 6
        case stop = 7
    }

    @MainActor func sendStatus(status: PlayStatus) {
        Logger.debug("send status: \(status)")
        Array(sessions).forEach { $0.sendCommand(action: "OnPlayState", content: ["playState": status.rawValue]) }
    }

    @MainActor func sendProgress(duration: Int, current: Int) {
        Array(sessions).forEach { $0.sendCommand(action: "OnProgress", content: ["duration": duration, "position": current]) }
    }

    func sendVideoSwitch(aid: Int, cid: Int) {
        /* this might cause client disconnect for unkown reason
         let playItem = ["aid": aid, "cid": cid, "contentType": 0, "epId": 0, "seasonId": 0, "roomId": 0] as [String: Any]
         let mockQnDesc = ["curQn": 0,
                           "supportQnList": [
                               [
                                   "description": "",
                                   "displayDesc": "",
                                   "needLogin": false,
                                   "needVip": false,
                                   "quality": 0,
                                   "superscript": "",
                               ],
                           ],
                           "userDesireQn": 0] as [String: Any]
         let data = ["playItem": playItem, "qnDesc": mockQnDesc, "title": "null"] as [String: Any]
         Array(sessions).forEach { $0.sendCommand(action: "OnEpisodeSwitch", content: data) }
          */
    }
}

extension BiliBiliUpnpDMR {
    @MainActor func playLive(roomID: Int) {
        guard let presenter = UIViewController.topMostViewController(),
              presenter.viewIfLoaded?.window != nil, !presenter.isBeingDismissed,
              !presenter.isBeingPresented, presenter.presentedViewController == nil else { return }
        let player = LivePlayerViewController()
        player.room = LiveRoom(title: "", room_id: roomID, uname: "", area_v2_name: "", keyframe: nil, face: nil, cover_from_user: nil)
        presenter.present(player, animated: true)
    }

    @MainActor func playVideo(json: JSON) {
        let aid = json["aid"].intValue
        let cid = json["cid"].intValue
        let epid = json["epid"].intValue
        guard aid > 0 || epid > 0, let root = AppDelegate.shared.window?.rootViewController,
              let topMost = UIViewController.topMostViewController(), topMost.viewIfLoaded?.window != nil,
              !topMost.isBeingDismissed, !topMost.isBeingPresented else { return }

        let player: VideoDetailViewController
        if epid > 0 {
            player = VideoDetailViewController.create(epid: epid)
        } else {
            player = VideoDetailViewController.create(aid: aid, cid: cid)
        }
        if root.presentedViewController != nil {
            root.dismiss(animated: false) { [weak root] in
                guard let root, root === AppDelegate.shared.window?.rootViewController,
                      let presenter = UIViewController.topMostViewController(), presenter.viewIfLoaded?.window != nil else { return }
                player.present(from: presenter, direatlyEnterVideo: true)
            }
        } else {
            player.present(from: topMost, direatlyEnterVideo: true)
        }
    }
}

extension BiliBiliUpnpDMR: GCDAsyncUdpSocketDelegate {
    func udpSocket(_ sock: GCDAsyncUdpSocket, didReceive data: Data, fromAddress address: Data, withFilterContext filterContext: Any?) {
        guard sock === udp, String(data: data, encoding: .utf8)?.contains("ssdp:discover") == true else { return }
        var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        address.withUnsafeBytes { (pointer: UnsafeRawBufferPointer) in
            let sockaddrPtr = pointer.bindMemory(to: sockaddr.self)
            guard let unsafePtr = sockaddrPtr.baseAddress else { return }
            guard getnameinfo(unsafePtr, socklen_t(address.count), &hostname, socklen_t(hostname.count), nil, 0, NI_NUMERICHOST) == 0 else {
                return
            }
        }
        let ipAddress = String(cString: hostname).replacingOccurrences(of: "::ffff:", with: "")
        guard !ipAddress.isEmpty else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if let last = lastDiscoverReplyByIP[ipAddress], now - last < 3 { return }
        guard let response = getSSDPResp().data(using: .utf8), !response.isEmpty else { return }
        lastDiscoverReplyByIP = lastDiscoverReplyByIP.filter { now - $0.value < 3 }
        lastDiscoverReplyByIP[ipAddress] = now
        Logger.debug("handle ssdp discover from: \(ipAddress)")
        sock.send(response, toAddress: address, withTimeout: -1, tag: 0)
    }
}
