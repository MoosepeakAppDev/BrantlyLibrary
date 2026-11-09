// Creates and trusts the certificate for WordIntegrationServer; trust settings are macOS-only.
#if os(macOS)
import Foundation
import Security
import CryptoKit

nonisolated enum LocalhostCertificateError: LocalizedError {
    case keychain(String, OSStatus)
    case invalidCertificate

    var errorDescription: String? {
        switch self {
        case .keychain(let step, let status):
            let reason = SecCopyErrorMessageString(status, nil) as String? ?? "error \(status)"
            return "Could not \(step): \(reason)."
        case .invalidCertificate:
            return "The localhost certificate could not be created."
        }
    }
}

/// The certificate Word uses to connect to Brantly Cite at https://localhost:3000.
///
/// Each Mac gets its own self-signed certificate. Its private key stays in the login keychain
/// and is only valid for localhost, so trusting it does not let it vouch for any other site.
nonisolated enum LocalhostCertificate {
    static let label = "Brantly Cite localhost"
    private static let keyTag = Data("dev.brantly.cite.localhost".utf8)
    private static let expiryKey = "localhostCertificateExpiry"
    /// Apple accepts at most 825 days for TLS certificates from user-trusted roots.
    private static let validDays = 820

    // MARK: Keychain

    /// The identity for the HTTPS listener, created on first use and replaced before it expires.
    static func identity() throws -> SecIdentity {
        if let expiry = UserDefaults.standard.object(forKey: expiryKey) as? Date,
           expiry.timeIntervalSinceNow > 30 * 86_400,
           let existing = findIdentity() {
            return existing
        }
        removeExisting()
        return try createIdentity()
    }

    static func certificate() throws -> SecCertificate {
        var certificate: SecCertificate?
        let status = SecIdentityCopyCertificate(try identity(), &certificate)
        guard status == errSecSuccess, let certificate else { throw LocalhostCertificateError.keychain("read the certificate", status) }
        return certificate
    }

    /// Whether macOS, and therefore Word, trusts the certificate for https://localhost.
    static func isTrusted() -> Bool {
        guard let certificate = try? certificate() else { return false }
        var trust: SecTrust?
        guard SecTrustCreateWithCertificates(certificate, SecPolicyCreateSSL(true, "localhost" as CFString), &trust) == errSecSuccess,
              let trust else { return false }
        return SecTrustEvaluateWithError(trust, nil)
    }

    /// Marks the certificate as trusted for TLS. macOS asks for the user's password.
    static func trust() throws {
        let certificate = try certificate()
        // Trust settings reject a policy that names a host; the certificate itself is limited to
        // localhost by its subject alternative names.
        let sslOnly: [[String: Any]] = [[
            kSecTrustSettingsPolicy as String: SecPolicyCreateSSL(true, nil),
            kSecTrustSettingsResult as String: NSNumber(value: SecTrustSettingsResult.trustRoot.rawValue)
        ]]
        var status = SecTrustSettingsSetTrustSettings(certificate, .user, sslOnly as CFArray)
        if status == errSecParam {
            // Equivalent to "Always Trust" in Keychain Access.
            status = SecTrustSettingsSetTrustSettings(certificate, .user, nil)
        }
        guard status == errSecSuccess else { throw LocalhostCertificateError.keychain("trust the certificate", status) }
    }

    /// DER bytes, for users who need to trust the certificate manually in Keychain Access.
    static func certificateData() throws -> Data {
        SecCertificateCopyData(try certificate()) as Data
    }

    private static func findIdentity() -> SecIdentity? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassIdentity,
            kSecAttrLabel as String: label,
            kSecReturnRef as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let result,
              CFGetTypeID(result) == SecIdentityGetTypeID() else { return nil }
        return (result as! SecIdentity)
    }

    private static func removeExisting() {
        for itemClass in [kSecClassCertificate, kSecClassKey] {
            let query: [String: Any] = [kSecClass as String: itemClass, kSecAttrLabel as String: label]
            SecItemDelete(query as CFDictionary)
        }
    }

    private static func createIdentity() throws -> SecIdentity {
        let attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeySizeInBits as String: 256,
            kSecPrivateKeyAttrs as String: [
                kSecAttrIsPermanent as String: true,
                kSecAttrLabel as String: label,
                kSecAttrApplicationTag as String: keyTag
            ]
        ]
        var error: Unmanaged<CFError>?
        guard let privateKey = SecKeyCreateRandomKey(attributes as CFDictionary, &error),
              let publicKey = SecKeyCopyPublicKey(privateKey),
              let publicBytes = SecKeyCopyExternalRepresentation(publicKey, &error) as Data? else {
            throw LocalhostCertificateError.keychain("create the certificate key", errSecParam)
        }
        let notBefore = Date().addingTimeInterval(-86_400)
        let notAfter = Date().addingTimeInterval(TimeInterval(validDays) * 86_400)
        let der = try makeCertificate(publicKey: publicBytes, notBefore: notBefore, notAfter: notAfter) { tbs in
            guard let signature = SecKeyCreateSignature(privateKey, .ecdsaSignatureMessageX962SHA256, tbs as CFData, &error) else {
                throw LocalhostCertificateError.invalidCertificate
            }
            return signature as Data
        }
        guard let certificate = SecCertificateCreateWithData(nil, der as CFData) else { throw LocalhostCertificateError.invalidCertificate }
        let add: [String: Any] = [
            kSecClass as String: kSecClassCertificate,
            kSecValueRef as String: certificate,
            kSecAttrLabel as String: label
        ]
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess || status == errSecDuplicateItem else {
            throw LocalhostCertificateError.keychain("save the certificate", status)
        }
        var identity: SecIdentity?
        let identityStatus = SecIdentityCreateWithCertificate(nil, certificate, &identity)
        guard identityStatus == errSecSuccess, let identity else {
            throw LocalhostCertificateError.keychain("pair the certificate with its key", identityStatus)
        }
        UserDefaults.standard.set(notAfter, forKey: expiryKey)
        return identity
    }

    // MARK: Certificate structure

    /// Builds a self-signed X.509 v3 certificate for localhost (DNS localhost, 127.0.0.1, ::1)
    /// that macOS accepts for TLS: ECDSA P-256, server-auth usage, and under 825 days.
    /// - Parameters:
    ///   - publicKey: Uncompressed P-256 point (65 bytes) from `SecKeyCopyExternalRepresentation`.
    ///   - sign: Signs the to-be-signed bytes with ECDSA SHA-256, returning a DER signature.
    static func makeCertificate(publicKey: Data, notBefore: Date, notAfter: Date, sign: (Data) throws -> Data) throws -> Data {
        var serial = Data((0..<16).map { _ in UInt8.random(in: 0...255) })
        serial[0] = (serial[0] & 0x7F) | 0x01 // Positive and without a leading zero byte.

        let signatureAlgorithm = DER.sequence([DER.oid([1, 2, 840, 10045, 4, 3, 2])])
        let name = DER.sequence([
            DER.set([DER.sequence([DER.oid([2, 5, 4, 3]), DER.utf8("localhost")])]),
            DER.set([DER.sequence([DER.oid([2, 5, 4, 10]), DER.utf8("Brantly Cite")])])
        ])
        let publicKeyInfo = DER.sequence([
            DER.sequence([DER.oid([1, 2, 840, 10045, 2, 1]), DER.oid([1, 2, 840, 10045, 3, 1, 7])]),
            DER.bitString(publicKey)
        ])
        let alternativeNames = DER.sequence([
            DER.element(0x82, Data("localhost".utf8)),
            DER.element(0x87, Data([127, 0, 0, 1])),
            DER.element(0x87, Data(repeating: 0, count: 15) + Data([1]))
        ])
        let keyIdentifier = Data(Insecure.SHA1.hash(data: publicKey))
        let extensions = DER.sequence([
            DER.extensionField([2, 5, 29, 19], critical: true, value: DER.sequence([])),
            DER.extensionField([2, 5, 29, 15], critical: true, value: DER.element(0x03, Data([0x07, 0x80]))),
            DER.extensionField([2, 5, 29, 37], critical: false, value: DER.sequence([DER.oid([1, 3, 6, 1, 5, 5, 7, 3, 1])])),
            DER.extensionField([2, 5, 29, 17], critical: false, value: alternativeNames),
            DER.extensionField([2, 5, 29, 14], critical: false, value: DER.element(0x04, keyIdentifier))
        ])
        let tbs = DER.sequence([
            DER.element(0xA0, DER.integer(Data([2]))),
            DER.integer(serial),
            signatureAlgorithm,
            name,
            DER.sequence([DER.time(notBefore), DER.time(notAfter)]),
            name,
            publicKeyInfo,
            DER.element(0xA3, extensions)
        ])
        return DER.sequence([tbs, signatureAlgorithm, DER.bitString(try sign(tbs))])
    }
}

