import Foundation
import Security

/// What the tweak changes. It looks for this class by its name.
@objc(ProbeTarget)
final class ProbeTarget: NSObject {
    @objc dynamic func answer() -> String { "not changed" }
    @objc dynamic func resource() -> String { "not found" }
}

struct Check: Identifiable {
    let name: String
    let isGood: Bool
    let details: String

    var id: String { name }

    static func all() -> [Check] {
        let target = ProbeTarget()
        return [
            Check(name: "Method hook", isGood: target.answer() == "changed", details: target.answer()),
            // The tweak makes this one up. The real number is that of the process that started the app, which is 1.
            Check(name: "Function hook", isGood: getppid() == 4242, details: "\(getppid())"),
            Check(name: "Tweak resources", isGood: target.resource() == "found", details: target.resource()),
            groupFolder(), groupPreferences(), keychain(),
        ]
    }

    private static let group = "group.cat.string.signer.probe"

    private static func groupFolder() -> Check {
        let name = "App group folder"
        guard let folder = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else {
            return Check(name: name, isGood: false, details: "none")
        }
        let file = folder.appending(path: "Library/Caches/probe")
        do {
            try Data("probe".utf8).write(to: file)
            return try Check(name: name, isGood: Data(contentsOf: file) == Data("probe".utf8), details: "works")
        } catch {
            return Check(name: name, isGood: false, details: error.localizedDescription)
        }
    }

    /// Only the second launch shows whether they were really kept.
    private static func groupPreferences() -> Check {
        let defaults = UserDefaults(suiteName: group)
        let launches = (defaults?.integer(forKey: "launches") ?? 0) + 1
        defaults?.set(launches, forKey: "launches")
        return Check(name: "App group settings", isGood: launches > 1, details: launches == 1 ? "open Probe again" : "kept")
    }

    /// Under the name that this app's first developer had. That is what many apps have written into them.
    private static func keychain() -> Check {
        var item: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword, kSecAttrService: "probe", kSecAttrAccount: "probe",
            kSecAttrAccessGroup: "OLDTEAM123.cat.string.signer.shared",
        ]
        SecItemDelete(item as CFDictionary)
        item[kSecValueData] = Data("secret".utf8)
        let added = SecItemAdd(item as CFDictionary, nil)
        item[kSecValueData] = nil
        item[kSecReturnData] = true
        var result: CFTypeRef?
        let found = SecItemCopyMatching(item as CFDictionary, &result)
        let isGood = found == errSecSuccess && result as? Data == Data("secret".utf8)
        return Check(name: "Keychain", isGood: isGood, details: isGood ? "works" : "errors \(added), \(found)")
    }
}
