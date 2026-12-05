import XCTest
@testable import CameraCore

final class LANProbeTests: XCTestCase {
    func testOneSearchFindsDevicesAfterTheFirstProbeIsLost() {
        var now: TimeInterval = 100
        var sent = 0
        var found = Set<String>()
        LANProbe.run(now: { now }, send: { sent += 1 }, listenUntil: { deadline in
            if sent == 2 { found.insert("Camera") }
            if sent == 4 { found.insert("Recorder") }
            now = deadline
            return false
        })
        XCTAssertEqual(found, ["Camera", "Recorder"])
        XCTAssertEqual(sent, 4)
        XCTAssertLessThan(now - 100, 5)
    }

    func testSearchForOneDeviceCanStopAfterAConfirmedReply() {
        var sent = 0
        LANProbe.run(now: { 100 }, send: { sent += 1 }, listenUntil: { _ in true })
        XCTAssertEqual(sent, 1)
    }
}