/// Minimal DER encoding for the certificate fields above.
nonisolated enum DER {
    static func element(_ tag: UInt8, _ content: Data) -> Data {
        var data = Data([tag])
        if content.count < 0x80 {
            data.append(UInt8(content.count))
        } else {
            var length = content.count
            var bytes: [UInt8] = []
            while length > 0 {
                bytes.insert(UInt8(length & 0xFF), at: 0)
                length >>= 8
            }
            data.append(0x80 | UInt8(bytes.count))
            data.append(contentsOf: bytes)
        }
        return data + content
    }

    static func sequence(_ items: [Data]) -> Data { element(0x30, items.reduce(Data(), +)) }
    static func set(_ items: [Data]) -> Data { element(0x31, items.reduce(Data(), +)) }
    static func utf8(_ text: String) -> Data { element(0x0C, Data(text.utf8)) }
    static func bitString(_ bytes: Data) -> Data { element(0x03, Data([0]) + bytes) }
    static func boolean(_ value: Bool) -> Data { element(0x01, Data([value ? 0xFF : 0x00])) }

    static func integer(_ bytes: Data) -> Data {
        // A leading high bit would read as negative.
        element(0x02, (bytes.first ?? 0) & 0x80 != 0 ? Data([0]) + bytes : bytes)
    }

    static func oid(_ arcs: [UInt]) -> Data {
        var bytes: [UInt8] = [UInt8(arcs[0] * 40 + arcs[1])]
        for arc in arcs.dropFirst(2) {
            var value = arc
            var encoded = [UInt8(value & 0x7F)]
            value >>= 7
            while value > 0 {
                encoded.insert(UInt8(value & 0x7F) | 0x80, at: 0)
                value >>= 7
            }
            bytes += encoded
        }
        return element(0x06, Data(bytes))
    }

    /// UTCTime, valid for dates before 2050.
    static func time(_ date: Date) -> Data {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyMMddHHmmss'Z'"
        return element(0x17, Data(formatter.string(from: date).utf8))
    }

    static func extensionField(_ oid: [UInt], critical: Bool, value: Data) -> Data {
        sequence([self.oid(oid)] + (critical ? [boolean(true)] : []) + [element(0x04, value)])
    }
}
#endif
