import XCTest
@testable import CameraCore

final class RecordingDownloadProgressTests: XCTestCase {
    func testVideoAdvancesDownloadWhenPlayerTimeIsZero() {
        var meter = RecordingDownloadMeter(duration: 12, now: 0)
        meter.observe(now: 1, playerTime: 0, videoTime: 0.9, receivedBytes: 40_000)
        XCTAssertEqual(meter.elapsed, 0.9, accuracy: 0.001)
        XCTAssertEqual(meter.bytesPerSecond, 40_000, accuracy: 0.001)

        meter.observe(now: 2, playerTime: 0, videoTime: 2, receivedBytes: 100_000)
        XCTAssertEqual(meter.elapsed, 2)
        XCTAssertEqual(meter.bytesPerSecond, 60_000, accuracy: 0.001)
    }

    func testStallShowsZeroSpeedWithoutMovingProgress() {
        var meter = RecordingDownloadMeter(duration: 12, now: 0)
        meter.observe(now: 1, playerTime: 0, videoTime: 1, receivedBytes: 40_000)
        meter.observe(now: 2, playerTime: 0, videoTime: 1, receivedBytes: 40_000)
        XCTAssertEqual(meter.elapsed, 1)
        XCTAssertEqual(meter.bytesPerSecond, 0)

        meter.observe(now: 3, playerTime: 0, videoTime: 1.6, receivedBytes: 65_000)
        XCTAssertEqual(meter.elapsed, 1.6, accuracy: 0.001)
        XCTAssertEqual(meter.bytesPerSecond, 25_000, accuracy: 0.001)
    }

    func testRateHandlesCounterWrapBetweenSamples() {
        var meter = RecordingDownloadMeter(duration: 12, now: 0)
        meter.observe(now: 1, playerTime: 1, videoTime: 0, receivedBytes: .max - 999)
        meter.observe(now: 2, playerTime: 2, videoTime: 0, receivedBytes: 2_000)
        XCTAssertEqual(meter.bytesPerSecond, 3_000, accuracy: 0.001)
    }

    func testProgressIsMonotonicAndIgnoresAnOutOfRangePlayerClock() {
        var meter = RecordingDownloadMeter(duration: 12, now: 0)
        meter.observe(now: 1, playerTime: 86_400, videoTime: 1, receivedBytes: 40_000)
        XCTAssertEqual(meter.elapsed, 1)
        meter.observe(now: 2, playerTime: 2, videoTime: 1.9, receivedBytes: 80_000)
        meter.observe(now: 3, playerTime: 0, videoTime: 1.9, receivedBytes: 80_000)
        XCTAssertEqual(meter.elapsed, 2)
    }
}
