import Foundation
@testable import SignerCore
import SignerMachO
import SignerTestSupport
import Testing

struct CodeSignerTests {
    /// Entitlements with everything that has its own form in DER, and keys whose order is easy to get wrong.
    static let entitlements: [String: PropertyList] = [
        "application-identifier": .string("TEAM123456.a.b"),
        "get-task-allow": .boolean(true),
        "com.apple.developer.team-identifier": .string("TEAM123456"),
        "keychain-access-groups": .array([.string("TEAM123456.a.b"), .string("TEAM123456.shared")]),
        "aps-environment": .string("development"),
        "Zebra": .boolean(false),
        "com.apple.a": .string("Salt & Straw <3 \"quoted\" ünïcode 🎉"),
        "com.apple.a.b": .integer(0),
        "com.apple.a-b": .integer(127),
        "com.apple.a_b": .integer(128),
        "com.apple.aa": .integer(-1),
        "com.apple.ab": .integer(65536),
        "com.apple.ac": .integer(Int64.max),
        "nested": .dictionary(["b": .array([]), "a": .dictionary([:]), "B": .array([.boolean(true), .integer(1)])]),
        "long": .string(String(repeating: "x", count: 300)),
    ]

    /// Signs the same program with Apple's tool and with ours. The two files have to be the same, byte for byte.
    private func compare(
        _ kind: Programs.Kind, entitlements: [String: PropertyList]? = nil, signedBefore: Bool = false
    ) throws {
        try Programs.withFolder { folder in
            let theirs = folder.appending(path: "theirs"), ours = folder.appending(path: "ours")
            try Programs.write(kind, to: theirs)
            if signedBefore {
                try Programs.run("/usr/bin/codesign", ["-f", "-s", "-", "-i", "something.else", theirs.path])
            }
            try FileManager.default.copyItem(at: theirs, to: ours)

            var arguments = ["-f", "-s", "-", "-i", "a.b", "--generate-entitlement-der"]
            if let entitlements {
                let file = folder.appending(path: "entitlements.plist")
                // Without the first eight bytes, which say what kind of blob it is.
                try EntitlementBlobs.propertyList(entitlements).dropFirst(8).write(to: file)
                arguments += ["--entitlements", file.path]
            }
            try Programs.run("/usr/bin/codesign", arguments + [theirs.path])

            let expected = try MachOFile(contentsOf: theirs)
            let original = try MachOFile(contentsOf: ours)
            let contents = SignatureContents(identifier: "a.b", entitlements: entitlements)
            let slices = try zip(original.parts, expected.slices).map { part, theirs in
                // How much space to leave is a matter of taste, and it changes the first hash. So take theirs.
                try (
                    CodeSigner().signed(part.slice, as: contents, reserving: theirs.signature?.count),
                    CodeSigner.alignment(for: part)
                )
            }
            try CodeSigner.write(slices, isFat: original.isFat, over: ours)

            // Apple's tool leaves pieces of the old signature lying behind a new one that is shorter. Ours does not.
            var theirBytes = try Data(contentsOf: theirs)
            let ourBytes = try Data(contentsOf: ours)
            for (part, start) in try zip(expected.slices, Self.starts(of: theirBytes)) {
                guard let range = part.signature else { continue }
                let used = try Int(part.bytes.big(UInt32.self, at: range.lowerBound + 4))
                theirBytes.resetBytes(in: start + range.lowerBound + used ..< start + range.upperBound)
            }
            #expect(ourBytes.count == theirBytes.count)
            let difference = zip(ourBytes, theirBytes).enumerated().first { $0.element.0 != $0.element.1 }?.offset
            #expect(difference == nil, "the first different byte is at \(difference ?? 0)")
            #expect(ourBytes == theirBytes)
        }
    }

    /// Where each slice starts in the file.
    private static func starts(of file: Data) throws -> [Int] {
        let bytes = Bytes(file)
        guard try bytes.big(UInt32.self, at: 0) == MachOFile.fatMagic else { return [0] }
        return try (0 ..< Int(bytes.big(UInt32.self, at: 4))).map { try Int(bytes.big(UInt32.self, at: 16 + $0 * 20)) }
    }

    @Test(arguments: [Programs.Kind.program, .largeProgram, .library, .fatLibrary])
    func signsLikeApple(kind: Programs.Kind) throws {
        try compare(kind)
    }

    @Test(arguments: [Programs.Kind.program, .largeProgram, .fatLibrary])
    func replacesASignatureLikeApple(kind: Programs.Kind) throws {
        try compare(kind, signedBefore: true)
    }

    @Test func encodesEntitlementsLikeApple() throws {
        try compare(.program, entitlements: Self.entitlements)
        try compare(.program, entitlements: [:])
        try compare(.largeProgram, entitlements: ["get-task-allow": .boolean(false)], signedBefore: true)
    }

    @Test func refusesEntitlementsWithoutAForm() throws {
        for value in [PropertyList.real(0.5), .date(.now), .data(Data([1]))] {
            #expect(throws: EntitlementBlobs.Problem.cannotEncode(key: "key")) {
                try EntitlementBlobs.der(["key": value])
            }
        }
    }

    @Test func checkFindsNothingWrongWithApplesWork() throws {
        try Programs.withFolder { folder in
            let file = folder.appending(path: "file")
            try Programs.write(.fatLibrary, to: file)
            try Programs.run("/usr/bin/codesign", ["-f", "-s", "-", file.path])
            for slice in try MachOFile(contentsOf: file).slices {
                #expect(CodeSignature.problems(of: slice) == [])
            }
        }
    }

    @Test func checkFindsEveryChange() throws {
        let slice = try MachOSlice(Bytes(Programs.contents(of: .largeProgram)))
        let contents = SignatureContents(
            identifier: "a.b", infoPlist: Data("info".utf8), resources: Data("files".utf8), entitlements: [:]
        )
        let signed = try CodeSigner().signed(slice, as: contents)
        let bytes = signed.code.header + signed.code.rest + Data(count: signed.code.padding) + signed.signature
        func problems(_ data: Data, info: String = "info", files: String = "files") throws -> [String] {
            try CodeSignature.problems(
                of: MachOSlice(Bytes(data)), infoPlist: Data(info.utf8), resources: Data(files.utf8)
            )
        }
        #expect(try problems(bytes) == [])
        #expect(try problems(bytes, info: "other") != [])
        #expect(try problems(bytes, files: "other") != [])
        for position in [40000, 60000, signed.code.size - 1] {
            var changed = bytes
            changed[position] ^= 1
            #expect(try problems(changed) != [])
        }
        #expect(CodeSignature.problems(of: slice) == ["it is not signed"])
    }
}
