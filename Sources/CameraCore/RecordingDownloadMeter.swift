import Foundation

struct RecordingDownloadMeter {
    private let duration: TimeInterval
    private var lastRateTime: TimeInterval
    private var lastRateBytes: UInt32 = 0
    private(set) var elapsed: TimeInterval = 0
    private(set) var bytesPerSecond: Double = 0

    init(duration: TimeInterval, now: TimeInterval) {
        self.duration = duration
        lastRateTime = now
    }

    mutating func observe(now: TimeInterval, playerTime: TimeInterval, videoTime: TimeInterval,
                          receivedBytes: UInt32) {
        let reportedTime = (0...duration).contains(playerTime) ? playerTime : 0
        elapsed = min(duration, max(elapsed, reportedTime, videoTime))

        let interval = now - lastRateTime
        guard interval >= 1 else { return }
        // VLC's 32-bit byte counter can wrap during a long download.
        bytesPerSecond = Double(receivedBytes &- lastRateBytes) / interval
        lastRateTime = now
        lastRateBytes = receivedBytes
    }
}
