import Foundation

/// The request-mode `mtp` (measured throughput): an estimate of the bandwidth the player gets,
/// from the media segments the resource loader downloads itself.
///
/// Each segment contributes `bytes × 8 / transfer time`, smoothed by an exponentially weighted
/// moving average so one fast cache hit or one slow request does not swing the estimate. Objects
/// too small to measure — where latency, not bandwidth, sets the time — are ignored.
///
/// Thread-safe: samples arrive on URLSession callbacks, reads on the resource loader's queue.
final class CMCDThroughputEstimator {
    /// Below this a download says more about latency than about bandwidth.
    static let minimumSampleBytes = 16_000
    static let minimumSampleSeconds = 0.005
    /// Weight of a new sample in the average.
    static let smoothing = 0.3

    private let lock = NSLock()
    private var estimateBitsPerSecond: Double?

    /// The current estimate in kbps; `nil` until a segment has been measured.
    var estimateKbps: Int? {
        lock.withLock { estimateBitsPerSecond.map { Int(($0 / 1000).rounded()) } }
    }

    /// Adds one download of `bytes` that took `seconds`.
    func addSample(bytes: Int, seconds: Double) {
        guard bytes >= Self.minimumSampleBytes, seconds.isFinite, seconds >= Self.minimumSampleSeconds else { return }
        let sample = Double(bytes) * 8 / seconds
        lock.withLock {
            estimateBitsPerSecond = estimateBitsPerSecond.map { $0 + Self.smoothing * (sample - $0) } ?? sample
        }
    }
}
