import Foundation

/// Integer position of a block of voxels.
public struct BlockKey: Hashable, Sendable {
    public var x, y, z: Int32
    @inlinable public init(_ x: Int32, _ y: Int32, _ z: Int32) { self.x = x; self.y = y; self.z = z }
    @inlinable var packed: UInt64 {
        (UInt64(UInt32(bitPattern: x &+ 1_048_576)) & 0x1F_FFFF) << 42 | (UInt64(UInt32(bitPattern: y &+ 1_048_576)) & 0x1F_FFFF) << 21 | (UInt64(UInt32(bitPattern: z &+ 1_048_576)) & 0x1F_FFFF)
    }
}

/// Open-addressing hash from block position to block number. Much faster than Dictionary for this one job.
struct BlockMap {
    private var keys: [UInt64]
    private var values: [Int32]
    private var mask: Int
    private(set) var count = 0
    private static let empty = UInt64.max

    init(capacity: Int = 4096) {
        keys = Array(repeating: Self.empty, count: capacity)
        values = Array(repeating: -1, count: capacity)
        mask = capacity - 1
    }

    @inline(__always) private func slot(_ k: UInt64) -> Int {
        var h = k &* 0x9E37_79B9_7F4A_7C15
        h ^= h >> 32
        return Int(truncatingIfNeeded: h) & mask
    }

    @inline(__always) func find(_ key: BlockKey) -> Int32 {
        let k = key.packed
        return keys.withUnsafeBufferPointer { ks in
            var i = slot(k)
            while true {
                let q = ks[i]
                if q == k { return values[i] }
                if q == Self.empty { return -1 }
                i = (i + 1) & mask
            }
        }
    }

    mutating func insert(_ key: BlockKey, _ value: Int32) {
        if count * 2 >= keys.count { grow() }
        put(key.packed, value)
        count += 1
    }

    private mutating func put(_ k: UInt64, _ value: Int32) {
        var i = slot(k)
        while keys[i] != Self.empty { i = (i + 1) & mask }
        keys[i] = k; values[i] = value
    }

    private mutating func grow() {
        let ks = keys, vs = values
        keys = Array(repeating: Self.empty, count: ks.count * 2)
        values = Array(repeating: -1, count: ks.count * 2)
        mask = keys.count - 1
        for i in 0..<ks.count where ks[i] != Self.empty { put(ks[i], vs[i]) }
    }
}
