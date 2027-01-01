import Darwin
import Foundation

/// Frame times of the last seconds.
public struct FrameStatistics: Sendable {
    public struct Summary: Equatable, Sendable {
        public var framesPerSecond = 0.0
        /// The average rate of the slowest hundredth of the frames.
        public var onePercentLow = 0.0
        public var frameMilliseconds = 0.0

        public init() {}
    }

    private var times: [Double] = []
    private var next = 0
    private var last: Double?
    private let capacity: Int

    public init(capacity: Int = 600) {
        self.capacity = max(capacity, 1)
        times.reserveCapacity(self.capacity)
    }

    /// A frame was finished at `time`, in seconds.
    public mutating func addFrame(at time: Double) {
        defer { last = time }
        guard let last, time > last else { return }
        if times.count < capacity {
            times.append(time - last)
        } else {
            times[next] = time - last
            next = (next + 1) % capacity
        }
    }

    public var summary: Summary {
        var summary = Summary()
        guard !times.isEmpty else { return summary }
        let sorted = times.sorted(by: >)
        let slowest = sorted.prefix(max(sorted.count / 100, 1))
        let mean = sorted.reduce(0, +) / Double(sorted.count)
        summary.framesPerSecond = 1 / mean
        summary.frameMilliseconds = mean * 1000
        summary.onePercentLow = Double(slowest.count) / slowest.reduce(0, +)
        return summary
    }
}

/// The memory the system counts against the app's limit, in bytes.
public func memoryFootprint() -> UInt64? {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
    let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
    }
    return result == KERN_SUCCESS ? info.phys_footprint : nil
}
