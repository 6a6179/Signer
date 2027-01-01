import Foundation
import SignerCore
import SignerMachO
import SignerStrings

/// Puts tweaks into an unpacked app, along with the libraries of ours that they need.
///
/// All libraries go into one folder, with a list of what to load. What tweaks have in bundles goes next to the app's own
/// files, because that is where they look for it, and a note about what has to be fixed goes next to each program that
/// needs that. Those programs get one load command each. In the tweaks, the ones that name a library which is somewhere
/// else now are changed.
public struct TweakInjector: Sendable {
    public enum Problem: Error, Equatable {
        /// The app only has a program with signed pointers, and iOS loads nothing else into those.
        case onlyTakesItsOwnCode
        /// The tweak of this name is damaged, encrypted, or was built for something else.
        case cannotLoad(String)
    }

    static let folderName = "SignerTweaks"
    private static let listName = "Tweaks.plist"
    /// Short on purpose: it takes the place of other names in load commands, where there may be no space for a longer one.
    static let hooksName = "Hooks.dylib"
    static let fixesName = "Compat.dylib"

    /// The folder that has the two libraries.
    let runtime: URL

    public init(runtime: URL) { self.runtime = runtime }

    /// Copies the tweaks into the app, to be loaded in this order. Also adds what keeps its programs from crashing over
    /// things that their new signature does not allow, as far as `plans` has them, by the path of the part.
    ///
    /// Gives back what has to change in the load commands of the app's files, by their path in it.
    public func add(
        _ tweaks: [(tweak: Tweak, folder: URL)], fixing plans: [String: EntitlementPlan] = [:], to app: AppBundle
    ) throws -> [String: BundleSigner.Edit] {
        var edits: [String: BundleSigner.Edit] = [:]
        // An app that went through here before still has the tweaks from then.
        let hasHooks = !tweaks.isEmpty || Self.loads(Self.hooksName, app.main)
        if hasHooks {
            guard Self.canLoadMore(app.main) else { throw Problem.onlyTakesItsOwnCode }
            if !tweaks.isEmpty { edits = try addTweaks(tweaks, to: app) }
            try copy(Self.hooksName, into: app)
            try Self.keepOnlyPlainCode(of: app.main)
            edits[app.main.executable] = Self.load(Self.hooksName, from: app.main)
        }

        let fixed = try addSetups(plans, to: app)
        guard !fixed.isEmpty else { return edits }
        try copy(Self.fixesName, into: app)
        // The hooks bring the fixes along, see `Hooks` in project.yml. That way they are there before any tweak is, and
        // no program needs space for more than one load command.
        for part in fixed where !(part.path.isEmpty && hasHooks) {
            try Self.keepOnlyPlainCode(of: part)
            edits[part.inApp(part.executable)] = Self.load(Self.fixesName, from: part)
        }
        return edits
    }

    // MARK: - Programs with signed pointers

    /// Since iOS 26, an app can bring a second copy of its program that is built with signed pointers. iOS prefers that
    /// one, and loads nothing into it that is not built the same way, which goes for most tweaks and for our libraries.
    /// Into the plain copy it loads both kinds.
    private static func plainCode(of part: AppBundle.Part) -> (slice: MachOSlice, isAlone: Bool)? {
        let slices = (try? MachOFile(contentsOf: part.executableFile))?.slices ?? []
        return slices.first { $0.architecture.isARM64 && !$0.architecture.isARM64e }.map { ($0, slices.count == 1) }
    }

    private static func canLoadMore(_ part: AppBundle.Part) -> Bool { plainCode(of: part) != nil }

    private static func keepOnlyPlainCode(of part: AppBundle.Part) throws {
        guard let plain = plainCode(of: part), !plain.isAlone else { return }
        // Not in place, because the slice is read from the same file while it gets written.
        try plain.slice.bytes.data.write(to: part.executableFile, options: .atomic)
    }

    // MARK: - Our own libraries

    private func copy(_ name: String, into app: AppBundle) throws {
        let folder = app.folder.appending(path: Self.folderName, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: folder.appending(path: name))
        try FileManager.default.copyItem(at: runtime.appending(path: name), to: folder.appending(path: name))
    }

    private static func path(of name: String, from part: AppBundle.Part) -> String {
        let depth = part.path.isEmpty ? 0 : part.path.pathParts.count
        return "@executable_path/" + String(repeating: "../", count: depth) + "\(folderName)/\(name)"
    }

