import Foundation
@testable import SignerCore

/// An app with one of everything that is easy to get wrong, unpacked in a folder.
public enum TestApp {
    public static let bundleID = "com.old.app"

    /// `entitlements` are what the app and its widget were signed with before. Nil leaves both unsigned.
    public static func make(in folder: URL, entitlements: [String: PropertyList]? = nil) throws {
        let files = FileManager.default
        func write(_ path: String, _ contents: Data) throws {
            let url = folder.appending(path: path)
            try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try contents.write(to: url)
        }
        func write(_ path: String, _ text: String) throws { try write(path, Data(text.utf8)) }
        func info(_ path: String, _ values: [String: Any]) throws {
            try write(
                path + "Info.plist",
                PropertyListSerialization.data(fromPropertyList: values, format: .xml, options: 0)
            )
        }
        func code(_ path: String, _ kind: Programs.Kind) throws {
            try write(path, Programs.contents(of: kind))
            try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.appending(path: path).path)
        }

        try info("", [
            "CFBundleIdentifier": bundleID, "CFBundleExecutable": "App", "CFBundleName": "App", "CFBundleVersion": "1",
            "CFBundleShortVersionString": "1.0", "UISupportedDevices": ["iPhone1,1"],
            "BGTaskSchedulerPermittedIdentifiers": ["com.old.app.refresh", "refresh"],
        ])
        try code("App", .largeProgram)
        try write("PkgInfo", "APPL????")
        try write("Assets.car", Data((0 ..< 3_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 9) }))
        try write("empty", "")
        try write("ünïcode 🎉 & <name>.txt", "text")
        // For Swift there is no slash in front of these, and for the system there is.
        try write("en.lproj/\u{301}mark", "text")
        try write("Base.lproj/\u{301}mark", "text")
        try write(".DS_Store", "junk")
        try write("folder/.DS_Store", "junk")
        try write("folder/.hidden", "hidden")
        try write("folder/deep/er/file", "deep")
        try write("version.plist", "version")
        try write("folder/Info.plist", "not a bundle")
        try write("App.dSYM/Contents/data", "symbols")
        try write("embedded.provisionprofile", "mac")
        try write("Settings.bundle/Root.plist", "settings")
        try write("Base.lproj/Main.nib", "nib")
        try write("en.lproj/Localizable.strings", "\"a\" = \"b\";")
        try write(
            "en.lproj/InfoPlist.strings",
            "\"CFBundleDisplayName\" = \"English\"; \"NSCameraUsageDescription\" = \"why\";"
        )
        try write("en.lproj/locversion.plist", "locversion")
        try write("folder/de.lproj/locversion.plist", "locversion")
        try write("InfoPlist.loctable", PropertyListSerialization.data(
            fromPropertyList: ["de": ["CFBundleDisplayName": "Deutsch", "Other": "x"]], format: .binary, options: 0
        ))
        // A Java class, which starts like a program for several architectures.
        try write("Thing.class", Data([0xCA, 0xFE, 0xBA, 0xBE, 0, 0, 0, 0x41]) + Data(count: 50))

        try code("Frameworks/loose.dylib", .library)
        try info("Frameworks/Kit.framework/", ["CFBundleIdentifier": "org.kit", "CFBundleExecutable": "Kit"])
        try code("Frameworks/Kit.framework/Kit", .fatLibrary)
        try write("Frameworks/Kit.framework/en.lproj/Kit.strings", "\"k\" = \"v\";")
        try write("Frameworks/Kit.framework/Headers/Kit.h", "header")
        // Without an Info.plist it is not a bundle, and still code.
        try code("Frameworks/Bare.framework/Bare", .library)

        try info("PlugIns/Widget.appex/", [
            "CFBundleIdentifier": "\(bundleID).widget", "CFBundleExecutable": "Widget",
            "NSExtension": ["NSExtensionAttributes": ["WKAppBundleIdentifier": "\(bundleID).watch"]],
        ])
        try code("PlugIns/Widget.appex/Widget", .program)
        try info("PlugIns/Widget.appex/Frameworks/Inner.framework/", [
            "CFBundleIdentifier": "org.inner", "CFBundleExecutable": "Inner",
        ])
        try code("PlugIns/Widget.appex/Frameworks/Inner.framework/Inner", .library)
        try info("Extensions/Reporter.appex/", [
            "CFBundleIdentifier": "\(bundleID).reporter", "CFBundleExecutable": "Reporter",
            "EXAppExtensionAttributes": ["EXExtensionPointIdentifier": "\(bundleID).point"],
        ])
        try code("Extensions/Reporter.appex/Reporter", .program)
        try write("Extensions/App.appexpt", PropertyListSerialization.data(
            fromPropertyList: ["\(bundleID).point": ["a": 1], "com.apple.point": ["b": 2]], format: .xml, options: 0
        ))

        try files.createSymbolicLink(
            atPath: folder.appending(path: "folder/link").path, withDestinationPath: "deep/er/file"
        )
        try files.createSymbolicLink(
            atPath: folder.appending(path: "en.lproj/link").path, withDestinationPath: "../nowhere"
        )

        // What other signers leave behind.
        try write("_CodeSignature/ResourceRules", "old")
        try write("_CodeSignature/CodeResources", "old")
        try write("PlugIns/Widget.appex/_CodeSignature/CodeResources", "old")

        guard let entitlements else { return }
        for path in ["App", "PlugIns/Widget.appex/Widget"] {
            try CodeSigner().sign(
                folder.appending(path: path), as: SignatureContents(identifier: "old", entitlements: entitlements)
            )
        }
    }

    public static func profile(_ entitlements: [String: Any] = [:]) throws -> ProvisioningProfile {
        var values: [String: Any] = [
            "application-identifier": "TEAM123456.*", "com.apple.developer.team-identifier": "TEAM123456",
            "get-task-allow": true, "keychain-access-groups": ["TEAM123456.*", "com.apple.token"],
        ]
        values.merge(entitlements) { _, new in new }
        return try ProvisioningProfile(file: Encoder.message(Encoder.profile([
            "Entitlements": values, "DeveloperCertificates": [TestIdentity.shared.get().certificate],
        ])))
    }
}
