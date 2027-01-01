import Foundation
import Security

/// Asks Apple whether a certificate was revoked. iOS does the asking, the same way it does before it opens an app, and
/// Apple only learns the serial number of the certificate.
public enum StandingCheck {
    /// Nil when there is no answer to be had, for instance without a connection.
    @concurrent
    public static func standing(of stored: StoredCertificate) async -> StoredCertificate.Standing? {
        let chain = ([stored.certificate] + stored.authorities).compactMap {
            SecCertificateCreateWithData(nil, $0 as CFData)
        }
        // Without an answer the check has to fail. Otherwise no connection would look the same as "all is well".
        let options = CFOptionFlags(kSecRevocationOCSPMethod | kSecRevocationRequirePositiveResponse)
        var trust: SecTrust?
        guard let root = chain.last, let revocation = SecPolicyCreateRevocation(options),
              SecTrustCreateWithCertificates(
                  chain as CFArray, [SecPolicyCreateBasicX509(), revocation] as CFArray, &trust
              ) == errSecSuccess, let trust
        else { return nil }
        SecTrustSetAnchorCertificates(trust, [root] as CFArray)
        SecTrustSetNetworkFetchAllowed(trust, true)

        var error: CFError?
        let isTrusted = SecTrustEvaluateWithError(trust, &error)
        let details = SecTrustCopyResult(trust) as? [String: Any]
        return standing(
            isTrusted: isTrusted, wasChecked: details?[kSecTrustRevocationChecked as String] as? Bool == true,
            error: error.map { OSStatus(CFErrorGetCode($0)) }
        )
    }

    static func standing(isTrusted: Bool, wasChecked: Bool, error: OSStatus?) -> StoredCertificate.Standing? {
        if error == errSecCertificateRevoked { return .revoked }
        return isTrusted && wasChecked ? .good : nil
    }
}
