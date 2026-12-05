import Foundation

enum LANDiscovery {
    static func search() async -> [String] {
        await Task.detached(priority: .userInitiated) { probe() }.value
    }

    private static func probe() -> [String] {
        guard let socket = LANSocket() else { return [] }
        var found = Set<String>()
        LANProbe.run {
            let inquiry = Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <e:Envelope xmlns:e="http://www.w3.org/2003/05/soap-envelope" xmlns:w="http://schemas.xmlsoap.org/ws/2004/08/addressing" xmlns:d="http://schemas.xmlsoap.org/ws/2005/04/discovery" xmlns:dn="http://www.onvif.org/ver10/network/wsdl"><e:Header><w:MessageID>uuid:\(UUID().uuidString)</w:MessageID><w:To e:mustUnderstand="true">urn:schemas-xmlsoap-org:ws:2005:04:discovery</w:To><w:Action e:mustUnderstand="true">http://schemas.xmlsoap.org/ws/2005/04/discovery/Probe</w:Action></e:Header><e:Body><d:Probe><d:Types>dn:NetworkVideoTransmitter</d:Types></d:Probe></e:Body></e:Envelope>
            """.utf8)
            for interface in socket.interfaces {
                socket.multicast(inquiry, port: 3702, on: interface)
            }
        } listenUntil: { deadline in
            socket.listen(until: deadline) { packet in
                if String(decoding: packet.data, as: UTF8.self).contains("ProbeMatches"), !packet.sourceAddress.isEmpty {
                    found.insert(packet.sourceAddress)
                }
                return false
            }
        }
        return found.sorted()
    }
}
