import Foundation
import XCTest
@testable import CameraCore

final class RecordingDownloadTests: XCTestCase {
    private let clock = RecordingClock.utc

    private func date(_ time: String) throws -> Date {
        try XCTUnwrap(clock.parsePlaybackString("20260101T\(time)Z"))
    }

    private func recording(_ start: String, _ end: String) throws -> Recording {
        let uri = try XCTUnwrap(URL(string: "rtsp://recorder.example/Streaming/tracks/101?StartTime=20260101T\(start)Z&EndTime=20260101T\(end)Z&size=12345"))
        return Recording(start: try date(start), end: try date(end), playbackURI: uri)
    }

    func testDownloadIncludesOnlyFootageInRangeAndSkipsOverlapsAndGaps() throws {
        let first = try recording("060000", "060100")
        let overlap = try recording("060045", "060200")
        let afterGap = try recording("060300", "060400")
        let parts = try RecordingDownload.plan(
            start: date("060030"), end: date("060330"),
            recordings: [overlap, afterGap, first, first], clock: clock
        )
        XCTAssertEqual(parts.map(\.duration), [30, 60, 30])
        XCTAssertEqual(parts.map(\.start), try ["060030", "060100", "060300"].map(date))
        XCTAssertEqual(parts.map(\.end), try ["060100", "060200", "060330"].map(date))
        XCTAssertTrue(parts[0].playbackURI.absoluteString.contains("StartTime=20260101T060030Z"))
        XCTAssertTrue(parts[2].playbackURI.absoluteString.contains("EndTime=20260101T060330Z"))
        XCTAssertTrue(parts.allSatisfy { $0.playbackURI.query?.contains("size=12345") == true })
    }

    func testDownloadTimesUseRecorderWallClock() throws {
        let local = RecordingClock.recorderLocal(try XCTUnwrap(TimeZone(secondsFromGMT: -10 * 3600)))
        let start = try XCTUnwrap(local.parsePlaybackString("20260101T230000Z"))
        let end = start.addingTimeInterval(120)
        let uri = try XCTUnwrap(URL(string: "rtsp://recorder.example/track?starttime=20260101T230000Z&endtime=20260101T230200Z"))
        let parts = try RecordingDownload.plan(start: start.addingTimeInterval(25), end: end.addingTimeInterval(-5),
                                               recordings: [Recording(start: start, end: end, playbackURI: uri)], clock: local)
        XCTAssertEqual(parts.count, 1)
        XCTAssertTrue(parts[0].playbackURI.absoluteString.contains("starttime=20260101T230025Z"))
        XCTAssertTrue(parts[0].playbackURI.absoluteString.contains("endtime=20260101T230155Z"))
    }

    func testOpaquePlaybackURLCanDownloadCompleteSegmentButCannotTrim() throws {
        let start = try date("060000")
        let end = try date("061000")
        let uri = try XCTUnwrap(URL(string: "rtsp://recorder.example/recording/42"))
        let recordings = [Recording(start: start, end: end, playbackURI: uri)]
        XCTAssertEqual(try RecordingDownload.plan(start: start, end: end, recordings: recordings, clock: clock).first?.playbackURI, uri)
        XCTAssertThrowsError(try RecordingDownload.plan(start: start.addingTimeInterval(1), end: end,
                                                        recordings: recordings, clock: clock)) {
            XCTAssertEqual($0 as? RecordingDownload.PlanError, .cannotTrim)
        }
    }

    func testEmptyOrReversedSelectionCannotCreateAFile() throws {
        let start = try date("060000")
        let end = try date("060100")
        XCTAssertThrowsError(try RecordingDownload.plan(start: end, end: start, recordings: [], clock: clock)) {
            XCTAssertEqual($0 as? RecordingDownload.PlanError, .invalidRange)
        }
        XCTAssertThrowsError(try RecordingDownload.plan(start: start, end: end, recordings: [], clock: clock)) {
            XCTAssertEqual($0 as? RecordingDownload.PlanError, .noFootage)
        }
    }
}
