import CommonCrypto
import CryptoKit
import Foundation
import Security

enum SADPSetupCrypto {
    enum Failure: LocalizedError {
        case invalidChallenge, invalidPassword, invalidSalt, encryption

        var errorDescription: String? {
            switch self {
            case .invalidChallenge: return "The camera returned an invalid activation challenge."
            case .invalidPassword: return "Use an administrator password of 8–16 printable characters."
            case .invalidSalt: return "The camera returned unsupported network authentication parameters."
            case .encryption: return "Could not prepare the encrypted device request."
            }
        }
    }

    struct ActivationKey {
        let publicKey: Data
        private let privateKey: SecKey

        init() throws {
            // SADP's activation exchange requires a temporary 1024-bit PKCS#1 RSA key.
            let attributes: [String: Any] = [
                kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
                kSecAttrKeySizeInBits as String: 1024
            ]
            guard let key = SecKeyCreateRandomKey(attributes as CFDictionary, nil),
                  let publicKey = SecKeyCopyPublicKey(key),
                  let exported = SecKeyCopyExternalRepresentation(publicKey, nil) else { throw Failure.encryption }
            self.privateKey = key
            self.publicKey = exported as Data
        }

        func decrypt(_ challenge: Data) throws -> Data {
            guard challenge.count == SecKeyGetBlockSize(privateKey),
                  let bytes = SecKeyCreateDecryptedData(privateKey, .rsaEncryptionPKCS1, challenge as CFData, nil) else {
                throw Failure.invalidChallenge
            }
            return bytes as Data
        }
    }

    static func acceptsNewPassword(_ password: String) -> Bool {
        (8...16).contains(password.utf8.count) && password.utf8.allSatisfy { (32...126).contains($0) }
    }

    static func activationPassword(_ password: String, challenge: Data) throws -> String {
        guard acceptsNewPassword(password) else { throw Failure.invalidPassword }
        guard challenge.count >= 16 else { throw Failure.invalidChallenge }
        let key = Data(challenge.prefix(16))
        var payload = key
        payload.append(contentsOf: password.utf8)
        payload.append(Data(repeating: 0, count: 32 - payload.count))
        return try encrypt(payload, key: key)
    }

    static func networkPassword(_ password: String, salt: String?, id: UUID) throws -> String {
        let encodedPassword: Data
        if let salt {
            guard salt.utf8.count == 64, salt.utf8.allSatisfy({
                (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
            }) else { throw Failure.invalidSalt }
            let salted = SHA256.hash(data: Data(("admin" + salt + password).utf8))
            encodedPassword = Data(salted.map { String(format: "%02x", $0) }.joined().utf8)
        } else {
            encodedPassword = Data(password.utf8)
        }

        // SADP network updates use this digest to encrypt the request ID together with the proof.
        let digest = Data(Insecure.MD5.hash(data: encodedPassword))
        var payload = digest
        payload.append(contentsOf: (";" + id.uuidString).utf8)
        payload.append(Data(repeating: 0, count: 64 - payload.count))
        return try encrypt(payload, key: digest)
    }

    private static func encrypt(_ data: Data, key: Data) throws -> String {
        var encrypted = Data(count: data.count)
        var written = 0
        let status = encrypted.withUnsafeMutableBytes { output in
            data.withUnsafeBytes { input in
                key.withUnsafeBytes { keyBytes in
                    CCCrypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionECBMode),
                            keyBytes.baseAddress, keyBytes.count, nil, input.baseAddress, input.count,
                            output.baseAddress, output.count, &written)
                }
            }
        }
        guard status == kCCSuccess, written == data.count else { throw Failure.encryption }
        return encrypted.base64EncodedString()
    }
}
