import Foundation
import SignerInstall

/// Settings that are not on a screen of their own.
nonisolated enum Preferences {
    static let manifestServiceKey = "manifestService"

    /// The service that describes signed apps to iOS. Falls back to the usual one when the setting makes no sense.
    static var manifestService: URL {
        UserDefaults.standard.string(forKey: manifestServiceKey).flatMap(manifestService) ?? InstallLink
            .defaultManifestService
    }

    /// Where to look for a newer version of Signer. Another place only makes sense for trying that out.
    static var releases: URL {
        UserDefaults.standard.string(forKey: "releases").flatMap { URL(string: $0) } ?? AppVersion.releases
    }

    static func manifestService(_ text: String) -> URL? {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespaces)), url.scheme == "https",
              url.host()?.isEmpty == false, url.query() == nil, url.fragment() == nil
        else { return nil }
        return url
    }
}
