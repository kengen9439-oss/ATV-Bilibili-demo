//
//  UserDefault+..swift
//  BilibiliLive
//
//  Created by yicheng on 2022/10/19.
//

import Foundation

@propertyWrapper
struct UserDefault<T> {
    private let key: String
    private let defaultValue: T
    private let userDefaults: UserDefaults

    init(_ key: String, defaultValue: T, userDefaults: UserDefaults = .standard) {
        self.key = key
        self.defaultValue = defaultValue
        self.userDefaults = userDefaults
    }

    var wrappedValue: T {
        get {
            guard let value = userDefaults.object(forKey: key) else {
                return defaultValue
            }

            return value as? T ?? defaultValue
        }
        nonmutating set {
            if let value = newValue as? OptionalProtocol, value.isNil() {
                userDefaults.removeObject(forKey: key)
            } else {
                userDefaults.set(newValue, forKey: key)
            }
        }
    }
}

@propertyWrapper
struct UserDefaultCodable<T: Codable> {
    private final class CacheBox {
        // UserDefaults observers may read the same preference synchronously.
        private let lock = NSRecursiveLock()
        private var loaded = false
        private var value: T?

        func get(load: () -> T?) -> T? {
            lock.lock()
            defer { lock.unlock() }
            if loaded {
                return value
            }
            let decoded = load()
            value = decoded
            loaded = true
            return decoded
        }

        func set(_ newValue: T?, persist: () -> Void) {
            lock.lock()
            defer { lock.unlock() }
            value = newValue
            loaded = true
            persist()
        }
    }

    private let key: String
    private let defaultValue: T
    private let userDefaults: UserDefaults
    private let cache = CacheBox()

    init(_ key: String, defaultValue: T, userDefaults: UserDefaults = .standard) {
        self.key = key
        self.defaultValue = defaultValue
        self.userDefaults = userDefaults
    }

    var wrappedValue: T {
        get {
            let value = cache.get {
                userDefaults.codable(forKey: key)
            }
            return value ?? defaultValue
        }
        nonmutating set {
            if let value = newValue as? OptionalProtocol, value.isNil() {
                cache.set(nil) { userDefaults.removeObject(forKey: key) }
            } else if let data = try? JSONEncoder().encode(newValue) {
                cache.set(newValue) { userDefaults.set(data, forKey: key) }
            }
        }
    }
}

private protocol OptionalProtocol {
    func isNil() -> Bool
}

extension Optional: OptionalProtocol {
    func isNil() -> Bool {
        return self == nil
    }
}

extension UserDefaults {
    func codable<Element: Codable>(forKey key: String) -> Element? {
        guard let data = data(forKey: key) else { return nil }
        let element = try? JSONDecoder().decode(Element.self, from: data)
        return element
    }
}
