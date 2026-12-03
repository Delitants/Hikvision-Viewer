import Foundation
import XCTest
@testable import CameraCore

final class RecordingClockTests: XCTestCase {
    func testRecorderLocalSearchTimeMatchesBurnedInClock() throws {
        let zone = try XCTUnwrap(TimeZone(identifier: "Pacific/Honolulu"))
        let clock = RecordingClock.recorderLocal(zone)
        let xml = """
        <CMSearchResult><matchList><searchMatchItem>
          <startTime>2026-12-02T16:00:00Z</startTime><endTime>2026-12-02T16:05:00Z</endTime>
          <playbackURI>rtsp://192.0.2.1/Streaming/tracks/101?starttime=20261202T160000Z&amp;endtime=20261202T160500Z</playbackURI>
        </searchMatchItem></matchList></CMSearchResult>
        """
        let recording = try XCTUnwrap(RecordingSearch.parse(Data(xml.utf8), clock: clock).first)
        let shown = DateFormatter()
        shown.locale = Locale(identifier: "en_US_POSIX")
        shown.timeZone = zone
        shown.dateFormat = "yyyy-MM-dd HH:mm:ss"
        XCTAssertEqual(shown.string(from: recording.start), "2026-12-02 16:00:00")
        XCTAssertEqual(recording.end.timeIntervalSince(recording.start), 300)

        let day = try XCTUnwrap(shown.date(from: "2026-12-02 00:00:00"))
        let request = String(decoding: RecordingSearch.request(channel: 1, start: day,
                                                                end: day.addingTimeInterval(86400), clock: clock), as: UTF8.self)
        XCTAssertTrue(request.contains("<startTime>2026-12-02T00:00:00Z</startTime>"))
        XCTAssertTrue(request.contains("<endTime>2026-12-03T00:00:00Z</endTime>"))
    }

    func testStandardUTCSearchKeepsAbsoluteTime() throws {
        let zone = try XCTUnwrap(TimeZone(identifier: "Pacific/Honolulu"))
        let xml = """
        <CMSearchResult><matchList><searchMatchItem>
          <startTime>2026-12-02T16:00:00Z</startTime><endTime>2026-12-02T16:05:00Z</endTime>
          <playbackURI>rtsp://192.0.2.1/Streaming/tracks/101?starttime=20261202T160000Z&amp;endtime=20261202T160500Z</playbackURI>
        </searchMatchItem></matchList></CMSearchResult>
        """
        let recording = try XCTUnwrap(RecordingSearch.parse(Data(xml.utf8), clock: .utc).first)
        let shown = DateFormatter()
        shown.locale = Locale(identifier: "en_US_POSIX")
        shown.timeZone = zone
        shown.dateFormat = "yyyy-MM-dd HH:mm:ss"
        XCTAssertEqual(shown.string(from: recording.start), "2026-12-02 06:00:00")
    }

    func testLocalClockSeekCrossesDaylightSavingJumpByElapsedSeconds() throws {
        let zone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let clock = RecordingClock.recorderLocal(zone)
        let url = try XCTUnwrap(URL(string: "rtsp://192.0.2.1/Streaming/tracks/101?starttime=20260308T015500Z&endtime=20260308T031000Z"))
        XCTAssertEqual(RecordingPlayback.duration(url, clock: clock), 900)
        let resumed = try XCTUnwrap(RecordingPlayback.resume(url, elapsedSeconds: 600, clock: clock))
        XCTAssertTrue(resumed.absoluteString.contains("starttime=20260308T030500Z"))
    }

