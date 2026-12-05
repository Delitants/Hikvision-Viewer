import Network

struct SADPNetworkParameters: Equatable, Sendable {
    let dhcp: Bool?
    let subnetMask: String?
    let gateway: String?
    let commandPort: Int?
    let tlsCommandPort: Int?
    let ipv6Address: String?
    let ipv6Gateway: String?
    let ipv6PrefixLength: Int?
    let supportsEncryptedUpdates: Bool
    let salt: String?

    init(fields: [String: String]) {
        dhcp = SADPMessage.boolean(fields["dhcp"])
        subnetMask = fields["ipv4subnetmask"].flatMap(IPv4Address.init).map { String(describing: $0) }
        gateway = fields["ipv4gateway"].flatMap(IPv4Address.init).map { String(describing: $0) }
        commandPort = SADPMessage.port(fields["commandport"])
        tlsCommandPort = SADPMessage.port(fields["sdkovertlsport"], minimum: 0)
        ipv6Address = fields["ipv6address"].flatMap(Self.reportedIPv6)
        ipv6Gateway = fields["ipv6gateway"].flatMap(Self.reportedIPv6)
        ipv6PrefixLength = fields["ipv6masklen"].flatMap(Int.init).flatMap { (0...128).contains($0) ? $0 : nil }
        supportsEncryptedUpdates = SADPMessage.boolean(fields["encrypt"]) == true
        salt = fields["salt"].flatMap { $0.isEmpty ? nil : $0 }
    }

    private static func reportedIPv6(_ value: String) -> String? {
        guard !value.isEmpty else { return "" }
        return IPv6Address(value).flatMap { IPv6Address($0.rawValue) }.map { String(describing: $0) }
    }
}

struct SADPStaticAddress: Equatable, Sendable {
    let address: String
    let subnetMask: String
    let gateway: String

    init?(address: String, subnetMask: String, gateway: String) {
        guard let ip = SADPMessage.deviceAddress(address), let ipNumber = Self.number(ip),
              let maskAddress = IPv4Address(subnetMask), let mask = Self.number(subnetMask), (1...30).contains(mask.nonzeroBitCount),
              mask.leadingZeroBitCount == 0, (~mask).leadingZeroBitCount == mask.nonzeroBitCount else { return nil }
        let network = ipNumber & mask
        let broadcast = network | ~mask
        guard ipNumber != network, ipNumber != broadcast else { return nil }

        if gateway.isEmpty || gateway == "0.0.0.0" {
            self.gateway = "0.0.0.0"
        } else {
            guard let gatewayAddress = SADPMessage.deviceAddress(gateway), let number = Self.number(gatewayAddress),
                  number & mask == network, number != network, number != broadcast, number != ipNumber else { return nil }
            self.gateway = gatewayAddress
        }
        self.address = ip
        self.subnetMask = String(describing: maskAddress)
    }

    private static func number(_ text: String) -> UInt32? {
        IPv4Address(text)?.rawValue.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    }
}

enum SADPAddressing: Equatable, Sendable {
    case dhcp
    case manual(SADPStaticAddress)

    func matches(_ device: SADPDevice) -> Bool {
        switch self {
        case .dhcp:
            return device.network.dhcp == true
        case .manual(let settings):
            return device.network.dhcp == false && device.address == settings.address &&
                device.network.subnetMask == settings.subnetMask && device.network.gateway == settings.gateway
        }
    }
}
