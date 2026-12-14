// EarSwitch - crypto helpers shared by pairing and message signing.
// Must match android/.../Crypto.kt exactly (see PROTOCOL.md).

import Foundation
import CryptoKit
import Security

enum Crypto {
    static func randomBytes(_ n: Int) -> Data {
        var d = Data(count: n)
        _ = d.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, n, $0.baseAddress!) }
        return d
    }

    static func randomHex(_ n: Int) -> String {
        randomBytes(n).map { String(format: "%02x", $0) }.joined()
    }

    static func hmac(_ key: Data, _ msg: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: msg, using: SymmetricKey(data: key)))
    }

    static func hmac(_ key: Data, _ text: String) -> Data {
        hmac(key, Data(text.utf8))
    }

    /// Short tag: first 16 bytes of HMAC-SHA256, base64 (24 chars).
    static func tag(_ key: Data, _ text: String) -> String {
        hmac(key, text).prefix(16).base64EncodedString()
    }

    /// K = HMAC-SHA256(key: code, msg: Z || phonePub || macPub)
    static func pairKey(code: String, shared: Data, phonePub: Data, macPub: Data) -> Data {
        hmac(Data(code.utf8), shared + phonePub + macPub)
    }

    /// Fresh P-256 key pair: (private key, 65-byte uncompressed public key).
    static func newKeyPair() -> (P256.KeyAgreement.PrivateKey, Data) {
        let k = P256.KeyAgreement.PrivateKey()
        return (k, k.publicKey.x963Representation)
    }

    /// ECDH shared secret (raw 32-byte X coordinate).
    static func ecdh(_ priv: P256.KeyAgreement.PrivateKey, _ otherPub: Data) throws -> Data {
        let pub = try P256.KeyAgreement.PublicKey(x963Representation: otherPub)
        let secret = try priv.sharedSecretFromKeyAgreement(with: pub)
        return secret.withUnsafeBytes { Data($0) }
    }

    /// Constant-time string compare.
    static func same(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        guard x.count == y.count else { return false }
        var r: UInt8 = 0
        for i in 0..<x.count { r |= x[i] ^ y[i] }
        return r == 0
    }
}
