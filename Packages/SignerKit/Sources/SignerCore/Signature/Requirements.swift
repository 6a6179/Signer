import Foundation

/// The rule by which the system recognises another version of the same program: the same identifier, signed by the same
/// developer. It is written as a small formula in prefix notation.
enum Requirements {
    static func designated(identifier: String, commonName: String) -> Data {
        // identifier "…" and anchor apple generic and certificate leaf[subject.CN] = "…"
        // and certificate 1[field.1.2.840.113635.100.6.2.1] exists
        var formula = Data(big: and, isIdentifier) + field(Data(identifier.utf8))
        formula += Data(big: and, isFromApple)
        formula += Data(big: and, certificateField, 0) + field(Data("subject.CN".utf8))
        formula += Data(big: equals) + field(Data(commonName.utf8))
        formula += Data(big: certificateExtension, 1) + field(ObjectIdentifier.developerRelations.dropFirst(2))
        formula += Data(big: exists)

        let requirement = Blob.make(Magic.requirement, Data(big: 1) + formula)
        return Blob.container(Magic.requirements, [(slot: 3, blob: requirement)])
    }

    /// What a program without a developer gets.
    static let none = Blob.container(Magic.requirements, [])

    private static let isIdentifier: UInt32 = 2
    private static let and: UInt32 = 6
    private static let certificateField: UInt32 = 11
    private static let certificateExtension: UInt32 = 14
    private static let isFromApple: UInt32 = 15
    private static let exists: UInt32 = 0
    private static let equals: UInt32 = 1

    /// A length, the bytes, and zeros up to a multiple of four.
    private static func field(_ contents: Data) -> Data {
        Data(big: UInt32(contents.count)) + contents + Data(count: (4 - contents.count % 4) % 4)
    }
}