    private static func loads(_ name: String, _ part: AppBundle.Part) -> Bool {
        let slices = (try? MachOFile(contentsOf: part.executableFile))?.slices ?? []
        return slices.contains { $0.libraries.contains { $0.path == path(of: name, from: part) } }
    }

    /// Makes a program load one of them. It starts without it when there is something wrong with that.
    private static func load(_ name: String, from part: AppBundle.Part) -> BundleSigner.Edit {
        let path = path(of: name, from: part)
        return { editor in
            guard !editor.slice.libraries.contains(where: { $0.path == path }) else { return }
            editor.addLibrary(path, weak: true)
        }
    }

    // MARK: - Tweaks

    private func addTweaks(
        _ tweaks: [(tweak: Tweak, folder: URL)], to app: AppBundle
    ) throws -> [String: BundleSigner.Edit] {
        let files = FileManager.default
        let folder = app.folder.appending(path: Self.folderName, directoryHint: .isDirectory)
        try removeOldTweaks(from: app.folder)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let frameworks = try TweakReport.frameworks(among: files.subpathsOfDirectory(atPath: app.folder.path))
        let platform = Self.plainCode(of: app.main)?.slice.platform ?? .iOS

        var names: Set<String> = [], loaded: [String] = [], bundles: [String] = []
        for (tweak, source) in tweaks {
            // Two tweaks can bring the same library. One is enough.
            for (name, file) in TweakReport.libraries(in: source) where !Dependency.isHooks(name) && !names.contains(name) {
                // One that would not load helps nobody, and the tweak may do without it.
                guard let contents = Self.usableContents(of: file, on: platform) else { continue }
                let parts = name.pathParts
                if parts.count > 1 {
                    try files.copyItem(at: file.deletingLastPathComponent(), to: folder.appending(path: parts[0]))
                }
                try contents.write(to: folder.appending(path: name), options: .atomic)
                names.insert(name)
            }
            let isComplete = tweak.libraries.allSatisfy { names.contains($0) || Dependency.isHooks($0) }
            guard isComplete else { throw Problem.cannotLoad(tweak.name) }
            loaded += tweak.libraries.filter { !loaded.contains($0) && names.contains($0) }
            bundles += try addBundles(from: source, to: app.folder)
        }
        let list = PropertyList.dictionary([
            "Libraries": .array(loaded.map(PropertyList.string)), "Bundles": .array(bundles.map(PropertyList.string)),
            "Build": .string(UUID().uuidString),
        ])
        try PropertyListSerialization.data(fromPropertyList: list.foundationValue, format: .binary, options: 0)
            .write(to: folder.appending(path: Self.listName))

        return Dictionary(uniqueKeysWithValues: names.map {
            ("\(Self.folderName)/\($0)", Self.edit(for: $0, among: names, app: frameworks))
        })
    }

    /// Nil when the system would not load it.
    private static func usableContents(of library: URL, on platform: MachOSlice.Platform) -> Data? {
        guard let file = try? MachOFile(contentsOf: library), file.sliceForApps(on: platform)?.isEncrypted == false else {
            return nil
        }
        return file.fileForApps(on: platform)
    }

    /// When the app went through here before, everything from then goes.
    private func removeOldTweaks(from app: URL) throws {
        let folder = app.appending(path: Self.folderName, directoryHint: .isDirectory)
        let list = PropertyList(contentsOf: folder.appending(path: Self.listName))
        for name in list?.dictionaryValue?["Bundles"]?.stringsValue ?? []
            where name.hasSuffix(".bundle") && name.isFileName {
            try? FileManager.default.removeItem(at: app.appending(path: name))
        }
        try? FileManager.default.removeItem(at: folder)
    }

    /// Gives back the names of those that the app did not have itself.
    private func addBundles(from tweak: URL, to app: URL) throws -> [String] {
        let source = tweak.appending(path: Tweak.bundlesName), files = FileManager.default
        return try ((try? files.contentsOfDirectory(atPath: source.path)) ?? []).filter { name in
            let target = app.appending(path: name)
            guard !files.fileExists(atPath: target.path) else { return false }
            try files.copyItem(at: source.appending(path: name), to: target)
            return true
        }
    }

