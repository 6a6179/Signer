import Foundation
import SignerStrings

/// A provisioning profile: Apple's statement of which certificates may sign which apps, with which abilities, for which
/// devices.
///
/// Apple's signature on it is not checked here. iOS does that when it installs the app, and until then a profile is
/// only something to plan with.
public struct ProvisioningProfile: Sendable, Equatable {
    public enum Problem: Error, Equatable {
        case notAProfile
        case missing(String)
    }

    public enum Kind: Sendable, Equatable {
        /// For listed devices, and lets a debugger in. The device needs Developer Mode.
        case development
        /// For listed devices.
        case adHoc
        /// For every device. The person has to trust the developer in Settings first.
        case enterprise
        /// Only the App Store and TestFlight can install what this signs.
        case appStore
    }

    public var name: String
    public var uuid: String
    public var teamID: String
    public var teamName: String?
    /// What stands before the first dot of an application identifier. It is the team ID in all but very old accounts.
    public var identifierPrefix: String
    public var created: Date?
    public var expires: Date
    public var entitlements: [String: PropertyList]
    /// The certificates that may be used with it, in DER.
    public var certificates: [Data]
    /// Identifiers of the devices it is for. Nil when it does not list any.
    public var devices: [String]?
    public var kind: Kind
    /// The file as it was, which is what goes into a signed app.
    public let file: Data

    public init(file: Data) throws(Problem) {
        guard let payload = try? Self.payload(of: file),
              let root = PropertyList(contents: payload)?.dictionaryValue
        else { throw .notAProfile }

        func need<T>(_ key: String, _ value: T?) throws(Problem) -> T {
            guard let value else { throw .missing(key) }
            return value
        }

        self.file = file
        uuid = try need("UUID", root["UUID"]?.stringValue)
        name = (root["Name"]?.stringValue ?? uuid).cut(to: 300)
        teamID = try need("TeamIdentifier", root["TeamIdentifier"]?.stringsValue?.first)
        teamName = root["TeamName"]?.stringValue?.cut(to: 300)
        identifierPrefix = root["ApplicationIdentifierPrefix"]?.stringsValue?.first ?? teamID
        created = root["CreationDate"]?.dateValue
        expires = try need("ExpirationDate", root["ExpirationDate"]?.dateValue)
        entitlements = try need("Entitlements", root["Entitlements"]?.dictionaryValue)
        certificates = root["DeveloperCertificates"]?.arrayValue?.compactMap(\.dataValue) ?? []
        devices = root["ProvisionedDevices"]?.stringsValue
        // These are compared and must not be cut. Apple's have a tenth of that.
        let names = [uuid, teamID, identifierPrefix, entitlements["application-identifier"]?.stringValue ?? ""]
        guard names.allSatisfy({ $0.utf8.count <= 300 }) else { throw .notAProfile }

        kind = if root["ProvisionsAllDevices"]?.boolValue == true {
            .enterprise
        } else if devices == nil {
            .appStore
        } else if entitlements["get-task-allow"]?.boolValue == true {
            .development
        } else {
            .adHoc
        }
    }

    /// The property list inside. Around it is a CMS signature: a sequence saying what it is, then the signed contents.
    private static func payload(of file: Data) throws(DER.Problem) -> Data {
        var outside = DER(file)
        var message = try outside.next(DER.Tag.sequence).reader
        _ = try message.next(DER.Tag.objectIdentifier)
        var wrapper = try message.next(DER.Tag.explicit0).reader
        var signed = try wrapper.next(DER.Tag.sequence).reader
        _ = try signed.next(DER.Tag.integer)
        _ = try signed.next(DER.Tag.set)
        var contents = try signed.next(DER.Tag.sequence).reader
        _ = try contents.next(DER.Tag.objectIdentifier)
        var octets = try contents.next(DER.Tag.explicit0).reader
        return try octets.next().octets()
    }

    // MARK: - Which apps it is for

    /// The bundle IDs it covers: one exact ID, `com.example.*`, or `*` for any.
    public var bundleIDPattern: String {
        guard let identifier = entitlements["application-identifier"]?.stringValue else { return "" }
        let prefix = identifierPrefix + "."
        return identifier.hasPrefix(prefix) ? String(identifier.dropFirst(prefix.count)) : identifier
    }

    public var isWildcard: Bool {
        bundleIDPattern.hasSuffix("*")
    }

    /// Whether it is good for every device that another one is for. Nobody tells an app which one of them it is on.
    public func reaches(devicesOf other: ProvisioningProfile) -> Bool {
        guard let devices else { return true }
        return other.devices.map { Set(devices).isSuperset(of: $0) } ?? false
    }

    /// Whether somebody has to do something in Settings before its apps open, that another one does not need.
    public func asksForMore(than other: ProvisioningProfile) -> Bool { kind != other.kind && kind != .adHoc }

    /// Whether an app that is signed with it can have this very `application-identifier`, star and all.
    public func allows(identifier: String) -> Bool {
        entitlements[EntitlementPlan.Key.identifier]?.stringValue
            .map { EntitlementPlan.matches(identifier, $0) } ?? false
    }

    /// Whether it is for one single app ID. That does not keep anybody from signing any number of apps with it: iOS wants
    /// the `application-identifier` in a signature to be one that the profile allows, and does not ask for a bundle ID that
    /// says the same. So all of them get the one in the profile and keep their bundle IDs. Feather does that as well.
    public var isForOneApp: Bool { !bundleIDPattern.isEmpty && !isWildcard }

    /// Whether an app with this bundle ID can be signed with it.
    public func signs(_ bundleID: String) -> Bool { isForOneApp || covers(bundleID) }

    /// The `application-identifier` of an app with this bundle ID.
    public func identifier(for bundleID: String) -> String {
        let named = "\(identifierPrefix).\(bundleID)"
        return isForOneApp ? entitlements[EntitlementPlan.Key.identifier]?.stringValue ?? named : named
    }

    /// Whether the bundle ID is one of those that it names.
    public func covers(_ bundleID: String) -> Bool {
        let pattern = bundleIDPattern
        guard pattern.hasSuffix("*") else { return pattern == bundleID }
        let start = pattern.dropLast()
        return bundleID.hasPrefix(start) && bundleID.count > start.count
    }
}
