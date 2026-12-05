import Foundation
import Security

actor SecretStore {
    static let shared = SecretStore()

    private static let service = "com.neolo.HikvisionViewer.recorder"
    private static let olderService = "com.neolo.CameraView.recorder.v2"

    func password(for recorderID: String) throws -> String? {
        let current = query(for: recorderID, service: Self.service)
        if let password = try read(current) { return password }
        guard let legacy = try legacyService(for: recorderID),
              let password = try read(query(for: recorderID, service: legacy)) else { return nil }

        // Leave the original available to earlier builds and preserve any new password saved during migration.
        switch add(password, matching: current) {
        case errSecSuccess: return password
        case errSecDuplicateItem: return try read(current)
        case let status: throw StoreError.writing(status)
        }
    }

    func save(_ password: String, for recorderID: String) throws {
        let current = query(for: recorderID, service: Self.service)
        let update = [kSecValueData as String: Data(password.utf8)]
        var status = SecItemUpdate(current as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            status = add(password, matching: current)
            if status == errSecDuplicateItem {
                status = SecItemUpdate(current as CFDictionary, update as CFDictionary)
            }
        }
        guard status == errSecSuccess else { throw StoreError.writing(status) }
    }

    private func query(for recorderID: String, service: String? = nil) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: recorderID
        ]
        if let service { query[kSecAttrService as String] = service }
        return query
    }

    private func read(_ query: [String: Any]) throws -> String? {
        var query = query
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data,
              let password = String(data: data, encoding: .utf8) else { throw StoreError.reading(status) }
        return password
    }

    private func add(_ password: String, matching query: [String: Any]) -> OSStatus {
        var item = query
        item[kSecValueData as String] = Data(password.utf8)
        return SecItemAdd(item as CFDictionary, nil)
    }

    private func legacyService(for recorderID: String) throws -> String? {
        var search = query(for: recorderID)
        search[kSecReturnAttributes as String] = true
        search[kSecMatchLimit as String] = kSecMatchLimitAll
        var result: CFTypeRef?
        let status = SecItemCopyMatching(search as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let items = result as? [[String: Any]] else { throw StoreError.reading(status) }

        let prefix = Self.service + "."
        let candidates = items.compactMap { item -> (service: String, modified: Date, build: Int)? in
            guard let service = item[kSecAttrService as String] as? String else { return nil }
            let build: Int
            if service == Self.olderService {
                build = 0
            } else if service.hasPrefix(prefix) {
                let suffix = service.dropFirst(prefix.count)
                if suffix == "dev" { build = 0 }
                else if let version = Int(suffix), version > 0 { build = version }
                else { return nil }
            } else { return nil }
            let modified = item[kSecAttrModificationDate as String] as? Date
                ?? item[kSecAttrCreationDate as String] as? Date ?? .distantPast
            return (service, modified, build)
        }
        return candidates.max {
            $0.modified == $1.modified ? $0.build < $1.build : $0.modified < $1.modified
        }?.service
    }

    private enum StoreError: LocalizedError {
        case reading(OSStatus), writing(OSStatus)

        var errorDescription: String? {
            let status: OSStatus
            let message: String
            switch self {
            case .reading(let code): (status, message) = (code, "Could not read the recorder password from Keychain.")
            case .writing(let code): (status, message) = (code, "Could not save the recorder password in Keychain.")
            }
            if [errSecAuthFailed, errSecUserCanceled, errSecInteractionNotAllowed].contains(status) {
                return "Keychain access was denied. Try connecting again to allow access."
            }
            return message
        }
    }
}
