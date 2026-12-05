import Darwin
import Foundation

struct LANInterface {
    let index: UInt32
    let address: in_addr
    let netmask: in_addr
    let supportsBroadcast: Bool

    var addressString: String { LANSocket.addressString(address) }

    func contains(_ host: String) -> Bool {
        var candidate = in_addr()
        guard inet_pton(AF_INET, host, &candidate) == 1 else { return false }
        let ip = candidate.s_addr
        let mask = netmask.s_addr
        let network = address.s_addr & mask
        return ip != address.s_addr && (ip & mask) == network && ip != network && ip != (network | ~mask)
    }

    static func active() -> [LANInterface] {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0, let first else { return [] }
        defer { freeifaddrs(first) }
        let required = UInt32(IFF_UP | IFF_RUNNING | IFF_MULTICAST)
        let excluded = UInt32(IFF_LOOPBACK | IFF_POINTOPOINT)
        var interfaces: [LANInterface] = []
        var next: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = next {
            let item = entry.pointee
            next = item.ifa_next
            guard item.ifa_flags & required == required, item.ifa_flags & excluded == 0,
                  let address = item.ifa_addr, address.pointee.sa_family == sa_family_t(AF_INET),
                  let mask = item.ifa_netmask else { continue }
            let index = if_nametoindex(item.ifa_name)
            guard index != 0 else { continue }
            let ipv4 = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
            let netmask = mask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
            let broadcast = item.ifa_flags & UInt32(IFF_BROADCAST) != 0 && (~netmask.s_addr).nonzeroBitCount >= 2
            interfaces.append(LANInterface(index: index, address: ipv4, netmask: netmask, supportsBroadcast: broadcast))
        }
        return interfaces
    }
}

final class LANSocket {
    struct Datagram {
        let data: Data
        let interfaceIndex: UInt32?
        let source: in_addr

        var sourceAddress: String { LANSocket.addressString(source) }
    }

    private static let group = in_addr(s_addr: inet_addr("239.255.255.250"))
    private static let addressSize = socklen_t(MemoryLayout<sockaddr_in>.size)

    let interfaces: [LANInterface]
    private let descriptor: Int32
    private var buffer = [UInt8](repeating: 0, count: 16_384)
    private var control = [UInt32](repeating: 0, count: 16)

