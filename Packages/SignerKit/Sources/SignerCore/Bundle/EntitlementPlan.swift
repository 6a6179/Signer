import Foundation

/// What a program will be allowed to do after signing: what it was allowed before, as far as the new profile goes.
public struct EntitlementPlan: Sendable, Equatable {
    /// What goes into the signature.
    public var granted: [String: PropertyList]
    /// What the app had and will not have any more, by name. Some of its features stop working.
    public var lost: [String]
    /// The app groups it had and does not get. An app that relies on them needs help to even start.
    public var lostGroups: [String]
    /// The keychain groups it had, under the names of its old developer.
    public var oldKeychainGroups: [String]
    /// False when the app came without a signature, so that nobody can say what it needs. It then gets all there is.
    public var isKnown: Bool

    /// `bundleID` is the new one, and `mainBundleID` is that of the app it belongs to. `signer` is the app that does the
    /// signing, if it is one and lies on the same device.
    public init(
        requested: [String: PropertyList]?, profile: ProvisioningProfile, bundleID: String, mainBundleID: String,
        signer: InstalledCopy? = nil
    ) {
        let prefix = profile.identifierPrefix + "."
        let replaced = signer.flatMap { $0.isReplaced(by: mainBundleID, with: profile) ? $0 : nil }
        var granted: [String: PropertyList] = [
            Key.identifier: .string(
                (bundleID == mainBundleID ? replaced?.identifier : nil) ?? profile.identifier(for: bundleID)
            ),
            Key.team: .string(profile.teamID),
        ]
        granted[Key.debuggable] = profile.entitlements[Key.debuggable]

        let old = requested?[Key.keychainGroups]?.stringsValue ?? []
        let allowed = profile.entitlements[Key.keychainGroups]?.stringsValue ?? []
        // The first group is where everything goes that does not name one. Sharing the app's own between all parts
        // keeps an extension logged in when the app is.
        var groups = [prefix + mainBundleID], seen = Set(groups)
        // Some signers copy the star out of the profile. In a signature it stands for itself, so that is one group for all
        // of their apps, where each can read and delete what the others have. Nobody gets into that one here.
        let named = old.filter { !$0.hasSuffix("*") }
        // An app can also be called that.
        if groups[0].hasSuffix("*"), replaced == nil { groups = [] }
        // What the signer has in the keychain is in one of its groups, so a new version of it needs them all.
        for group in named + (replaced?.keychainGroups ?? []) {
            // A few groups are Apple's and the same for everyone.
            let renamed = allowed.contains(group) ? group : prefix + Self.withoutPrefix(group)
            if seen.insert(renamed).inserted { groups.append(renamed) }
        }
        // An app can ask for any group, and would get at the keys of the certificates with one of these.
        let taken = replaced == nil ? signer?.ownGroups ?? [] : []
        granted[Key.keychainGroups] = .array(
            groups.filter { group in !taken.contains(group) && allowed.contains { Self.matches(group, $0) } }
                .map(PropertyList.string)
        )
        if granted[Key.keychainGroups] == .array([]) { granted[Key.keychainGroups] = nil }

        var lost: [String] = []
        for (key, value) in requested ?? profile.entitlements where !Key.decidedHere.contains(key) {
            guard let limit = profile.entitlements[key] else {
                if !Key.meaningless.contains(key) { lost.append(key) }
                continue
            }
            if let result = Self.within(limit, value, prefix: prefix, bundleID: bundleID) {
                granted[key] = result
            } else {
                lost.append(key)
            }
        }

        let oldAppGroups = requested?[Key.appGroups]?.stringsValue ?? []
        let newAppGroups = Set(granted[Key.appGroups]?.stringsValue ?? [])
        self.granted = granted
        self.lost = requested == nil ? [] : lost.sorted()
        lostGroups = oldAppGroups.filter { !newAppGroups.contains($0) }
        oldKeychainGroups = old
        isKnown = requested != nil
    }

    public var identifier: String? { granted[Key.identifier]?.stringValue }

    /// The keychain groups it gets. The one of the app comes first, also for its extensions.
    public var keychainGroups: [String] { granted[Key.keychainGroups]?.stringsValue ?? [] }

    /// What stood before the names of the keychain groups it had and does not get, such as `ABCDE12345.`. That is the
    /// developer who signed it before.
    public var oldKeychainPrefixes: Set<String> {
        let new = Set(keychainGroups)
        return Set(oldKeychainGroups.filter { !new.contains($0) && !$0.hasSuffix("*") }.compactMap { group in
            let name = Self.withoutPrefix(group)
            return name == group ? nil : String(group.dropLast(name.count))
        })
    }

    enum Key {
        static let identifier = "application-identifier"
        static let team = "com.apple.developer.team-identifier"
        static let debuggable = "get-task-allow"
        static let keychainGroups = "keychain-access-groups"
        static let appGroups = "com.apple.security.application-groups"

        static let decidedHere: Set = [identifier, team, debuggable, keychainGroups]
        /// Notes from the App Store and TestFlight that change nothing about what an app can do.
        static let meaningless: Set = [
            "beta-reports-active", "previous-application-identifiers",
            "com.apple.developer.associated-appclip-app-identifiers",
        ]
    }

    /// The groups in a profile can end in a star, which stands for anything.
    static func matches(_ value: String, _ pattern: String) -> Bool {
        pattern.hasSuffix("*") ? value.hasPrefix(pattern.dropLast()) : value == pattern
    }

    /// Without the ten characters of a team ID and the dot after them.
    static func withoutPrefix(_ group: String) -> String {
        guard let dot = group.firstIndex(of: "."),
              group.distance(from: group.startIndex, to: dot) == 10 else { return group }
        return String(group[group.index(after: dot)...])
    }

    /// As much of what an app wants as the profile gives. Nil when nothing is left.
    private static func within(
        _ limit: PropertyList, _ wanted: PropertyList, prefix: String, bundleID: String
    ) -> PropertyList? {
        switch (limit, wanted) {
        case let (.array(limits), .array(items)):
            let patterns = limits.compactMap(\.stringValue)
            let kept = items.filter { item in
                limits.contains(item) || item.stringValue.map { text in patterns.contains { matches(text, $0) } } == true
            }
            // Names that belong to the other developer never match. Then the ones in the profile are what is there.
            let rest = kept.isEmpty ? limits.filter { $0.stringValue?.contains("*") != true } : kept
            return rest.filter { $0.stringValue?.contains("*") != true }.isEmpty ? nil : .array(rest)
        case let (.string(pattern), .array(items)) where pattern == "*":
            return items.isEmpty ? nil : wanted
        case let (.string(pattern), _) where pattern.hasSuffix("*"):
            // A name for one app, such as the one its iCloud settings are stored under.
            return pattern.hasPrefix(prefix) ? .string(pattern.dropLast() + bundleID) : nil
        default:
            return limit
        }
    }
}
