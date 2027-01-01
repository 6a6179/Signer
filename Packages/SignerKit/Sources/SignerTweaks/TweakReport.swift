import Foundation
import MachO
import SignerMachO
import SignerStrings

/// What can be told about a tweak without trying it.
public struct TweakReport: Sendable, Equatable {
    public enum Verdict: Int, Sendable, Comparable {
        case shouldWork, mayNotWork, wontLoad

        public static func < (first: Verdict, second: Verdict) -> Bool { first.rawValue < second.rawValue }
    }

    public enum Finding: Sendable, Hashable {
        case damaged(String)
        /// Built for other processors than those of iPhones, or for a Mac.
        case wrongKind(String)
        case encrypted(String)
        /// Libraries it cannot do without, and that nobody has.
        case missing([String])
        /// It changes C functions. That works for the functions of iOS and not for those of the app.
        case hooksFunctions
        /// It overwrites code, which iOS does not allow.
        case changesCode
        /// It was made for other apps, by their bundle IDs.
        case madeFor([String])
        /// It comes with this library, but the app gets the one that an earlier tweak has under the same name. `isAll` when
        /// nothing is left then of what it loads.
        case replaced(String, by: String, isAll: Bool)
        /// It does nothing on its own. Other tweaks need what it has.
        case onlyLibraries

        var verdict: Verdict {
            switch self {
            case .damaged, .wrongKind, .encrypted, .missing, .replaced(_, by: _, isAll: true): .wontLoad
            case .hooksFunctions, .changesCode, .madeFor, .replaced: .mayNotWork
            case .onlyLibraries: .shouldWork
            }
        }
    }

    public var findings: [Finding]
    public var verdict: Verdict { findings.map(\.verdict).max() ?? .shouldWork }

    /// `tweaks` are all of those for the same app, this one included, with the folders where they were taken apart.
    /// `files` are the paths of what the app has in it.
    public init(
        _ tweak: Tweak, among tweaks: [(tweak: Tweak, folder: URL)], bundleID: String, files: [String] = [],
        isSystem: (String) -> Bool = Self.isSystem
    ) {
        let frameworks = Self.frameworks(among: files)
        // The app gets one library of each name, and that is the first one that would load.
        var own: [String: URL] = [:], copies: [String: (file: URL, place: Int)] = [:]
        let place = tweaks.firstIndex { $0.tweak.id == tweak.id } ?? 0
        for (index, (_, folder)) in tweaks.enumerated() {
            for (name, file) in Self.libraries(in: folder) {
                if index == place { own[name] = file }
                if copies[name] == nil, Self.isUsable(file) { copies[name] = (file, index) }
            }
        }
        let available = Set(own.keys).union(copies.keys)
        var findings: Set<Finding> = tweak.libraries.isEmpty ? [.onlyLibraries] : [], missing: Set<String> = []
        var replaced: [String: Int] = [:]
        // What gets loaded, and everything that it needs in turn. Whatever else is in there does not matter.
        var waiting = tweak.libraries.isEmpty ? Array(own.keys) : tweak.libraries, seen: Set<String> = []
        while let name = waiting.popLast() {
            // The library that has the functions for hooks is not one that uses them, and ours takes its place.
            guard !Dependency.isHooks(name), seen.insert(name).inserted else { continue }
            // What it loads itself has to be there when its turn comes. What that needs can also come later.
            let copy = copies[name].flatMap { $0.place <= place || !tweak.libraries.contains(name) ? $0 : nil }
            if let mine = own[name], let copy, copy.place < place,
               !FileManager.default.contentsEqual(atPath: mine.path, andPath: copy.file.path) {
                replaced[name] = copy.place
            }
            guard let file = copy?.file ?? own[name], let program = try? MachOFile(contentsOf: file) else {
                findings.insert(.damaged(name))
                continue
            }
            guard let slice = program.sliceForApps() else {
                findings.insert(.wrongKind(name))
                continue
            }
            if slice.isEncrypted { findings.insert(.encrypted(name)) }
            for library in slice.libraries where library.link == .required || library.link == .reexported {
                switch Dependency.resolve(library.path, tweaks: available, app: frameworks, isSystem: isSystem) {
                case .missing: missing.insert(Dependency.shortName(of: library.path))
                case let .tweak(other): waiting.append(other)
                default: break
                }
            }
            let hooks: Set = ["_MSHookFunction", "_LHHookFunctions"], patches: Set = ["_MSHookMemory", "_LHPatchMemory"]
            let symbols = (try? slice.importedSymbols(among: hooks.union(patches))) ?? []
            if !symbols.isDisjoint(with: hooks) { findings.insert(.hooksFunctions) }
            if !symbols.isDisjoint(with: patches) { findings.insert(.changesCode) }
        }
        let isAll = tweak.libraries.allSatisfy { replaced[$0] != nil }
        for (name, other) in replaced {
            findings.insert(.replaced(
                name, by: tweaks[other].tweak.name, isAll: isAll && tweak.libraries.contains(name)
            ))
        }
        if !missing.isEmpty { findings.insert(.missing(missing.sorted())) }
        if !tweak.targets.isEmpty, !tweak.targets.contains(bundleID) { findings.insert(.madeFor(tweak.targets)) }
        self.findings = findings.sorted { ($1.verdict, "\($0)") < ($0.verdict, "\($1)") }
    }

    private static func isUsable(_ library: URL) -> Bool {
        (try? MachOFile(contentsOf: library))?.sliceForApps()?.isEncrypted == false
    }

    /// Whether iOS has this library. They exist only as parts of one large file, and this is how to ask for them.
    public static func isSystem(_ path: String) -> Bool { _dyld_shared_cache_contains_path(path) }

    /// What an app has in the only place where the system looks for its libraries, by the names others know it by.
    static func frameworks(among files: [String]) -> Set<String> {
        Set(files.compactMap { $0.path(in: "Frameworks") }.map(Dependency.shortName))
    }

    /// Every library in the folder of a tweak, with the name others know it by.
    static func libraries(in folder: URL) -> [(name: String, file: URL)] {
        let root = folder.appending(path: Tweak.librariesName, directoryHint: .isDirectory)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return names.sorted().compactMap { name in
            if name.hasSuffix(".dylib") { return (name, root.appending(path: name)) }
            guard name.hasSuffix(".framework") else { return nil }
            // Some only have pictures and texts in them.
            let program = "\(name)/\((name as NSString).deletingPathExtension)"
            return Tweak.isRegularFile(root.appending(path: program)) ? (program, root.appending(path: program)) : nil
        }
    }
}
