import Foundation

/// Writes DER for the tests, which make up their own files. Nothing here comes from a real account.
public enum Encoder {
    public static func element(_ tag: UInt8, _ contents: Data) -> Data {
        var length = Data()
        if contents.count < 0x80 {
            length.append(UInt8(contents.count))
        } else {
            var bytes = withUnsafeBytes(of: UInt32(contents.count).bigEndian) { Data($0) }
            while bytes.first == 0 {
                bytes.removeFirst()
            }
            length = Data([0x80 | UInt8(bytes.count)]) + bytes
        }
        return Data([tag]) + length + contents
    }

    public static func openEnded(_ tag: UInt8, _ contents: Data) -> Data {
        Data([tag, 0x80]) + contents + Data([0, 0])
    }

    static let signedData = Data([0x06, 0x09, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x07, 0x02])
    static let plainData = Data([0x06, 0x09, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x07, 0x01])

    /// A signature message around some contents, without any signer.
    public static func message(
        _ contents: Data, octets: (Data) -> Data = { Encoder.element(0x04, $0) },
        wrap: (UInt8, Data) -> Data = { Encoder.element($0, $1) },
    ) -> Data {
        let inner = wrap(0x30, plainData + wrap(0xA0, octets(contents)))
        let signed = wrap(0x30, element(0x02, Data([1])) + element(0x31, Data()) + inner + element(0x31, Data()))
        return wrap(0x30, signedData + wrap(0xA0, signed))
    }

    public static func profile(_ changes: [String: Any?] = [:]) throws -> Data {
        var values: [String: Any] = [
            "UUID": "00000000-0000-0000-0000-000000000000", "Name": "Test profile",
            "TeamIdentifier": ["TEAM123456"], "TeamName": "Nobody", "ApplicationIdentifierPrefix": ["TEAM123456"],
            "CreationDate": Date(timeIntervalSince1970: 1_700_000_000),
            "ExpirationDate": Date(timeIntervalSince1970: 1_900_000_000),
            "ProvisionedDevices": ["device-1", "device-2"], "DeveloperCertificates": [Data([1, 2, 3])],
            "Entitlements": ["application-identifier": "TEAM123456.*", "get-task-allow": true] as [String: Any],
        ]
        for (key, value) in changes {
            values[key] = value
        }
        return try PropertyListSerialization.data(fromPropertyList: values, format: .xml, options: 0)
    }
}
