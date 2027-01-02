//
//  DanmakuQueuePool.swift
//  DanmakuKit
//
//  Created by Q YiZhong on 2020/8/16.
//

import Foundation

class DanmakuQueuePool {
    public let name: String

    private var queues: [DispatchQueue] = []

    public let queueCount: Int

    private let lock = NSLock()
    private var counter: Int = 0

    public init(name: String, queueCount: Int, qos: DispatchQoS) {
        self.name = name
        self.queueCount = max(1, queueCount)
        for _ in 0..<self.queueCount {
            let queue = DispatchQueue(label: name, qos: qos, attributes: [], autoreleaseFrequency: .workItem, target: nil)
            queues.append(queue)
        }
    }

    public var queue: DispatchQueue {
        return getQueue()
    }

    private func getQueue() -> DispatchQueue {
        lock.lock()
        defer { lock.unlock() }
        let queue = queues[counter]
        counter = (counter + 1) % queueCount
        return queue
    }
}
