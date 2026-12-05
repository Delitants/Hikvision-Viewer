import Foundation
import XCTest
@testable import CameraCore

final class SADPDiscoveryTests: XCTestCase {
    private let inquiry = UUID(uuidString: "103D098B-BCF6-443A-B294-72EB790BE9BA")!

    private func reply(id: UUID? = nil, fields: String = "", root: String = "ProbeMatch") -> Data {
        Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <\(root)><Uuid>\((id ?? inquiry).uuidString.lowercased())</Uuid><Types>inquiry</Types>
        <MAC>02-a1-02-a3-04-a5</MAC><DeviceDescription>Network Camera</DeviceDescription>
        <DeviceSN>TEST000123</DeviceSN>\(fields)</\(root)>
        """.utf8)
    }

    func testInquiryUsesUniqueIDAndReadOnlyInquiryType() throws {
        let text = try XCTUnwrap(String(data: SADPDiscoveryMessage.inquiry(id: inquiry), encoding: .utf8))
        XCTAssertTrue(text.contains("<Uuid>\(inquiry.uuidString)</Uuid>"))
        XCTAssertTrue(text.contains("<Types>inquiry</Types>"))
    }

    func testInactiveCameraRetainsIdentityAndReportedWebPort() throws {
        var packet = reply(fields: "<IPv4Address>192.0.2.64</IPv4Address><HttpPort>8080</HttpPort><Activated>false</Activated>")
        packet.append(0)
        let camera = try XCTUnwrap(SADPDiscoveryMessage.reply(packet, to: inquiry))
        XCTAssertEqual(camera.id, "02:A1:02:A3:04:A5")
        XCTAssertEqual(camera.model, "Network Camera")
        XCTAssertEqual(camera.serialNumber, "TEST000123")
        XCTAssertEqual(camera.address, "192.0.2.64")
        XCTAssertEqual(camera.httpPort, 8080)
        XCTAssertEqual(camera.activation, .inactive)
    }

    func testRejectsAReplyToAnotherScanOrOtherPacketType() {
        XCTAssertNil(SADPDiscoveryMessage.reply(reply(id: UUID()), to: inquiry))
        XCTAssertNil(SADPDiscoveryMessage.reply(reply(root: "Probe"), to: inquiry))
    }

    func testIdenticalRepeatedFieldsAreAcceptedAndConflictingFieldsAreRejected() throws {
        let repeated = reply(fields: "<Encrypt>true</Encrypt><Encrypt>true</Encrypt><Salt>ab</Salt><Salt>ab</Salt>")
        let device = try XCTUnwrap(SADPDiscoveryMessage.reply(repeated, to: inquiry))
        XCTAssertTrue(device.network.supportsEncryptedUpdates)
        let conflicting = reply(fields: "<Activated>false</Activated><Activated>true</Activated>")
        XCTAssertNil(SADPDiscoveryMessage.reply(conflicting, to: inquiry))
    }

    func testUnassignedAndInvalidAddressesDoNotBecomeWebTargets() throws {
        let received = try XCTUnwrap(SADPDiscoveryMessage.reply(reply(fields: """
            <IPv4Address>192.0.2.64@other.invalid</IPv4Address><HttpPort>65536</HttpPort><Activated>true</Activated>
            """), to: inquiry))
        XCTAssertNil(received.address)
        XCTAssertNil(received.httpPort)
        XCTAssertEqual(received.activation, .active)
        let unassigned = try XCTUnwrap(SADPDiscoveryMessage.reply(reply(fields: "<IPv4Address>0.0.0.0</IPv4Address>"), to: inquiry))
        XCTAssertNil(unassigned.address)
        XCTAssertEqual(unassigned.activation, .unknown)
    }
}
