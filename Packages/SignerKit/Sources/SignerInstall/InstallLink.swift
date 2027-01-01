import Foundation

/// The app an install is about, as iOS will name it in its prompt.
public struct InstallItem: Sendable, Equatable {
    public var bundleID: String
    public var name: String
    public var version: String

    public init(bundleID: String, name: String, version: String) {
        self.bundleID = bundleID
        self.name = name
        self.version = version
    }
}

/// The link that makes iOS ask "would you like to install …?".
///
/// iOS only takes the description of the app (the manifest) from an HTTPS server that is not this device. A small
/// public service writes one from the values in its own address, and the manifest then points back at this device for
/// the app itself. So the service learns the app's name, bundle ID and version, and never sees the app.
public struct InstallLink: Sendable, Equatable {
    public static let defaultManifestService = URL(string: "https://api.palera.in/genPlist")!

    public enum LinkError: Error, Equatable {
        /// The manifest service has to be a plain HTTPS address with no query of its own.
        case unusableManifestService
    }

    public let item: InstallItem
    public let ipaURL: URL
    public let manifestURL: URL
    /// Opening this shows the install prompt.
    public let installURL: URL

    public init(item: InstallItem, ipaURL: URL, manifestService: URL = defaultManifestService) throws {
        guard manifestService.scheme?.lowercased() == "https",
              manifestService.host()?.isEmpty == false,
              manifestService.query() == nil,
              manifestService.fragment() == nil
        else { throw LinkError.unusableManifestService }

        let query = [
            ("bundleid", item.bundleID),
            ("name", item.name),
            ("version", item.version),
            ("fetchurl", ipaURL.absoluteString),
        ]
        .map { "\($0.0)=\($0.1.strictlyPercentEncoded)" }
        .joined(separator: "&")

        // The manifest's own address goes into another address, so it is encoded a second time as a whole.
        let manifest = "\(manifestService.absoluteString)?\(query)"
        guard let manifestURL = URL(string: manifest),
              let installURL = URL(
                  string: "itms-services://?action=download-manifest&url=\(manifest.strictlyPercentEncoded)",
              )
        else { throw LinkError.unusableManifestService }

        self.item = item
        self.ipaURL = ipaURL
        self.manifestURL = manifestURL
        self.installURL = installURL
    }
}

extension String {
    /// Everything except letters, digits and `-._~` as percent escapes, so that no character of a value can end it
    /// early. The sets that Foundation offers for queries leave `&`, `+` and `=` alone. An app called "Salt & Straw"
    /// then loses half its name, and the rest of the link with it.
    var strictlyPercentEncoded: String {
        var encoded = ""
        encoded.reserveCapacity(utf8.count)
        for byte in utf8 {
            switch byte {
            case UInt8(ascii: "a") ... UInt8(ascii: "z"), UInt8(ascii: "A") ... UInt8(ascii: "Z"),
                 UInt8(ascii: "0") ... UInt8(ascii: "9"),
                 UInt8(ascii: "-"), UInt8(ascii: "."), UInt8(ascii: "_"), UInt8(ascii: "~"):
                encoded.append(Character(UnicodeScalar(byte)))
            default:
                encoded.append("%")
                encoded.append(Self.hexDigits[Int(byte >> 4)])
                encoded.append(Self.hexDigits[Int(byte & 15)])
            }
        }
        return encoded
    }

    private static let hexDigits = Array("0123456789ABCDEF")
}
