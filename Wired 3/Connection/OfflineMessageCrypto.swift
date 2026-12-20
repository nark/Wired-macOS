//
//  OfflineMessageCrypto.swift
//  Wired 3
//
//  ECIES encryption for offline messages using X25519 + ChaCha20-Poly1305.
//
//  Threat model — what this provides:
//    - Confidentiality of message bodies at rest in the server database
//      against passive inspection by a server administrator.
//    - Integrity of the ciphertext (Poly1305 authentication tag).
//
//  Threat model — what this does NOT provide (yet):
//    - Sender authentication: messages are not signed. The server, which is
//      trusted to attribute the sender, could substitute one. Planned for
//      a future revision (Ed25519 signature over sender/recipient/plaintext).
//    - Recipient public-key authenticity / TOFU: the client refetches the
//      recipient public key on every send and trusts the server's response.
//      A malicious server can MITM new conversations transparently. Planned:
//      persist fingerprints client-side and warn on change.
//
//  In short: confidentiality holds against an honest-but-curious server,
//  not against an actively malicious one.
//
//  Blob format (Base64-encoded):
//    [0x01: 1 byte version]
//    [ephemeral X25519 public key: 32 bytes]
//    [ChaCha20-Poly1305 nonce: 12 bytes]
//    [ciphertext: variable]
//    [Poly1305 authentication tag: 16 bytes]
//
//  Key derivation: HKDF-SHA256(
//    ikm  = X25519(ephemeral_private, recipient_public),
//    salt = ephemeral_public_key_bytes,
//    info = "wired-offline-v1"
//  )
//
//  Hybrid format, for a device that also published an ML-KEM-768 key. A message stored on
//  the server today then stays closed to whoever later breaks elliptic curves:
//    [0x02: 1 byte version]
//    [ephemeral X25519 public key: 32 bytes]
//    [ML-KEM-768 ciphertext: 1088 bytes]
//    [ChaCha20-Poly1305 nonce: 12 bytes]
//    [ciphertext: variable]
//    [Poly1305 authentication tag: 16 bytes]
//
//  Key derivation: HKDF-SHA256(
//    ikm  = X25519(ephemeral_private, recipient_public) || ML-KEM shared secret,
//    salt = ephemeral_public_key_bytes || ML-KEM ciphertext,
//    info = "wired-offline-v2" || recipient X25519 public key || recipient ML-KEM public key
//  )
//

import CryptoKit
import Foundation
import WiredSwift

enum OfflineMessageCrypto {
    private static let blobVersion: UInt8 = 0x01
    private static let hkdfInfo = Data("wired-offline-v1".utf8)
    private static let hybridBlobVersion: UInt8 = 0x02
    private static let hybridHKDFInfo = Data("wired-offline-v2".utf8)

    enum CryptoError: Error {
        case invalidKey
        case invalidBlob
        case unsupportedVersion
        case invalidPlaintext
        case messageTooLong
        /// The message was encrypted for a post-quantum key this device does not hold.
        case missingPostQuantumKey
    }

    /// One device of a recipient: its X25519 key and, if it published one, its ML-KEM-768 key.
    struct Device {
        let key: Data
        let kemKey: Data?
    }

    /// One message encrypted for one device.
    struct Copy {
        let key: Data
        let body: String
    }

    /// Largest encrypted message accepted by the server.
    static let maxBodyBytes = 64 * 1024

    /// Encrypts `plaintext` separately for each key. Invalid keys are ignored, unless all are.
    static func copies(of plaintext: String, for keys: [Data]) throws -> [Copy] {
        try copies(of: plaintext, for: keys.map { Device(key: $0, kemKey: nil) })
    }

