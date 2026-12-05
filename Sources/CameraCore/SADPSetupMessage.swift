import Foundation

enum SADPSetupMessage {
    enum Command: String {
        case exchange = "exchangecode"
        case activate
        case update
    }

    enum Result: String {
        case success, failed, locked, unknown
        case weakPassword = "riskpassword"
        case alreadyActive = "hasactivated"
        case notActive = "notactivated"
        case passwordError = "passworderror"
    }

    struct Reply {
        let result: Result
        let challenge: Data?
    }

    static func challengeRequest(id: UUID, device: SADPDevice, publicKey: Data) -> Data {
        SADPMessage.probe(id: id, type: Command.exchange.rawValue, mac: device.wireMAC,
                          body: "<Code>\(publicKey.base64EncodedString())</Code>")
    }

    static func activation(id: UUID, device: SADPDevice, proof: String) -> Data {
        SADPMessage.probe(id: id, type: Command.activate.rawValue, mac: device.wireMAC,
                          body: "<Password>\(proof)</Password>")
    }

    static func networkUpdate(id: UUID, device: SADPDevice, addressing: SADPAddressing, proof: String) -> Data? {
        let settings = device.network
        guard device.activation == .active, settings.supportsEncryptedUpdates,
              let commandPort = settings.commandPort, let httpPort = device.httpPort else { return nil }
        let ipv4: String
        let mask: String
        let gateway: String
        let dhcp: Bool
        switch addressing {
        case .dhcp:
            guard let currentMask = settings.subnetMask, let currentGateway = settings.gateway else { return nil }
            ipv4 = device.address ?? "0.0.0.0"
            mask = currentMask
            gateway = currentGateway
            dhcp = true
        case .manual(let requested):
            ipv4 = requested.address
            mask = requested.subnetMask
            gateway = requested.gateway
            dhcp = false
        }

        // Preserve the device's other reported network settings.
        let attrs = settings.salt == nil ? "" : " bSalt=\"true\""
        var body = """
        <PWErrorParse>true</PWErrorParse><MAC>\(device.wireMAC)</MAC><Password\(attrs)>\(proof)</Password>\
        <IPv4Address>\(ipv4)</IPv4Address><CommandPort>\(commandPort)</CommandPort><HttpPort>\(httpPort)</HttpPort>\
        <IPv4SubnetMask>\(mask)</IPv4SubnetMask><IPv4Gateway>\(gateway)</IPv4Gateway>
        """
        if let ipv6 = settings.ipv6Address { body += "<IPv6Address>\(ipv6)</IPv6Address>" }
        if let ipv6Gateway = settings.ipv6Gateway { body += "<IPv6Gateway>\(ipv6Gateway)</IPv6Gateway>" }
        if let prefix = settings.ipv6PrefixLength { body += "<IPv6MaskLen>\(prefix)</IPv6MaskLen>" }
        body += "<DHCP>\(dhcp)</DHCP>"
        if let port = settings.tlsCommandPort { body += "<SDKOverTLSPort>\(port)</SDKOverTLSPort>" }
        return SADPMessage.probe(id: id, type: Command.update.rawValue, body: body)
    }

    static func reply(_ bytes: Data, to id: UUID, command: Command, deviceID: String) -> Reply? {
        guard let response = SADPMessage.response(bytes), response.id == id, response.type == command.rawValue,
              response.deviceID == nil || response.deviceID == deviceID,
              let result = response.fields["result"] else { return nil }
        return Reply(result: Result(rawValue: result.lowercased()) ?? .unknown,
                     challenge: response.fields["code"].flatMap { Data(base64Encoded: $0) })
    }
}