    init?(listenPort: UInt16 = 0) {
        let interfaces = LANInterface.active()
        guard !interfaces.isEmpty else { return nil }
        let descriptor = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard descriptor >= 0 else { return nil }

        var enable: Int32 = 1
        let optionSize = socklen_t(MemoryLayout<Int32>.size)
        if listenPort != 0 {
            _ = setsockopt(descriptor, SOL_SOCKET, SO_REUSEADDR, &enable, optionSize)
            _ = setsockopt(descriptor, SOL_SOCKET, SO_REUSEPORT, &enable, optionSize)
            _ = setsockopt(descriptor, SOL_SOCKET, SO_BROADCAST, &enable, optionSize)
        }
        _ = setsockopt(descriptor, IPPROTO_IP, IP_PKTINFO, &enable, optionSize)
        var ttl: UInt8 = 1
        _ = setsockopt(descriptor, IPPROTO_IP, IP_MULTICAST_TTL, &ttl, socklen_t(MemoryLayout<UInt8>.size))
        var receiver = Self.socketAddress(in_addr(s_addr: INADDR_ANY), port: listenPort)
        let bound = withUnsafePointer(to: &receiver) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(descriptor, $0, Self.addressSize) }
        }
        guard bound == 0 else { close(descriptor); return nil }

        if listenPort != 0 {
            for interface in interfaces {
                var membership = ip_mreq(imr_multiaddr: Self.group, imr_interface: interface.address)
                _ = setsockopt(descriptor, IPPROTO_IP, IP_ADD_MEMBERSHIP, &membership, socklen_t(MemoryLayout<ip_mreq>.size))
            }
        }
        self.interfaces = interfaces
        self.descriptor = descriptor
    }

    deinit { close(descriptor) }

    @discardableResult
    func multicast(_ data: Data, port: UInt16, on interface: LANInterface) -> Bool {
        var address = interface.address
        guard setsockopt(descriptor, IPPROTO_IP, IP_MULTICAST_IF, &address, socklen_t(MemoryLayout<in_addr>.size)) == 0 else {
            return false
        }
        var destination = Self.socketAddress(Self.group, port: port)
        return data.withUnsafeBytes { bytes in
            withUnsafePointer(to: &destination) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(descriptor, bytes.baseAddress, bytes.count, 0, $0, Self.addressSize) == bytes.count
                }
            }
        }
    }

    func broadcast(_ data: Data, port: UInt16, on interface: LANInterface) {
        guard interface.supportsBroadcast else { return }
        var destination = Self.socketAddress(in_addr(s_addr: interface.address.s_addr | ~interface.netmask.s_addr), port: port)
        var header = cmsghdr(cmsg_len: socklen_t(MemoryLayout<cmsghdr>.size + MemoryLayout<in_pktinfo>.size),
                             cmsg_level: IPPROTO_IP, cmsg_type: IP_PKTINFO)
        var route = in_pktinfo(ipi_ifindex: interface.index, ipi_spec_dst: interface.address, ipi_addr: in_addr())
        // Match Darwin's CMSG_LEN layout for these two four-byte-aligned types.
        var ancillary = Data(bytes: &header, count: MemoryLayout<cmsghdr>.size)
        ancillary.append(Data(bytes: &route, count: MemoryLayout<in_pktinfo>.size))
        data.withUnsafeBytes { bytes in
            ancillary.withUnsafeMutableBytes { options in
                withUnsafeMutablePointer(to: &destination) { target in
                    var vector = iovec(iov_base: UnsafeMutableRawPointer(mutating: bytes.baseAddress), iov_len: bytes.count)
                    withUnsafeMutablePointer(to: &vector) { vectorPointer in
                        var packet = msghdr(msg_name: UnsafeMutableRawPointer(target), msg_namelen: Self.addressSize,
                                            msg_iov: vectorPointer, msg_iovlen: 1,
                                            msg_control: options.baseAddress, msg_controllen: socklen_t(options.count), msg_flags: 0)
                        _ = sendmsg(descriptor, &packet, 0)
                    }
                }
            }
        }
    }

    @discardableResult
    func listen(until deadline: TimeInterval, receive: (Datagram) -> Bool) -> Bool {
        while true {
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            guard remaining > 0 else { return false }
            var input = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
            let ready = poll(&input, 1, Int32((remaining * 1_000).rounded(.up)))
            if ready < 0 && errno == EINTR { continue }
            guard ready > 0, input.revents & Int16(POLLIN) != 0 else { return false }
            if let packet = read(), receive(packet) { return true }
        }
    }

    private func read() -> Datagram? {
        var source = sockaddr_in()
        var message = msghdr()
        let count = withUnsafeMutablePointer(to: &source) { sourcePointer in
            buffer.withUnsafeMutableBytes { bytes in
                control.withUnsafeMutableBytes { ancillary in
                    var vector = iovec(iov_base: bytes.baseAddress, iov_len: bytes.count)
                    return withUnsafeMutablePointer(to: &vector) { vectorPointer in
                        message.msg_name = UnsafeMutableRawPointer(sourcePointer)
                        message.msg_namelen = Self.addressSize
                        message.msg_iov = vectorPointer
                        message.msg_iovlen = 1
                        message.msg_control = ancillary.baseAddress
                        message.msg_controllen = socklen_t(ancillary.count)
                        return recvmsg(descriptor, &message, MSG_DONTWAIT)
                    }
                }
            }
        }
        guard count > 0, message.msg_flags & MSG_TRUNC == 0 else { return nil }
        let index = control.withUnsafeBytes { bytes -> UInt32? in
            let headerSize = MemoryLayout<cmsghdr>.size
            let packetInfoSize = headerSize + MemoryLayout<in_pktinfo>.size
            guard message.msg_controllen >= packetInfoSize else { return nil }
            let header = bytes.loadUnaligned(as: cmsghdr.self)
            guard header.cmsg_level == IPPROTO_IP, header.cmsg_type == IP_PKTINFO,
                  header.cmsg_len >= packetInfoSize else { return nil }
            return bytes.loadUnaligned(fromByteOffset: headerSize, as: in_pktinfo.self).ipi_ifindex
        }
        return Datagram(data: Data(buffer.prefix(count)), interfaceIndex: index, source: source.sin_addr)
    }

    private static func socketAddress(_ address: in_addr, port: UInt16) -> sockaddr_in {
        var socket = sockaddr_in()
        socket.sin_len = UInt8(addressSize)
        socket.sin_family = sa_family_t(AF_INET)
        socket.sin_port = port.bigEndian
        socket.sin_addr = address
        return socket
    }

    static func addressString(_ address: in_addr) -> String {
        var address = address
        var host = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        guard inet_ntop(AF_INET, &address, &host, socklen_t(host.count)) != nil else { return "" }
        return String(cString: host)
    }
}
