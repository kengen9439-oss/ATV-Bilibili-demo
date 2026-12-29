//
//  CookieManager.swift
//  BilibiliLive
//
//  Created by Etan Chen on 2021/3/28.
//

import Foundation

struct StoredCookie: Codable, Equatable {
    let name: String
    let value: String
    let domain: String
    let path: String
    let expiresDate: Date?
    let isSecure: Bool
    let isHTTPOnly: Bool

    init(cookie: HTTPCookie) {
        name = cookie.name
        value = cookie.value
        domain = cookie.domain
        path = cookie.path
        expiresDate = cookie.expiresDate
        isSecure = cookie.isSecure
        isHTTPOnly = cookie.isHTTPOnly
    }

    func makeHTTPCookie() -> HTTPCookie? {
        var properties: [HTTPCookiePropertyKey: Any] = [
            .domain: domain,
            .name: name,
            .path: path,
            .value: value,
        ]
        if let expiresDate {
            properties[.expires] = expiresDate
        }
        if isSecure {
            properties[.secure] = "TRUE"
        }
        properties[HTTPCookiePropertyKey("HttpOnly")] = isHTTPOnly ? "TRUE" : "FALSE"
        return HTTPCookie(properties: properties)
    }
}

class CookieHandler {
    static let shared: CookieHandler = .init()

    private let cookieStorage = HTTPCookieStorage.shared
    private let lock = NSLock()

    func getCookie(forURL url: String) -> [HTTPCookie] {
        guard let computedURL = URL(string: url), computedURL.host != nil else { return [] }
        lock.lock()
        defer { lock.unlock() }
        return cookieStorage.cookies(for: computedURL) ?? []
    }

    func currentStoredCookies() -> [StoredCookie] {
        lock.lock()
        defer { lock.unlock() }
        return cookieStorage.cookies?.map(StoredCookie.init) ?? []
    }

    func replaceCookies(with cookies: [StoredCookie]) {
        saveCookie(list: cookies.compactMap { $0.makeHTTPCookie() }, syncWithAccount: false)
    }

    func backupCookies() {
        AccountManager.shared.syncActiveAccountCookies()
    }

    func removeCookie() {
        saveCookie(list: [], syncWithAccount: false)
    }

    func saveCookie(list: [HTTPCookie], syncWithAccount: Bool = true) {
        lock.lock()
        for cookie in cookieStorage.cookies ?? [] {
            cookieStorage.deleteCookie(cookie)
        }
        list.forEach { cookieStorage.setCookie($0) }
        lock.unlock()
        WebRequest.WbiKeysCache.shared.clear()
        if syncWithAccount {
            backupCookies()
        }
    }

    func mergeCookies(_ cookies: [HTTPCookie]) -> [HTTPCookie] {
        lock.lock()
        defer { lock.unlock() }
        cookies.forEach { cookieStorage.setCookie($0) }
        return cookieStorage.cookies ?? []
    }

    func csrf() -> String? {
        let cookies = getCookie(forURL: "https://bilibili.com")
        return cookies.first(where: { $0.name == "bili_jct" })?.value
    }

    func buvid3() -> String {
        let cookies = getCookie(forURL: "https://bilibili.com")
        return cookies.first(where: { $0.name == "buvid3" })?.value ?? ""
    }
}
