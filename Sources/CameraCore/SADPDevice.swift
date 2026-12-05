import Foundation
import Network

struct SADPDevice: Identifiable, Equatable, Sendable {
    enum Activation: String, Sendable {
        case active, inactive, unknown

        var title: String { self == .unknown ? "Status unknown" : rawValue.capitalized }
    }

    let id: String
    let model: String
    let serialNumber: String?
    let address: String?
    let httpPort: Int?
    let activation: Activation
    let network: SADPNetworkParameters

    var wireMAC: String { id.lowercased().replacingOccurrences(of: ":", with: "-") }

    func isSameDevice(as other: SADPDevice) -> Bool {
        id == other.id && serialNumber == other.serialNumber
    }
}

enum SADPDiscoveryMessage {
    static func inquiry(id: UUID) -> Data {
        SADPMessage.probe(id: id, type: "inquiry")
    }

    static func reply(_ bytes: Data, to inquiryID: UUID) -> SADPDevice? {
        guard let response = SADPMessage.response(bytes), response.id == inquiryID else { return nil }
        return device(from: response)
    }

    static func device(from response: SADPMessage.Response) -> SADPDevice? {
        guard response.type == "inquiry", let identifier = response.deviceID else { return nil }

        let fields = response.fields
        let activation: SADPDevice.Activation
        switch SADPMessage.boolean(fields["activated"]) {
        case true?: activation = .active
        case false?: activation = .inactive
        case nil: activation = .unknown
        }
        let model = fields["devicedescription"].flatMap { $0.isEmpty ? nil : $0 } ?? "Hikvision device"
        let serial = fields["devicesn"].flatMap { $0.isEmpty ? nil : $0 }
        return SADPDevice(id: identifier, model: model,
                          serialNumber: serial, address: SADPMessage.deviceAddress(fields["ipv4address"]),
                          httpPort: SADPMessage.port(fields["httpport"]), activation: activation,
                          network: SADPNetworkParameters(fields: fields))
    }
}

enum SADPMessage {
    struct Response {
        let id: UUID
        let type: String
        let deviceID: String?
        let fields: [String: String]
    }

    static func probe(id: UUID, type: String, mac: String? = nil, body: String = "") -> Data {
        let device = mac.map { "<MAC>\($0)</MAC>" } ?? ""
        return Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <Probe><Uuid>\(id.uuidString)</Uuid>\(device)<Types>\(type)</Types>\(body)</Probe>
        """.utf8)
    }

    static func response(_ bytes: Data) -> Response? {
        guard !bytes.isEmpty, bytes.count <= 16_384,
              let xml = String(data: bytes.prefix(while: { $0 != 0 }), encoding: .utf8),
              !xml.contains("<!DOCTYPE") else { return nil }

        let parser = XMLParser(data: Data(xml.utf8))
        let collector = FieldCollector()
        parser.delegate = collector
        guard parser.parse(), collector.root == "probematch", !collector.hasConflictingFields,
              let id = collector.fields["uuid"].flatMap(UUID.init(uuidString:)),
              let type = collector.fields["types"]?.lowercased() else { return nil }
        let mac = collector.fields["mac"]
        let deviceID = mac.flatMap(normalizedMAC)
        guard mac == nil || deviceID != nil else { return nil }
        return Response(id: id, type: type, deviceID: deviceID, fields: collector.fields)
    }

    static func boolean(_ value: String?) -> Bool? {
        switch value?.lowercased() {
        case "true", "1": return true
        case "false", "0": return false
        default: return nil
        }
    }

    static func port(_ value: String?, minimum: Int = 1) -> Int? {
        value.flatMap(Int.init).flatMap { (minimum...65_535).contains($0) ? $0 : nil }
    }

    static func deviceAddress(_ host: String?) -> String? {
        guard let host, let address = IPv4Address(host), let first = address.rawValue.first,
              (1...223).contains(first), first != 127 else { return nil }
        return "\(address)"
    }

    private static func normalizedMAC(_ mac: String) -> String? {
        let compact = mac.filter { $0 != ":" && $0 != "-" }
        guard compact.utf8.count == 12, compact.utf8.allSatisfy({
            (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
        }) else { return nil }
        let digits = Array(compact.uppercased())
        return stride(from: 0, to: digits.count, by: 2).map { String(digits[$0...($0 + 1)]) }.joined(separator: ":")
    }

    private final class FieldCollector: NSObject, XMLParserDelegate {
        private(set) var root: String?
        private(set) var fields: [String: String] = [:]
        private(set) var hasConflictingFields = false
        private var depth = 0
        private var text = ""

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String]) {
            depth += 1
            if depth == 1 { root = elementName.lowercased() }
            if depth == 2 { text = "" }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if depth == 2 { text += string }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String,
                    namespaceURI: String?, qualifiedName: String?) {
            if depth == 2 {
                let name = elementName.lowercased()
                let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if let existing = fields[name], existing != value { hasConflictingFields = true }
                fields[name] = value
            }
            depth -= 1
        }
    }
}
