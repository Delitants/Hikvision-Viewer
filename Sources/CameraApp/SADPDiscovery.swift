import Foundation

struct DiscoveredHikvisionDevice: Identifiable, Sendable {
    let device: SADPDevice
    let hasLocalAddress: Bool
    let interfaceIndex: UInt32?

    var id: String { device.id }
}

enum SADPDiscovery {
    static let port: UInt16 = 37020

    static func search() async -> [DiscoveredHikvisionDevice] {
        await Task.detached(priority: .userInitiated) {
            guard let socket = LANSocket(listenPort: port) else { return [] }
            return scan(on: socket)
        }.value
    }

    static func scan(on socket: LANSocket, stopAfter: (SADPDevice) -> Bool = { _ in false }) -> [DiscoveredHikvisionDevice] {
        var inquiries: [UUID: Int] = [:]
        var devices: [String: (device: SADPDevice, interfaceIndex: UInt32?, round: Int)] = [:]
        LANProbe.run {
            let id = UUID()
            let round = inquiries.count
            inquiries[id] = round
            let inquiry = SADPDiscoveryMessage.inquiry(id: id)
            for interface in socket.interfaces {
                socket.multicast(inquiry, port: port, on: interface)
                if round == 0 || round == 2 {
                    socket.broadcast(inquiry, port: port, on: interface)
                }
            }
        } listenUntil: { deadline in
            socket.listen(until: deadline) { packet in
                guard let reply = SADPMessage.response(packet.data), let round = inquiries[reply.id],
                      let device = SADPDiscoveryMessage.device(from: reply),
                      round >= (devices[device.id]?.round ?? 0) else { return false }
                devices[device.id] = (device, packet.interfaceIndex, round)
                return stopAfter(device)
            }
        }

        let byAddress = Dictionary(grouping: devices.values.compactMap(\.device.address), by: { $0 })
        return devices.values.map { result in
            let onLink = result.device.address.map { address in
                byAddress[address]?.count == 1 && socket.interfaces.contains {
                    (result.interfaceIndex == nil || $0.index == result.interfaceIndex) && $0.contains(address)
                }
            } ?? false
            return DiscoveredHikvisionDevice(device: result.device, hasLocalAddress: onLink, interfaceIndex: result.interfaceIndex)
        }
    }
}
