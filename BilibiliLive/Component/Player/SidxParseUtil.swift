//
//  SidxParseUtil.swift
//  BilibiliLive
//
//  Created by yicheng on 2022/11/13.
//

import Foundation

enum SidxParseUtil {
    struct Sidx {
        let timescale: Int
        let firstOffset: Int
        let earliestPresentationTime: Int
        let segments: [SegmentInfo]

        struct SegmentInfo {
            let type: Int
            let size: Int
            let duration: Int
            let sap: Int
            let sap_type: Int
            let sap_delta: Int
        }

        func maxSegmentDuration() -> Int? {
            guard timescale > 0 else { return nil }
            if let duration = segments.map({ Double($0.duration) / Double(timescale) }).max() {
                return Int(duration + 1)
            }
            return nil
        }

        func canAddressSegments(after indexEnd: Int) -> Bool {
            guard indexEnd >= 0, indexEnd < Int.max, firstOffset >= 0,
                  firstOffset <= Int.max - indexEnd - 1 else { return false }
            var remaining = Int.max - indexEnd - 1 - firstOffset
            for segment in segments {
                guard segment.size > 0, segment.size <= remaining else { return false }
                remaining -= segment.size
            }
            return true
        }
    }

    static func processIndexData(data: Data) -> Sidx? {
        var reader = Reader(data)
        var sidx: Sidx?
        while reader.remaining >= 8 {
            let available = reader.remaining
            guard let size = reader.read(UInt32.self),
                  let kind = reader.read(UInt32.self) else { return nil }
            let boxSize: Int
            switch size {
            case 0: // Box extends to the end of the file.
                boxSize = available
            case 1:
                guard let extended = reader.read(UInt64.self),
                      let length = Int(exactly: extended) else { return nil }
                boxSize = length
            default:
                boxSize = Int(size)
            }
            let headerSize = available - reader.remaining
            guard boxSize >= headerSize, boxSize <= available else { return nil }
            let payloadSize = boxSize - headerSize
            if kind == 0x73696478 { // "sidx"
                guard let parsed = processSIDX(data: data[reader.offset..<(reader.offset + payloadSize)]) else { return nil }
                sidx = parsed
            }
            reader.offset += payloadSize
        }
        return sidx
    }

    private static func processSIDX(data: Data) -> Sidx? {
        var reader = Reader(data)
        guard let versionAndFlags = reader.read(UInt32.self),
              reader.read(UInt32.self) != nil, // reference_ID
              let timescale = reader.read(UInt32.self), timescale > 0 else { return nil }
        let earliest: Int
        let firstOffset: Int
        switch versionAndFlags >> 24 {
        case 0:
            guard let time = reader.read(UInt32.self), let offset = reader.read(UInt32.self) else { return nil }
            earliest = Int(time)
            firstOffset = Int(offset)
        case 1:
            guard let time = reader.read(UInt64.self), let offset = reader.read(UInt64.self),
                  let start = Int(exactly: time), let first = Int(exactly: offset) else { return nil }
            earliest = start
            firstOffset = first
        default:
            return nil
        }

        guard reader.read(UInt16.self) != nil, // reserved
              let count = reader.read(UInt16.self), count > 0, Int(count) <= reader.remaining / 12 else { return nil }
        var infos = [Sidx.SegmentInfo]()
        infos.reserveCapacity(Int(count))
        for _ in 0..<count {
            guard let ref = reader.read(UInt32.self),
                  let duration = reader.read(UInt32.self),
                  let sap = reader.read(UInt32.self) else { return nil }
            let size = Int(ref & 0x7fffffff)
            guard size > 0 else { return nil }
            infos.append(Sidx.SegmentInfo(type: Int(ref >> 31), size: size, duration: Int(duration),
                                          sap: Int(sap >> 31), sap_type: Int((sap >> 28) & 7),
                                          sap_delta: Int(sap & 0x0fffffff)))
        }
        return Sidx(timescale: Int(timescale), firstOffset: firstOffset, earliestPresentationTime: earliest, segments: infos)
    }

    // Data slices retain their original startIndex and may be unaligned.
    private struct Reader {
        let data: Data
        var offset: Int
        var remaining: Int { data.endIndex - offset }

        init(_ data: Data) {
            self.data = data
            offset = data.startIndex
        }

        mutating func read<T: FixedWidthInteger & UnsignedInteger>(_ type: T.Type) -> T? {
            let width = MemoryLayout<T>.size
            guard remaining >= width else { return nil }
            var value: T = 0
            for _ in 0..<width {
                value = (value << 8) | T(data[offset])
                offset += 1
            }
            return value
        }
    }
}

extension UInt32 {
    var toUInt8s: [UInt8] { withUnsafeBytes(of: bigEndian) { Array($0) } }
}

extension UInt64 {
    var toUInt8s: [UInt8] { withUnsafeBytes(of: bigEndian) { Array($0) } }
}