    /// Encrypts `plaintext` separately for each device, for both of its keys when it has two.
    /// Invalid devices are ignored, unless all are. A device whose post-quantum key is
    /// malformed is ignored too: falling back to its X25519 key alone would quietly give less
    /// than was asked for.
    static func copies(of plaintext: String, for devices: [Device]) throws -> [Copy] {
        let copies = devices.compactMap { device in
            (try? encrypt(plaintext: plaintext, recipientPublicKeyData: device.key, recipientKEMKeyData: device.kemKey))
                .map { Copy(key: device.key, body: $0) }
        }
        guard !copies.isEmpty else { throw CryptoError.invalidKey }
        guard copies.allSatisfy({ $0.body.utf8.count <= maxBodyBytes }) else { throw CryptoError.messageTooLong }
        return copies
    }

    static func encrypt(plaintext: String, recipientPublicKeyData: Data, recipientKEMKeyData: Data?) throws -> String {
        guard let recipientKEMKeyData else {
            return try encrypt(plaintext: plaintext, recipientPublicKeyData: recipientPublicKeyData)
        }
        guard let plaintextData = plaintext.data(using: .utf8) else {
            throw CryptoError.invalidPlaintext
        }
        let recipientKey = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: recipientPublicKeyData)
        guard let encapsulated = try? WiredMLKEM768.encapsulate(to: recipientKEMKeyData) else {
            throw CryptoError.invalidKey
        }

        let ephemeralKey = Curve25519.KeyAgreement.PrivateKey()
        let ephemeralPubBytes = ephemeralKey.publicKey.rawRepresentation
        let sharedSecret = try ephemeralKey.sharedSecretFromKeyAgreement(with: recipientKey)
        let symmetricKey = hybridKey(sharedSecret: sharedSecret, kemSecret: encapsulated.sharedSecret,
                                     ephemeralKey: ephemeralPubBytes, kemCiphertext: encapsulated.ciphertext,
                                     recipientKey: recipientPublicKeyData, recipientKEMKey: recipientKEMKeyData)
        let sealed = try ChaChaPoly.seal(plaintextData, using: symmetricKey)

        var blob = Data([hybridBlobVersion])
        blob.append(ephemeralPubBytes)             // 32 bytes
        blob.append(encapsulated.ciphertext)       // 1088 bytes
        blob.append(contentsOf: sealed.nonce)      // 12 bytes
        blob.append(sealed.ciphertext)
        blob.append(sealed.tag)                    // 16 bytes

