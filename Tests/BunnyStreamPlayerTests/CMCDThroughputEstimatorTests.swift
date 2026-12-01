import XCTest
@testable import BunnyStreamPlayer

/// `mtp` comes from the loader's own segment downloads, smoothed, ignoring what is too small to measure.
final class CMCDThroughputEstimatorTests: XCTestCase {

    func test_noSample_noEstimate() {
        XCTAssertNil(CMCDThroughputEstimator().estimateKbps)
    }

    func test_firstSample_isTheEstimate() {
        let estimator = CMCDThroughputEstimator()
        estimator.addSample(bytes: 1_000_000, seconds: 2) // 4 Mbit/s
        XCTAssertEqual(estimator.estimateKbps, 4_000)
    }

    func test_laterSamples_areSmoothed() {
        let estimator = CMCDThroughputEstimator()
        estimator.addSample(bytes: 1_000_000, seconds: 2)   // 4000 kbps
        estimator.addSample(bytes: 1_000_000, seconds: 0.5) // 16000 kbps
        // 4000 + 0.3 × (16000 − 4000)
        XCTAssertEqual(estimator.estimateKbps, 7_600)
    }

    func test_tooSmallOrTooFastDownloads_areIgnored() {
        let estimator = CMCDThroughputEstimator()
        estimator.addSample(bytes: 1_000, seconds: 0.1)
        estimator.addSample(bytes: 1_000_000, seconds: 0.001)
        estimator.addSample(bytes: 1_000_000, seconds: .nan)
        XCTAssertNil(estimator.estimateKbps)
    }
}
