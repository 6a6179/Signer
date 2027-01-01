import Foundation

/// The numbers a code signature is made of. They are the same as in `cs_blobs.h` of Apple's kernel.
enum Magic {
    static let requirement: UInt32 = 0xFADE_0C00
    static let requirements: UInt32 = 0xFADE_0C01
    static let codeDirectory: UInt32 = 0xFADE_0C02
    static let signature: UInt32 = 0xFADE_0CC0
    static let wrapper: UInt32 = 0xFADE_0B01
    static let entitlements: UInt32 = 0xFADE_7171
    static let entitlementsInDER: UInt32 = 0xFADE_7172
}

/// What the parts of a signature are for. Hashes of the ones from 1 on are also in the code directory, under the same
/// numbers.
enum Slot {
    static let codeDirectory: UInt32 = 0
    static let infoPlist: UInt32 = 1
    static let requirements: UInt32 = 2
    static let resources: UInt32 = 3
    static let entitlements: UInt32 = 5
    static let entitlementsInDER: UInt32 = 7
    /// Code directories with other kinds of hashes, for systems that know better ones than the first uses.
    static let alternateCodeDirectories: Range<UInt32> = 0x1000 ..< 0x1005
    static let cms: UInt32 = 0x10000
}

extension Data {
    mutating func append(big value: some FixedWidthInteger) {
        Swift.withUnsafeBytes(of: value.bigEndian) { append(contentsOf: $0) }
    }

    init(big values: UInt32...) {
        self.init()
        for value in values { append(big: value) }
    }
}

enum Blob {
    /// Every part starts with what it is and how long it is.
    static func make(_ magic: UInt32, _ contents: Data) -> Data {
        Data(big: magic, UInt32(contents.count + 8)) + contents
    }

    /// Several parts behind a table that says where each one is.
    static func container(_ magic: UInt32, _ parts: [(slot: UInt32, blob: Data)]) -> Data {
        var table = Data(big: UInt32(parts.count))
        var contents = Data()
        for (slot, blob) in parts {
            table.append(Data(big: slot, UInt32(12 + parts.count * 8 + contents.count)))
            contents.append(blob)
        }
        return make(magic, table + contents)
    }
}
