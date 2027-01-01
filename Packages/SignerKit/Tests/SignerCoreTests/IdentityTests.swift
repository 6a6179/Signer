import Foundation
import Security
@testable import SignerCore
import SignerMachO
import SignerTestSupport
import Testing

struct IdentityTests {
    @Test(arguments: [
        [],
        ["-keypbe", "PBE-SHA1-3DES", "-certpbe", "PBE-SHA1-RC2-40", "-macalg", "sha1"],
    ])
    func readsIdentityFiles(options: [String]) throws {
        let file = try TestIdentity.shared.get().file(password: "Pa$$ w0rd!", options: options)
        let identity = try SigningIdentity(p12: file, password: "Pa$$ w0rd!")
        #expect(identity.certificate.commonName == TestIdentity.commonName)
        #expect(identity.teamID == "TEAM123456")
        #expect(identity.authorities.map(\.commonName) == ["Test Developer Relations", "Test Root"])
        #expect(throws: SigningIdentity.Problem.wrongPassword) { try SigningIdentity(p12: file, password: "wrong") }
    }

    /// macOS gives them back in an order of its own, so each of them has to be found.
    @Test func findsTheRightOneAmongSeveral() throws {
        let all = try [TestIdentity.shared.get(), TestIdentity(), TestIdentity()]
        let file = try TestIdentity.file(all, password: "secret")
        for test in all {
            let identity = try SigningIdentity(p12: file, password: "secret", wanted: [Data("x".utf8), test.certificate])
            #expect(identity.certificate.encoded == test.certificate)
            // The key has to be the one that belongs to it.
            let message = Data("message".utf8), publicKey = try #require(SecKeyCopyPublicKey(test.key))
            #expect(try SecKeyVerifySignature(
                publicKey, .rsaSignatureMessagePKCS1v15SHA256, message as CFData, identity.signature(for: message) as CFData,
                nil
            ))
        }
        let any = try SigningIdentity(p12: file, password: "secret", wanted: [Data("x".utf8)])
        #expect(all.map(\.certificate).contains(any.certificate.encoded))
    }

    // There is no test for a .p12 without a password: macOS refuses those, while iOS reads them. That was tried in the
    // iOS 26.5 simulator, with files from two versions of openssl.

    @Test func refusesOtherFiles() {
        for file in [Data(), Data("hello".utf8), Data(count: 1000)] {
            #expect(throws: SigningIdentity.Problem.notAnIdentity) { try SigningIdentity(p12: file, password: "") }
        }
    }

    @Test func refusesCertificatesThatAreNotFromApple() throws {
        let test = try TestIdentity.shared.get()
        #expect(throws: SigningIdentity.Problem.notFromApple) {
            try SigningIdentity(key: test.key, certificate: test.certificate)
        }
    }

    @Test func knowsAllOfApplesCertificates() {
        #expect(AppleAuthorities.certificates.count == 7)
        #expect(AppleAuthorities.certificates.allSatisfy { $0.expires > .now })
        let roots = AppleAuthorities.certificates.filter { $0.issuer == $0.subject }
        #expect(roots.map(\.commonName) == ["Apple Root CA", "Apple Root CA - G3"])
    }

    /// Apple's compiler for requirements has to come to the same bytes from the text.
    @Test func writesRequirementsLikeApple() throws {
        for (identifier, name) in [("a.b", "Nobody"), ("com.example.app", TestIdentity.commonName), ("abc", "Zoe & Co")] {
            try Programs.withFolder { folder in
                let output = folder.appending(path: "requirement")
                // The brackets are how Apple's signer groups it. Without them the compiler starts from the other end.
                let text = "designated => identifier \"\(identifier)\" and (anchor apple generic and "
                    + "(certificate leaf[subject.CN] = \"\(name)\" and "
                    + "certificate 1[field.1.2.840.113635.100.6.2.1] /* exists */))"
                try Programs.run("/usr/bin/csreq", ["-r=\(text)", "-b", output.path])
                #expect(try Requirements.designated(identifier: identifier, commonName: name) == Data(contentsOf: output))
            }
        }
    }

    /// Signs with a made-up developer, and lets openssl and Apple's tool look at the result.
    @Test func signsAsADeveloper() throws {
        let identity = try TestIdentity.identity()
        let date = Date(timeIntervalSince1970: 1_790_000_000)
        try Programs.withFolder { folder in
            let file = folder.appending(path: "program")
            try Programs.write(.program, to: file)
            let contents = SignatureContents(identifier: "a.b", entitlements: CodeSignerTests.entitlements)
            try CodeSigner(identity: identity, date: date).sign(file, as: contents)

            let slice = try #require(MachOFile(contentsOf: file).slices.first)
            #expect(CodeSignature.problems(of: slice) == [])
            let signature = try #require(try CodeSignature(of: slice))
            #expect(signature.entitlements == CodeSignerTests.entitlements)
            #expect(signature.directories.map(\.teamID) == ["TEAM123456"])

            let message = folder.appending(path: "message"), directory = folder.appending(path: "directory")
            let root = folder.appending(path: "root.pem")
            try #require(signature.blobs[Slot.cms]).dropFirst(8).write(to: message)
            try #require(signature.directories.first).encoded.write(to: directory)
            let rootText = try TestIdentity.shared.get().root.base64EncodedString(options: .lineLength64Characters)
            try Data("-----BEGIN CERTIFICATE-----\n\(rootText)\n-----END CERTIFICATE-----\n".utf8).write(to: root)
            let verdict = try Programs.run("/usr/bin/openssl", [
                "cms", "-verify", "-inform", "DER", "-in", message.path, "-content", directory.path, "-binary",
                "-CAfile", root.path, "-purpose", "any", "-out", "/dev/null",
            ])
            #expect(verdict.contains("Verification successful"))

            try Self.askApple(about: Data(contentsOf: message), signing: Data(contentsOf: directory))

            let description = try Programs.run("/usr/bin/codesign", ["-dvvvv", "-r-", file.path])
            for line in [
                "Identifier=a.b", "TeamIdentifier=TEAM123456", "flags=0x0(none)", "Page size=16384",
                "certificate leaf[subject.CN] = \"\(TestIdentity.commonName)\"",
            ] {
                #expect(description.contains(line), "\(line) is not in \(description)")
            }
        }
    }

    /// Apple's own reader for these messages, which codesign uses as well. It has to find the signature valid, and only
    /// be unhappy that nobody trusts the made-up root. It does not save the certificates anywhere, unlike
    /// `security cms -D`; the keychain was compared before and after.
    private static func askApple(about message: Data, signing contents: Data) throws {
        var created: CMSDecoder?
        try #require(CMSDecoderCreate(&created) == errSecSuccess)
        let decoder = try #require(created)
        let updated = message.withUnsafeBytes { CMSDecoderUpdateMessage(decoder, $0.baseAddress!, $0.count) }
        #expect(updated == errSecSuccess)
        #expect(CMSDecoderSetDetachedContent(decoder, contents as CFData) == errSecSuccess)
        #expect(CMSDecoderFinalizeMessage(decoder) == errSecSuccess)

        var signers = 0
        #expect(CMSDecoderGetNumSigners(decoder, &signers) == errSecSuccess)
        #expect(signers == 1)
        var status = CMSSignerStatus.unsigned, trust: SecTrust?, verdict: OSStatus = 0
        let policy = SecPolicyCreateBasicX509()
        #expect(CMSDecoderCopySignerStatus(decoder, 0, policy, false, &status, &trust, &verdict) == errSecSuccess)
        #expect(status == .valid)

        // With the made-up root as something to believe in, the whole chain holds.
        let root = try #require(SecCertificateCreateWithData(nil, TestIdentity.shared.get().root as CFData))
        let chain = try #require(trust)
        SecTrustSetAnchorCertificates(chain, [root] as CFArray)
        SecTrustSetNetworkFetchAllowed(chain, false)
        #expect(SecTrustEvaluateWithError(chain, nil))
        let names = (SecTrustCopyCertificateChain(chain) as? [SecCertificate] ?? []).map {
            SecCertificateCopySubjectSummary($0) as String?
        }
        #expect(names == [TestIdentity.commonName, "Test Developer Relations", "Test Root"])
    }

    @Test func signsWithEllipticCurves() throws {
        let test = try TestIdentity(ellipticCurve: true)
        let identity = try SigningIdentity(
            key: test.key, certificate: test.certificate, others: [test.intermediate, test.root]
        )
        // The length of these signatures varies from one to the next.
        for _ in 0 ..< 20 {
            let slice = try MachOSlice(Bytes(Programs.contents(of: .library)))
            let signed = try CodeSigner(identity: identity).signed(slice, as: SignatureContents(identifier: "a"))
            let bytes = signed.code.header + signed.code.rest + Data(count: signed.code.padding) + signed.signature
            #expect(try CodeSignature.problems(of: MachOSlice(Bytes(bytes))) == [])
        }
    }

    @Test func noticesAnotherDevelopersSignature() throws {
        let slice = try MachOSlice(Bytes(Programs.contents(of: .library)))
        let signed = try CodeSigner(identity: TestIdentity.identity())
            .signed(slice, as: SignatureContents(identifier: "a"))
        var bytes = signed.code.header + signed.code.rest + Data(count: signed.code.padding) + signed.signature
        // The developer's signature is the last thing in it, before the filling.
        let end = try #require(bytes.lastIndex { $0 != 0 })
        bytes[end - 10] ^= 1
        #expect(try CodeSignature.problems(of: MachOSlice(Bytes(bytes))) == ["the developer's signature is wrong"])
    }
}
