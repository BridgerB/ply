import Metal

/// Growable, CPU-writable, GPU-readable buffer of `Point`. Serves as both the
/// accumulation store and the vertex buffer for rendering. Supports O(1)
/// append, in-place overwrite, and remove-last so the owner can do swap-remove
/// deletions without ever rebuilding the whole buffer. Grows by doubling.
final class PointBuffer {
    private let device: MTLDevice
    private(set) var buffer: MTLBuffer
    private(set) var count: Int = 0
    private(set) var capacity: Int

    init(device: MTLDevice, initialCapacity: Int = 262_144) {
        self.device = device
        self.capacity = initialCapacity
        self.buffer = device.makeBuffer(
            length: initialCapacity * MemoryLayout<Point>.stride,
            options: .storageModeShared)!
    }

    var pointer: UnsafeMutablePointer<Point> {
        buffer.contents().assumingMemoryBound(to: Point.self)
    }

    func reset() {
        count = 0
    }

    private func reserve(additional: Int) {
        let needed = count + additional
        guard needed > capacity else { return }
        var newCapacity = capacity
        while newCapacity < needed { newCapacity *= 2 }
        let newBuffer = device.makeBuffer(
            length: newCapacity * MemoryLayout<Point>.stride,
            options: .storageModeShared)!
        memcpy(newBuffer.contents(), buffer.contents(), count * MemoryLayout<Point>.stride)
        buffer = newBuffer
        capacity = newCapacity
    }

    /// Append one point; returns its index.
    @discardableResult
    func append(_ point: Point) -> Int {
        reserve(additional: 1)
        let index = count
        pointer[index] = point
        count += 1
        return index
    }

    func overwrite(index: Int, with point: Point) {
        pointer[index] = point
    }

    func point(at index: Int) -> Point {
        pointer[index]
    }

    func removeLast() {
        if count > 0 { count -= 1 }
    }
}
