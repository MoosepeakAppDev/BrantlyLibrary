#if os(macOS)
import Foundation
import Security
import Testing
@testable import Brantly_Digital_Library

@Suite("Localhost certificate")
struct LocalhostCertificateTests {
    /// Builds a certificate with an in-memory key; nothing is written to the keychain.
    private func makeCertificate(validDays: Double = 820) throws -> SecCertificate {
        let attributes: [String: Any] = [kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom, kSecAttrKeySizeInBits as String: 256]
        let privateKey = try #require(SecKeyCreateRandomKey(attributes as CFDictionary, nil))
        let publicKey = try #require(SecKeyCopyPublicKey(privateKey))
        let publicBytes = try #require(SecKeyCopyExternalRepresentation(publicKey, nil) as Data?)
        let der = try LocalhostCertificate.makeCertificate(
            publicKey: publicBytes,
            notBefore: Date().addingTimeInterval(-86_400),
            notAfter: Date().addingTimeInterval(validDays * 86_400)
        ) { tbs in
            try #require(SecKeyCreateSignature(privateKey, .ecdsaSignatureMessageX962SHA256, tbs as CFData, nil) as Data?)
        }
        return try #require(SecCertificateCreateWithData(nil, der as CFData))
    }

    private func evaluate(_ certificate: SecCertificate, host: String) throws -> Bool {
        var trust: SecTrust?
        #expect(SecTrustCreateWithCertificates(certificate, SecPolicyCreateSSL(true, host as CFString), &trust) == errSecSuccess)
        let evaluated = try #require(trust)
        // Anchor to the certificate itself, as trusting it in Keychain does.
        SecTrustSetAnchorCertificates(evaluated, [certificate] as CFArray)
        SecTrustSetAnchorCertificatesOnly(evaluated, true)
        return SecTrustEvaluateWithError(evaluated, nil)
    }

    @Test func isAValidTLSServerCertificateForLocalhost() throws {
        let certificate = try makeCertificate()
        #expect(SecCertificateCopySubjectSummary(certificate) as String? == "localhost")
        #expect(try evaluate(certificate, host: "localhost"))
        #expect(try evaluate(certificate, host: "127.0.0.1"))
    }

    @Test func isNotValidForOtherHosts() throws {
        #expect(try !evaluate(makeCertificate(), host: "example.com"))
    }

    @Test func respectsApplesValidityLimit() throws {
        #expect(try !evaluate(makeCertificate(validDays: 900), host: "localhost"))
    }

    @Test func encodesLongLengthsAndOIDs() {
        #expect(DER.element(0x04, Data(count: 200)).prefix(3) == Data([0x04, 0x81, 200]))
        #expect(DER.oid([1, 2, 840, 10045, 2, 1]) == Data([0x06, 0x07, 0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x02, 0x01]))
        #expect(DER.integer(Data([0x80])) == Data([0x02, 0x02, 0x00, 0x80]))
    }
}
#endif
