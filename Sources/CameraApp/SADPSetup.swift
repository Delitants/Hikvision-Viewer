import Foundation

enum SADPSetup {
    enum Change: Sendable {
        case activate
        case network(SADPAddressing)

        func matches(_ device: SADPDevice) -> Bool {
            guard device.activation == .active else { return false }
            switch self {
            case .activate: return true
            case .network(let addressing): return addressing.matches(device)
            }
        }
    }

    struct Outcome: Sendable {
        let device: DiscoveredHikvisionDevice?
        let verified: Bool
        let acknowledged: Bool
    }

    enum Failure: LocalizedError {
        case unavailable, missingIdentity, notFound, missingInterface, stateChanged, addressInUse
        case noChallenge, notSent, missingNetworkSettings
        case rejected(SADPSetupMessage.Result)

        var errorDescription: String? {
            switch self {
            case .unavailable: return "Could not open LAN discovery. Check your connection and Local Network access."
            case .missingIdentity: return "The camera did not report a serial number. Search the LAN again."
            case .notFound: return "The selected device did not reply. Check its network connection and search again."
            case .missingInterface: return "Could not identify the LAN connection to the selected device. Search again."
            case .stateChanged: return "The device’s activation status changed. Check its current status before continuing."
            case .addressInUse: return "That address is already used by this Mac or another discovered device on this LAN."
            case .noChallenge: return "The camera did not answer the activation request. Check its status and try again."
            case .notSent: return "Could not send the request on the selected device’s LAN connection."
            case .missingNetworkSettings: return "The device did not report the settings required for encrypted network setup."
            case .rejected(let result):
                switch result {
                case .weakPassword: return "The camera rejected this password as too weak. Choose a stronger password."
                case .alreadyActive: return "The camera is already active. Check its status to continue."
                case .notActive: return "The camera needs to be activated first."
                case .passwordError: return "The camera rejected the administrator password."
                case .locked: return "The camera temporarily locked administrator access. Try again after it unlocks."
                default: return "The camera rejected the request. Check its status and settings."
                }
            }
        }
    }

    static func apply(_ change: Change, to selected: SADPDevice, password: String) async throws -> Outcome {
        try await Task.detached(priority: .userInitiated) {
            try applyOnLAN(change, to: selected, password: password)
        }.value
    }

    private static func applyOnLAN(_ change: Change, to selected: SADPDevice, password: String) throws -> Outcome {
        guard let serial = selected.serialNumber, !serial.isEmpty else { throw Failure.missingIdentity }
        guard let socket = LANSocket(listenPort: SADPDiscovery.port) else { throw Failure.unavailable }
        // A static assignment needs the complete scan to check for a known address collision.
        let devices = SADPDiscovery.scan(on: socket) { device in
            if case .network(.manual) = change { return false }
            return device.isSameDevice(as: selected)
        }
        guard let found = devices.first(where: { $0.device.isSameDevice(as: selected) }) else { throw Failure.notFound }
        guard let interface = socket.interfaces.first(where: { $0.index == found.interfaceIndex }) else {
            throw Failure.missingInterface
        }

        let id = UUID()
        let outcome: SADPSetupMessage.Reply?
        switch change {
        case .activate:
            guard found.device.activation == .inactive else { throw Failure.stateChanged }
            outcome = try activate(found.device, password: password, id: id, socket: socket, interface: interface)
        case .network(let addressing):
            guard found.device.activation == .active else { throw Failure.stateChanged }
            if case .manual(let settings) = addressing,
               socket.interfaces.contains(where: { $0.addressString == settings.address }) ||
               devices.contains(where: {
                   $0.id != found.id && $0.interfaceIndex == interface.index && $0.device.address == settings.address
               }) {
                throw Failure.addressInUse
            }
            if addressing.matches(found.device) { return Outcome(device: found, verified: true, acknowledged: false) }
            guard found.device.network.supportsEncryptedUpdates else { throw Failure.missingNetworkSettings }
            let proof = try SADPSetupCrypto.networkPassword(password, salt: found.device.network.salt, id: id)
            guard let request = SADPSetupMessage.networkUpdate(id: id, device: found.device, addressing: addressing, proof: proof) else {
                throw Failure.missingNetworkSettings
            }
            outcome = try requestReply(request, id: id, command: .update, device: found.device, socket: socket, interface: interface)
        }

        if let result = outcome?.result, result != .success && result != .unknown {
            throw Failure.rejected(result)
        }

        // A camera may apply a change and move addresses before its acknowledgement arrives.
        // Retry only discovery. A password-bearing write is sent once on the identified interface.
        var latest: DiscoveredHikvisionDevice?
        for _ in 0..<2 {
            let devices = SADPDiscovery.scan(on: socket)
            if let confirmed = devices.first(where: { $0.device.isSameDevice(as: selected) }) {
                latest = confirmed
                if change.matches(confirmed.device) {
                    if case .network(.dhcp) = change, !confirmed.hasLocalAddress { continue }
                    break
                }
            }
        }
        return Outcome(device: latest, verified: latest.map { change.matches($0.device) } == true,
                       acknowledged: outcome?.result == .success)
    }

    private static func activate(_ device: SADPDevice, password: String, id: UUID,
                                 socket: LANSocket, interface: LANInterface) throws -> SADPSetupMessage.Reply? {
        guard SADPSetupCrypto.acceptsNewPassword(password) else { throw SADPSetupCrypto.Failure.invalidPassword }
        let key = try SADPSetupCrypto.ActivationKey()
        let exchangeID = UUID()
        let request = SADPSetupMessage.challengeRequest(id: exchangeID, device: device, publicKey: key.publicKey)
        guard let reply = try requestReply(request, id: exchangeID, command: .exchange,
                                           device: device, socket: socket, interface: interface) else {
            throw Failure.noChallenge
        }
        guard reply.result == .success else { throw Failure.rejected(reply.result) }
        guard let encryptedChallenge = reply.challenge else { throw SADPSetupCrypto.Failure.invalidChallenge }
        let challenge = try key.decrypt(encryptedChallenge)
        let proof = try SADPSetupCrypto.activationPassword(password, challenge: challenge)
        let activation = SADPSetupMessage.activation(id: id, device: device, proof: proof)
        return try requestReply(activation, id: id, command: .activate, device: device, socket: socket, interface: interface)
    }

    private static func requestReply(_ request: Data, id: UUID, command: SADPSetupMessage.Command, device: SADPDevice,
                                     socket: LANSocket, interface: LANInterface) throws -> SADPSetupMessage.Reply? {
        guard socket.multicast(request, port: SADPDiscovery.port, on: interface) else { throw Failure.notSent }
        var reply: SADPSetupMessage.Reply?
        socket.listen(until: ProcessInfo.processInfo.systemUptime + 3.4) { packet in
            guard packet.interfaceIndex == interface.index else { return false }
            reply = SADPSetupMessage.reply(packet.data, to: id, command: command, deviceID: device.id)
            return reply != nil
        }
        return reply
    }
}
