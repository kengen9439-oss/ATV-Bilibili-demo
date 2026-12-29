//
//  WebRequest+WbiSign.swift
//  BilibiliLive
//
//  Created by yicheng on 1/12/2024.
//

import Alamofire
import CryptoKit
import Foundation
import SwiftyJSON

extension WebRequest {
    static func addWbiSign(method: HTTPMethod = .get,
                           url: URLConvertible,
                           parameters: Parameters = [:],
                           onComplete: @escaping (String?) -> Void)
    {
        do {
            let urlObj = try url.asURL()
            if method == .get {
                var request = URLRequest(url: urlObj)
                request.method = .get
                request = try URLEncoding.queryString.encode(request, with: parameters)
                if let query = request.url?.query(percentEncoded: true) {
                    biliWbiSign(param: query) { res in
                        if let res, var components = URLComponents(url: urlObj, resolvingAgainstBaseURL: false) {
                            components.percentEncodedQuery = res
                            onComplete(components.string)
                        } else {
                            onComplete(nil)
                        }
                    }
                    return
                }
            }
            onComplete(nil)
        } catch {
            onComplete(nil)
        }
    }

    // https://github.com/SocialSisterYi/bilibili-API-collect/blob/master/docs/misc/sign/wbi.md#Swift
    private static func biliWbiSign(param: String, completion: @escaping (String?) -> Void) {
        func getWebId(completion: @escaping (String?) -> Void) {
            // Generate random visit_id (16 char lowercase hex string)
            let visitId = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16).lowercased()
            let urlString = "https://live.bilibili.com/p/eden/area-tags?parentAreaId=2&areaId=0&visit_id=\(visitId)"

            guard let url = URL(string: urlString) else {
                completion(nil)
                return
            }

            var request = URLRequest(url: url, timeoutInterval: 10)
            request.setValue(Keys.userAgent, forHTTPHeaderField: "User-Agent")
            request.setValue(Keys.liveReferer, forHTTPHeaderField: "Referer")

            RequestSessions.authenticated.request(request).responseData(queue: .global(qos: .userInitiated)) { response in
                guard let data = try? response.result.get(),
                      let html = String(data: data, encoding: .utf8)
                else {
                    completion(nil)
                    return
                }

                do {
                    // Look for window._render_data_ = {"access_id":"..."}
                    let regex = try NSRegularExpression(pattern: #"window\._render_data_\s*=\s*\{\"access_id\":\"([^\"]+)\""#, options: [])
                    if let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
                       let range = Range(match.range(at: 1), in: html)
                    {
                        let accessId = String(html[range])
                        completion(accessId)
                        return
                    }
                } catch {}

                completion(nil)
            }
        }

        func getMixinKey(orig: String) -> String {
            let mixinKeyEncTab = [
                46, 47, 18, 2, 53, 8, 23, 32, 15, 50, 10, 31, 58, 3, 45, 35, 27, 43, 5, 49,
                33, 9, 42, 19, 29, 28, 14, 39, 12, 38, 41, 13, 37, 48, 7, 16, 24, 55, 40,
                61, 26, 17, 0, 1, 60, 51, 30, 4, 22, 25, 54, 21, 56, 59, 6, 63, 57, 62, 11,
                36, 20, 34, 44, 52,
            ]
            let bytes = Array(orig.utf8)
            return String(decoding: mixinKeyEncTab.prefix(32).map { bytes[$0] }, as: UTF8.self)
        }

        func getWbiKeys(completion: @escaping (WbiKeysCache.Entry?) -> Void) {
            let headers: HTTPHeaders = [
                "User-Agent": Keys.userAgent,
                "Referer": Keys.referer,
            ]

            RequestSessions.authenticated.request("https://api.bilibili.com/x/web-interface/nav", headers: headers).responseData { response in
                switch response.result {
                case let .success(value):
                    let json = JSON(value)
                    let imgURL = json["data"]["wbi_img"]["img_url"].string ?? ""
                    let subURL = json["data"]["wbi_img"]["sub_url"].string ?? ""
                    let imgKey = imgURL.components(separatedBy: "/").last?.components(separatedBy: ".").first ?? ""
                    let subKey = subURL.components(separatedBy: "/").last?.components(separatedBy: ".").first ?? ""
                    guard imgKey.utf8.count == 32, subKey.utf8.count == 32,
                          (imgKey + subKey).allSatisfy({ $0.isHexDigit }) else {
                        completion(nil)
                        return
                    }
                    let mixin = getMixinKey(orig: imgKey + subKey)
                    getWebId { webId in
                        completion(WbiKeysCache.Entry(mixin: mixin, webId: webId))
                    }
                case .failure:
                    completion(nil)
                }
            }
        }

        func calculateMD5(string: String) -> String {
            let messageData = Data(string.utf8)
            let digestData = Insecure.MD5.hash(data: messageData)
            let digestHex = String(digestData.map { String(format: "%02hhx", $0) }.joined().prefix(32))
            return digestHex
        }

        WbiKeysCache.shared.resolve(fetch: getWbiKeys) { keys in
            guard let keys else {
                completion(nil)
                return
            }
            // Sign and transmit the same escaped bytes, including &, + and # in search text.
            var values = [String: String]()
            for pair in param.split(separator: "&") {
                let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                guard parts.count == 2 else { continue }
                let raw = String(parts[1])
                values[String(parts[0])] = raw.removingPercentEncoding ?? raw
            }
            values["w_webid"] = keys.webId
            values["w_rid"] = nil
            values["wts"] = String(Int(Date().timeIntervalSince1970))
            let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
            let pairs = values.sorted { $0.key < $1.key }.map { key, value -> String in
                let filtered = value.filter { !"!'()*".contains($0) }
                return "\(key)=\(filtered.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")"
            }
            let digest = calculateMD5(string: pairs.joined(separator: "&") + keys.mixin)
            var ordered = pairs.filter { !$0.hasPrefix("w_webid=") && !$0.hasPrefix("wts=") }
            ordered.append(contentsOf: pairs.filter { $0.hasPrefix("w_webid=") })
            ordered.append("w_rid=\(digest)")
            ordered.append(contentsOf: pairs.filter { $0.hasPrefix("wts=") })
            completion(ordered.joined(separator: "&"))
        }
    }

    // MARK: - WbiKeys Cache

    final class WbiKeysCache {
        struct Entry {
            let mixin: String
            let webId: String?
            let date = Date()
        }
        static let shared = WbiKeysCache()
        private let lock = NSLock()
        private var entry: Entry?
        private var pending = [(Entry?) -> Void]()
        private var generation = 0

        func resolve(fetch: (@escaping (Entry?) -> Void) -> Void, completion: @escaping (Entry?) -> Void) {
            lock.lock()
            if let entry, Date().timeIntervalSince(entry.date) < (entry.webId == nil ? 60 : 7200),
               Calendar.current.isDateInToday(entry.date) {
                lock.unlock()
                completion(entry)
                return
            }
            pending.append(completion)
            let shouldFetch = pending.count == 1
            let current = generation
            lock.unlock()
            guard shouldFetch else { return }
            fetch { result in
                self.lock.lock()
                guard current == self.generation else {
                    self.lock.unlock()
                    return
                }
                self.entry = result
                let callbacks = self.pending
                self.pending.removeAll()
                self.lock.unlock()
                callbacks.forEach { $0(result) }
            }
        }

        func clear() {
            lock.lock()
            generation &+= 1
            entry = nil
            let callbacks = pending
            pending.removeAll()
            lock.unlock()
            callbacks.forEach { $0(nil) }
        }
    }
}
