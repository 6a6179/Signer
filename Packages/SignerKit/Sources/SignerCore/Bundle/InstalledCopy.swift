import Foundation
import MachO
import SignerMachO

/// What an app that is on this device was given when it was signed.
///
/// Signer has to know that about itself, for two reasons. Only an app with the same identifier can take its place. And
/// whatever is in one of its keychain groups can read the keys of the certificates, so no other app may get into one.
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

    /// Those that nobody else may get into. A few groups are Apple's and the same for everyone.
    public var ownGroups: Set<String> {
        Set(([identifier] + keychainGroups).filter { EntitlementPlan.withoutPrefix($0) != $0 })
    }

    /// Whether an app with this bundle ID takes its place when it is signed with this profile.
    public func isReplaced(by bundleID: String, with profile: ProvisioningProfile) -> Bool {
        bundleID == self.bundleID && profile.allows(identifier: identifier)
    }
}
