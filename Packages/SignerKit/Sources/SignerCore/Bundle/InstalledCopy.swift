import Foundation
import MachO
import SignerMachO

/// What an app that is on this device was given when it was signed.
///
/// Signer has to know that about itself, for two reasons. Only an app with the same identifier can take its place. And
/// whatever is in one of its keychain groups can read what it has there, so no other app may get into one.
public struct InstalledCopy: Sendable, Equatable {
    public var bundleID: String
    /// Its `application-identifier`, such as `ABCDE12345.com.example.app`. Some signers copy the one of the profile, and
    /// then it ends in a star. iOS compares them letter by letter all the same.
    public var identifier: String
    public var keychainGroups: [String]

    public init(bundleID: String, identifier: String, keychainGroups: [String] = []) {
        self.bundleID = bundleID
        self.identifier = identifier
        self.keychainGroups = keychainGroups
    }

    /// The app that is running. Nil when its signature says nothing about it.
    public init?(_ bundle: Bundle) {
        guard let bundleID = bundle.bundleIdentifier, let entitlements = Self.entitlements(of: bundle),
              let identifier = entitlements[EntitlementPlan.Key.identifier]?.stringValue
        else { return nil }
        self.init(
            bundleID: bundleID, identifier: identifier,
            keychainGroups: entitlements[EntitlementPlan.Key.keychainGroups]?.stringsValue ?? []
        )
    }

    private static func entitlements(of bundle: Bundle) -> [String: PropertyList]? {
        #if targetEnvironment(simulator)
            // There they are in a part of the program, and not in its signature.
            var size: UInt = 0
            guard let program = _dyld_get_image_header(0), let start = program.withMemoryRebound(
                to: mach_header_64.self, capacity: 1, { getsectiondata($0, "__TEXT", "__entitlements", &size) }
            ) else { return nil }
            return PropertyList(contents: Data(bytes: start, count: Int(size)))?.dictionaryValue
        #else
            return bundle.executableURL.flatMap { try? MachOFile(contentsOf: $0) }.flatMap(CodeSignature.entitlements)
        #endif
    }

    /// Its bundle ID with the team in front, which is what its identifier is most of the time.
    private var ownName: String { identifier.dropLast(EntitlementPlan.withoutPrefix(identifier).count) + bundleID }

    /// Whether its identifier says the same as its bundle ID. With a profile for one app it often does not, and then a few
    /// parts of iOS take it for another app: the ones that open files where they are, and that download in the background.
    public var hasOwnIdentifier: Bool { identifier == ownName }

    /// Whether others have the same identifier, because they are all signed with a profile for one app.
    private var sharesIdentifier: Bool { !hasOwnIdentifier && !identifier.hasSuffix("*") }

    /// Those that nobody else may get into. A few groups are Apple's and the same for everyone. Every app is in the one that
    /// has its identifier for a name, so when that is a shared one, there is no keeping others out.
    public var ownGroups: Set<String> {
        Set(([identifier] + keychainGroups).filter { EntitlementPlan.withoutPrefix($0) != $0 })
            .subtracting(sharesIdentifier ? [identifier] : [])
    }

    /// The keychain group to keep things in: one that is named after its bundle ID if it has that, because no other app gets
    /// it from Signer. The one that is named after its identifier is always there.
    public var keyGroup: String { keychainGroups.contains(ownName) ? ownName : identifier }

    /// Whether a bundle ID only differs in things like capital letters. Apple says that those do not count, so nobody knows
    /// for sure that iOS takes it for another app.
    public func isImitated(by bundleID: String) -> Bool {
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
        return bundleID != self.bundleID && bundleID.compare(self.bundleID, options: options) == .orderedSame
    }

    /// Whether an app with this bundle ID takes its place when it is signed with this profile.
    public func isReplaced(by bundleID: String, with profile: ProvisioningProfile) -> Bool {
        bundleID == self.bundleID && profile.allows(identifier: identifier)
    }
}
