import Foundation
import SignerStrings

/// What a library in a tweak refers to when it names another one.
enum Dependency: Equatable {
    /// Part of iOS.
    case system
    /// One of the libraries that only exist on jailbroken devices, whose functions ours has.
    case hooks
    /// Comes with this tweak or another one. The path is relative to the folder they are all in.
    case tweak(String)
    /// The app has it itself. The path is relative to its Frameworks folder.
    case app(String)
    case missing

    private static let hookNames: Set = [
        "CydiaSubstrate", "libsubstrate.dylib", "libsubstrate.0.dylib", "libhooker.dylib", "libblackjack.dylib",
        "libellekit.dylib", "ellekit", "libsubstitute.dylib", "libsubstitute.0.dylib",
    ]

    /// `Alamofire.framework/Alamofire` for a framework, and the name alone for a library.
    static func shortName(of path: String) -> String {
        let parts = path.pathParts.filter { !$0.isEmpty }
        guard let framework = parts.lastIndex(where: { $0.hasSuffix(".framework") }) else { return parts.last ?? "" }
        return parts[framework...].joined(separator: "/")
    }

    static func isHooks(_ path: String) -> Bool { hookNames.contains((path as NSString).lastPathComponent) }

    /// `tweaks` and `app` are the short names of what is there.
    static func resolve(
        _ path: String, tweaks: Set<String>, app: Set<String>, isSystem: (String) -> Bool
    ) -> Dependency {
        if isHooks(path) { return .hooks }
        let name = shortName(of: path), inTweaks = Tweak.freeName(name)
        if tweaks.contains(inTweaks) { return .tweak(inTweaks) }
        if isSystem(path) { return .system }
        // Swift's own libraries were a part of apps once, and are a part of iOS now.
        if path.hasPrefix("@"), isSystem("/usr/lib/swift/\(name)") { return .system }
        return app.contains(name) ? .app(name) : .missing
    }
}