    /// Points a library of a tweak at where the others are now. `app` is what the app has in Frameworks.
    static func edit(
        for name: String, among names: Set<String>, app: Set<String> = [],
        isSystem: @escaping @Sendable (String) -> Bool = TweakReport.isSystem
    ) -> BundleSigner.Edit {
        let start = "@loader_path/" + (name.isFileName ? "" : "../")
        return { editor in
            var used = Set(editor.slice.libraries.map(\.path))
            for library in editor.slice.libraries {
                var path = switch Dependency.resolve(library.path, tweaks: names, app: app, isSystem: isSystem) {
                case .hooks: start + hooksName
                case let .tweak(other): start + other
                // The system finds them by these two names already.
                case let .app(other) where !["@rpath/", "@executable_path/"].contains(where: library.path.hasPrefix):
                    "@executable_path/Frameworks/\(other)"
                default: library.path
                }
                guard path != library.path else { continue }
                // Several of the old names can lead to the same library. iOS does not load a file that names one twice,
                // so every further time it is spelled a little differently.
                while !used.insert(path).inserted { path = path.replacing(
                    "@loader_path/",
                    with: "@loader_path/./",
                    maxReplacements: 1
                ) }
                editor.redirectLibrary(library.path, to: path)
            }
        }
    }

    // MARK: - Launch fixes

    /// Leaves a note for the fixes with every program that needs some, and gives back those programs. Only what was lost
    /// and is known to matter counts, and apps that come with a fix of this kind already are left alone.
    private func addSetups(_ plans: [String: EntitlementPlan], to app: AppBundle) throws -> [AppBundle.Part] {
        guard !plans.isEmpty, !Self.hasFixes(app) else { return [] }
        return try app.parts.filter { part in
            guard let plan = plans[part.path], part.path.path(in: "Watch") == nil, Self.canLoadMore(part),
                  let setup = Self.setup(for: part, of: app, plan) else { return false }
            try PropertyListSerialization.data(
                fromPropertyList: PropertyList.dictionary(setup).foundationValue, format: .binary, options: 0
            ).write(to: part.folder.appending(path: "SignerCompat.plist"), options: .atomic)
            return true
        }
    }

    /// Nil when there is nothing to fix.
    private static func setup(
        for part: AppBundle.Part, of app: AppBundle, _ plan: EntitlementPlan
    ) -> [String: PropertyList]? {
        // From when the app went through here before. What it lost then is not in its signature any more.
        let before = PropertyList(contentsOf: part.folder.appending(path: "SignerCompat.plist"))?.dictionaryValue ?? [:]

        var setup: [String: PropertyList] = [:]
        let granted = plan.granted["com.apple.security.application-groups"]?.stringsValue ?? []
        let groups = Set(plan.lostGroups + (before["AppGroups"]?.stringsValue ?? [])).subtracting(granted).sorted()
        if !groups.isEmpty {
            setup["AppGroups"] = .array(groups.map(PropertyList.string))
            var entitlements = plan.granted
            entitlements["com.apple.security.application-groups"] = .array((granted + groups).map(PropertyList.string))
            setup["Entitlements"] = (try? PropertyListSerialization.data(
                fromPropertyList: PropertyList.dictionary(entitlements).foundationValue, format: .xml, options: 0
            )).map(PropertyList.data)
        }
        if before["NoCloud"] != nil || plan.lost.contains(where: { $0.hasPrefix("com.apple.developer.icloud") }) {
            setup["NoCloud"] = .boolean(true)
        }
        // Most apps leave it to iOS to pick their group. Only those that have a name written into them need help.
        let teams = plan.oldKeychainPrefixes.filter { mentions($0, in: part, of: app) }
            .union(before["OldTeams"]?.stringsValue ?? [])
        if !teams.isEmpty { setup["OldTeams"] = .array(teams.sorted().map(PropertyList.string)) }
        return setup.isEmpty ? nil : setup
    }

    /// Whether the text is anywhere in the code that a program has with it, not counting signatures.
    private static func mentions(_ text: String, in part: AppBundle.Part, of app: AppBundle) -> Bool {
        var files = [part.folder.appending(path: part.executable)]
        if part.path.isEmpty {
            files += app.parts.filter { $0.kind == .framework }.map { $0.folder.appending(path: $0.executable) }
            files += part.looseCode.map { part.folder.appending(path: $0) }
        }
        let wanted = Data(text.utf8)
        return files.contains { file in
            guard let slices = try? MachOFile(contentsOf: file).slices else { return false }
            return slices.contains { slice in
                guard let end = try? slice.codeEnd else { return false }
                return slice.bytes.data.prefix(end).range(of: wanted) != nil
            }
        }
    }

    private static func hasFixes(_ app: AppBundle) -> Bool {
        app.parts.flatMap { [$0.executable] + $0.looseCode }.contains { name in
            ["sideloadfix", "sideloadpatch", "ipagroups", "eidergroups"].contains { name.lowercased().contains($0) }
        }
    }
}
