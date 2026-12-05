import Foundation
import XCTest
@testable import CameraCore

final class SADPSetupTests: XCTestCase {
    private let exchangeID = UUID(uuidString: "103D098B-BCF6-443A-B294-72EB790BE9BA")!
    private let fakePassword = "Fixture9Pass!"
    private let fakeSalt = String(repeating: "ab", count: 32)

    func testActivationEncryptsTheChallengeAndNewPasswordTogether() throws {
        let challenge = Data("0123456789ABCDEFGHIJKLMNOPQRSTUV".utf8)
        let encrypted = try SADPSetupCrypto.activationPassword(fakePassword, challenge: challenge)
        XCTAssertEqual(encrypted, "jYNdDP/YutWF/otClMQhiNTtW0/XsShgyaSiZEf253w=")
        XCTAssertThrowsError(try SADPSetupCrypto.activationPassword(fakePassword, challenge: Data()))
    }

    func testNetworkPasswordUsesSaltAndIsBoundToRequestID() throws {
        let encrypted = try SADPSetupCrypto.networkPassword(fakePassword, salt: fakeSalt, id: exchangeID)
        XCTAssertEqual(encrypted, "k1IQuqkP2dszaMrHex84BjzIpOzQomLettyQBSbxKZJgt5W/MfERIbzDOC60efFyaDI4vSjnNQlbHW91WkqVLg==")
        XCTAssertNotEqual(encrypted, try SADPSetupCrypto.networkPassword(fakePassword, salt: fakeSalt, id: UUID()))
    }

    func testStaticSetupRejectsBroadcastAddressBadMaskAndUnreachableGateway() {
        XCTAssertNil(SADPStaticAddress(address: "192.0.2.255", subnetMask: "255.255.255.0", gateway: "192.0.2.1"))
        XCTAssertNil(SADPStaticAddress(address: "192.0.2.64", subnetMask: "255.0.255.0", gateway: ""))
        XCTAssertNil(SADPStaticAddress(address: "192.0.2.64", subnetMask: "255.255.255.0", gateway: "198.51.100.1"))
        XCTAssertNil(SADPStaticAddress(address: "192.0.2.64", subnetMask: "255.255.255.0", gateway: "192.0.2.64"))
        XCTAssertNotNil(SADPStaticAddress(address: "192.0.2.64", subnetMask: "255.255.255.0", gateway: ""))
    }

    func testNetworkUpdatePreservesOtherPortsAndIPv6AndChecksAllStaticSettings() throws {
        let device = try XCTUnwrap(SADPDiscoveryMessage.reply(Data("""
            <ProbeMatch><Uuid>\(exchangeID)</Uuid><Types>inquiry</Types><MAC>02-a1-02-a3-04-a5</MAC>
            <DeviceSN>TEST000123</DeviceSN><Activated>true</Activated><Encrypt>true</Encrypt><Salt>\(fakeSalt)</Salt>
            <IPv4Address>192.0.2.64</IPv4Address><IPv4SubnetMask>255.255.255.0</IPv4SubnetMask><IPv4Gateway>192.0.2.1</IPv4Gateway>
            <CommandPort>8001</CommandPort><HttpPort>8080</HttpPort><SDKOverTLSPort>8443</SDKOverTLSPort>
            <IPv6Address>2001:db8::64</IPv6Address><IPv6Gateway>2001:db8::1</IPv6Gateway><IPv6MaskLen>64</IPv6MaskLen><DHCP>false</DHCP>
            </ProbeMatch>
            """.utf8), to: exchangeID))
        let newAddress = try XCTUnwrap(SADPStaticAddress(address: "192.0.2.64", subnetMask: "255.255.255.0", gateway: "192.0.2.2"))
        let update = try XCTUnwrap(SADPSetupMessage.networkUpdate(id: exchangeID, device: device,
                                                                  addressing: .manual(newAddress), proof: "cHJvb2Y="))
        let xml = String(decoding: update, as: UTF8.self)
        XCTAssertTrue(xml.contains("<Password bSalt=\"true\">cHJvb2Y=</Password>"))
        XCTAssertTrue(xml.contains("<IPv4Gateway>192.0.2.2</IPv4Gateway>"))
        XCTAssertTrue(xml.contains("<IPv6Address>2001:db8::64</IPv6Address>"))
        XCTAssertTrue(xml.contains("<CommandPort>8001</CommandPort>"))
        XCTAssertTrue(xml.contains("<HttpPort>8080</HttpPort>"))
        XCTAssertTrue(xml.contains("<SDKOverTLSPort>8443</SDKOverTLSPort>"))
        XCTAssertFalse(SADPAddressing.manual(newAddress).matches(device))

        let dhcp = try XCTUnwrap(SADPSetupMessage.networkUpdate(id: exchangeID, device: device,
                                                                addressing: .dhcp, proof: "cHJvb2Y="))
        let dhcpXML = String(decoding: dhcp, as: UTF8.self)
        XCTAssertTrue(dhcpXML.contains("<DHCP>true</DHCP>"))
        XCTAssertTrue(dhcpXML.contains("<IPv4Address>192.0.2.64</IPv4Address>"))
        XCTAssertTrue(dhcpXML.contains("<IPv4Gateway>192.0.2.1</IPv4Gateway>"))
    }

    func testChallengeMustMatchTheRequestAndSelectedDevice() {
        let reply = Data("""
            <ProbeMatch><Uuid>\(exchangeID)</Uuid><Types>exchangecode</Types>
            <MAC>02-a1-02-a3-04-a5</MAC><Result>success</Result><Code>Y29kZQ==</Code></ProbeMatch>
            """.utf8)
        XCTAssertNotNil(SADPSetupMessage.reply(reply, to: exchangeID, command: .exchange, deviceID: "02:A1:02:A3:04:A5"))
        XCTAssertNil(SADPSetupMessage.reply(reply, to: UUID(), command: .exchange, deviceID: "02:A1:02:A3:04:A5"))
        XCTAssertNil(SADPSetupMessage.reply(reply, to: exchangeID, command: .activate, deviceID: "02:A1:02:A3:04:A5"))
        XCTAssertNil(SADPSetupMessage.reply(reply, to: exchangeID, command: .exchange, deviceID: "02:A1:02:A3:04:B5"))
    }
}