        return blob.base64EncodedString()
    }

    private static func hybridKey(sharedSecret: SharedSecret, kemSecret: Data, ephemeralKey: Data, kemCiphertext: Data,
                                  recipientKey: Data, recipientKEMKey: Data) -> SymmetricKey {
        var material = sharedSecret.withUnsafeBytes { Data($0) }
        material.append(kemSecret)
        defer { material.resetBytes(in: 0..<material.count) }
        return HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: material),
                                      salt: ephemeralKey + kemCiphertext,
                                      info: hybridHKDFInfo + recipientKey + recipientKEMKey,
                                      outputByteCount: 32)
    }

    /// Whether `blob` was encrypted for a post-quantum key as well.
    static func isHybrid(blob: String) -> Bool {
        Data(base64Encoded: blob)?.first == hybridBlobVersion
    }

    static func encrypt(plaintext: String, recipientPublicKeyData: Data) throws -> String {
        guard let plaintextData = plaintext.data(using: .utf8) else {
            throw CryptoError.invalidPlaintext
        }
        let recipientKey = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: recipientPublicKeyData)

        let ephemeralKey = Curve25519.KeyAgreement.PrivateKey()
        let ephemeralPubBytes = ephemeralKey.publicKey.rawRepresentation
        let sharedSecret = try ephemeralKey.sharedSecretFromKeyAgreement(with: recipientKey)
        let symmetricKey = sharedSecret.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: ephemeralPubBytes,
            sharedInfo: hkdfInfo,
            outputByteCount: 32
        )
        let sealed = try ChaChaPoly.seal(plaintextData, using: symmetricKey)

        var blob = Data([blobVersion])
        blob.append(ephemeralPubBytes)           // 32 bytes
        blob.append(contentsOf: sealed.nonce)    // 12 bytes
        blob.append(sealed.ciphertext)
        blob.append(sealed.tag)                  // 16 bytes

        return blob.base64EncodedString()
    }

    static func decrypt(blob: String, privateKey: Curve25519.KeyAgreement.PrivateKey,
                        kemKey: WiredMLKEM768.PrivateKey? = nil) throws -> String {
        guard let data = Data(base64Encoded: blob), data.count > 61 else {
            throw CryptoError.invalidBlob
        }
        if data[0] == hybridBlobVersion {
            guard let kemKey else { throw CryptoError.missingPostQuantumKey }
            return try decryptHybrid(data, privateKey: privateKey, kemKey: kemKey)
        }
        guard data[0] == blobVersion else {
            throw CryptoError.unsupportedVersion
        }

        let ephemeralPubKeyData = data[1..<33]
        let nonceData = data[33..<45]
        let ciphertextAndTag = data[45...]
        guard ciphertextAndTag.count >= 16 else { throw CryptoError.invalidBlob }

        let ephemeralKey = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: ephemeralPubKeyData)
        let sharedSecret = try privateKey.sharedSecretFromKeyAgreement(with: ephemeralKey)
        let symmetricKey = sharedSecret.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: ephemeralPubKeyData,
            sharedInfo: hkdfInfo,
            outputByteCount: 32
        )

        let ciphertext = ciphertextAndTag.dropLast(16)
        let tag = ciphertextAndTag.suffix(16)
        let sealedBox = try ChaChaPoly.SealedBox(
            nonce: ChaChaPoly.Nonce(data: nonceData),
            ciphertext: ciphertext,
            tag: tag
        )
        let plainData = try ChaChaPoly.open(sealedBox, using: symmetricKey)

        guard let result = String(data: plainData, encoding: .utf8) else {
            throw CryptoError.invalidPlaintext
        }
        return result
    }

    private static func decryptHybrid(_ data: Data, privateKey: Curve25519.KeyAgreement.PrivateKey,
                                      kemKey: WiredMLKEM768.PrivateKey) throws -> String {
        let data = Data(data)
        let ciphertextSize = WiredMLKEM768.ciphertextSize
        guard data.count >= 1 + 32 + ciphertextSize + 12 + 16 else { throw CryptoError.invalidBlob }

        let ephemeralPubKeyData = data[1..<33]
        let kemCiphertext = data[33..<(33 + ciphertextSize)]
        let nonceData = data[(33 + ciphertextSize)..<(45 + ciphertextSize)]
        let ciphertextAndTag = data[(45 + ciphertextSize)...]

        let ephemeralKey = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: ephemeralPubKeyData)
        let sharedSecret = try privateKey.sharedSecretFromKeyAgreement(with: ephemeralKey)
        guard let kemSecret = try? kemKey.decapsulate(Data(kemCiphertext)) else { throw CryptoError.invalidBlob }
        let symmetricKey = hybridKey(sharedSecret: sharedSecret, kemSecret: kemSecret,
                                     ephemeralKey: Data(ephemeralPubKeyData), kemCiphertext: Data(kemCiphertext),
                                     recipientKey: privateKey.publicKey.rawRepresentation, recipientKEMKey: kemKey.publicKey)

        let sealedBox = try ChaChaPoly.SealedBox(
            nonce: ChaChaPoly.Nonce(data: nonceData),
            ciphertext: ciphertextAndTag.dropLast(16),
            tag: ciphertextAndTag.suffix(16)
        )
        let plainData = try ChaChaPoly.open(sealedBox, using: symmetricKey)

        guard let result = String(data: plainData, encoding: .utf8) else {
            throw CryptoError.invalidPlaintext
        }
        return result
    }
}