    func testRecentEndInfersLocalClockOnlyForNearExactTimezoneOffset() throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-03T02:00:00Z"))
        let legacyEnd = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-02T16:00:00Z"))
        let standardEnd = now.addingTimeInterval(-45)
        XCTAssertEqual(RecordingClock.infer(lastEnd: legacyEnd, now: now)?.timeZone.secondsFromGMT(), -36000)
        XCTAssertEqual(RecordingClock.infer(lastEnd: standardEnd, now: now), .utc)
        XCTAssertNil(RecordingClock.infer(lastEnd: now.addingTimeInterval(-4 * 3600 - 37 * 60), now: now))
    }

    func testProbeStartsWithMacCalendarDateEvenAfterUTCMidnight() throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-03T08:00:00Z"))
        let hawaii = try XCTUnwrap(TimeZone(identifier: "Pacific/Honolulu"))
        let days = RecordingClock.probeDays(now: now, localTimeZone: hawaii)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        XCTAssertEqual(days.map(formatter.string(from:)), ["2026-12-02", "2026-12-03", "2026-12-04"])
    }

    func testProbeStartsWithPositiveOffsetMacCalendarDate() throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-02T20:00:00Z"))
        let kirimati = try XCTUnwrap(TimeZone(identifier: "Pacific/Kiritimati"))
        let days = RecordingClock.probeDays(now: now, localTimeZone: kirimati)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        XCTAssertEqual(days.map(formatter.string(from:)), ["2026-12-03", "2026-12-02", "2026-12-01"])
    }

    func testProbeDoesNotMistakeSearchDayBoundaryForRecorderClock() throws {
        let iso = ISO8601DateFormatter()
        let now = try XCTUnwrap(iso.date(from: "2026-12-03T08:00:00Z"))
        let previousUTCday = try XCTUnwrap(iso.date(from: "2026-12-02T00:00:00Z"))
        let rangeEnd = try XCTUnwrap(iso.date(from: "2026-12-03T00:00:00Z"))
        XCTAssertNil(RecordingClock.infer(lastEnd: rangeEnd, now: now, queryDay: previousUTCday))
        let ongoingLocalEnd = try XCTUnwrap(iso.date(from: "2026-12-02T22:00:00Z"))
        XCTAssertEqual(RecordingClock.infer(lastEnd: ongoingLocalEnd, now: now,
                                            queryDay: previousUTCday)?.timeZone.secondsFromGMT(), -36000)
    }

    func testExistingDeviceSettingsDecodeWithAutomaticClock() throws {
        let oldSettings = """
        {"id":"r1","name":"Recorder","host":"192.0.2.1","username":"viewer",
         "httpPort":80,"rtspPort":554,"useHTTPS":false,"cameras":[]}
        """
        let recorder = try JSONDecoder().decode(Recorder.self, from: Data(oldSettings.utf8))
        XCTAssertEqual(recorder.recordingTimeSetting ?? .automatic, .automatic)
        XCTAssertNil(recorder.recordingTimeZoneID)
        var edited = recorder
        edited.recordingTimeSetting = .recorderLocal
        edited.recordingTimeZoneID = "Pacific/Honolulu"
        let saved = try JSONDecoder().decode(Recorder.self, from: JSONEncoder().encode(edited))
        XCTAssertEqual(saved.recordingTimeSetting, .recorderLocal)
        XCTAssertEqual(saved.recordingTimeZoneID, "Pacific/Honolulu")
    }

    func testManualRecorderClockOverridesRecentMetadata() throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-03T02:00:00Z"))
        let recentUTC = now.addingTimeInterval(-45)
        let manual = RecordingClock.resolve(setting: .recorderLocal, timeZoneID: "Pacific/Honolulu",
                                            recentEnd: recentUTC, now: now)
        XCTAssertEqual(manual.timeZone.secondsFromGMT(), -36000)
        XCTAssertEqual(RecordingClock.resolve(setting: .standardUTC, timeZoneID: "Pacific/Honolulu",
                                              recentEnd: now.addingTimeInterval(-36000), now: now), .utc)
        XCTAssertEqual(RecordingClock.resolve(setting: .automatic, timeZoneID: nil,
                                              recentEnd: nil, now: now, previous: manual), manual)
        XCTAssertEqual(RecordingClock.resolve(setting: .automatic, timeZoneID: nil,
                                              recentEnd: nil, now: now), .utc)
    }
}
