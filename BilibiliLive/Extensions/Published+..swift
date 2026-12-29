//
//  Published+..swift
//  BilibiliLive
//
//  Created by yicheng on 2024/6/10.
//

import Combine
import Foundation

fileprivate var cancellables = [String: AnyCancellable]()
fileprivate let cancellablesLock = NSLock()

public extension Published {
    init(wrappedValue defaultValue: Value, key: String) {
        let value = UserDefaults.standard.object(forKey: key) as? Value ?? defaultValue
        self.init(initialValue: value)
        let subscription = projectedValue.sink { val in
            UserDefaults.standard.set(val, forKey: key)
        }
        cancellablesLock.lock()
        let old = cancellables.updateValue(subscription, forKey: key)
        cancellablesLock.unlock()
        old?.cancel()
    }
}
