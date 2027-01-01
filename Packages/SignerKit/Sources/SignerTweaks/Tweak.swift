import Foundation
import SignerCore
import SignerMachO
import SignerStrings

/// A tweak that was taken apart. Its files lie in a folder of their own, in `Libraries` and in `Bundles`.
public struct Tweak: Sendable, Codable, Equatable, Identifiable {
    public enum Problem: Error, Equatable {
        /// Neither a library nor a package.
        case notATweak
        case damaged
        case tooLarge
        /// The package has nothing in it that an app could load.
        case nothingToLoad
        /// Compressed in a way that nobody uses.
        case unknownFormat(String)
    }

    public let id: UUID
    public var name: String
    public var version: String?
    /// What gets loaded, in this order, relative to `Libraries`. Empty when it only has libraries for other tweaks.
    public var libraries: [String]
    /// Bundle IDs of the apps it was made for. Empty when it does not say, or when it is for all of them.
    public var targets: [String]

    static let librariesName = "Libraries"
    static let bundlesName = "Bundles"
    private static let limit = 1 << 30
    private static let mostFiles = 50000

    /// Takes a `.dylib`, a `.framework` or a `.deb` apart. `name` is what the file was called. Nothing in a package gets
    /// run, and its scripts are not even looked at.
    public init(_ file: URL, named name: String, into folder: URL) throws {
        id = UUID()
        self.name = (name as NSString).deletingPathExtension
        libraries = []
        targets = []
        let files = FileManager.default
        for part in [Self.librariesName, Self.bundlesName] {
            try files.createDirectory(at: folder.appending(path: part), withIntermediateDirectories: true)
        }
        var isFolder: ObjCBool = false
        guard files.fileExists(atPath: file.path, isDirectory: &isFolder) else { throw Problem.notATweak }

        let plainName = (name as NSString).lastPathComponent
        if isFolder.boolValue {
            guard name.hasSuffix(".framework"), Self.isRegularFile(file.appending(path: self.name)),
                  !Self.hasLinks(file) else { throw Problem.notATweak }
            try files.copyItem(at: file, to: folder.appending(path: "\(Self.librariesName)/\(plainName)"))
            libraries = ["\(plainName)/\(self.name)"]
        } else if MachOFile.isLikely(at: file) {
            let library = Self.freeName(plainName.hasSuffix(".dylib") ? plainName : plainName + ".dylib")
            try files.copyItem(at: file, to: folder.appending(path: "\(Self.librariesName)/\(library)"))
            libraries = [library]
        } else {
            try unpack(file, into: folder)
        }
    }

    static func isRegularFile(_ file: URL) -> Bool {
        (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
    }

    /// Only frameworks for the Mac have links, and one could lead out of the app that all of this goes into.
    private static func hasLinks(_ folder: URL) -> Bool {
        let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isSymbolicLinkKey])
        return files?.contains {
            (try? ($0 as? URL)?.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true
        } ?? true
    }

    /// Our own libraries end up in the same folder of the app, so nobody else can have their names.
    static func freeName(_ library: String) -> String {
        let isTaken = [TweakInjector.hooksName, TweakInjector.fixesName].contains {
            $0.caseInsensitiveCompare(library) == .orderedSame
        }
        return isTaken ? "Tweak-\(library)" : library
    }

    // MARK: - Packages

    private mutating func unpack(_ file: URL, into folder: URL) throws {
        let members: [(name: String, contents: Data)]
        do {
            members = try ArArchive.members(of: Data(contentsOf: file, options: .alwaysMapped))
        } catch is Decompression.Problem {
            throw Problem.notATweak
        }
        func read(_ prefix: String, limit: Int, _ body: (TarArchive.Entry) throws -> Void) throws {
            guard let member = members.first(where: { $0.name.hasPrefix(prefix) }) else { throw Problem.damaged }
            let tar = folder.appending(path: ".unpacking")
            defer { try? FileManager.default.removeItem(at: tar) }
            do {
                let kind = String(member.name.dropFirst(prefix.count).drop { $0 == "." })
                try Decompression.decompress(member.contents, kind: kind, to: tar, limit: limit)
                try TarArchive.read(Data(contentsOf: tar, options: .alwaysMapped), body)
            } catch Decompression.Problem.damaged {
                throw Problem.damaged
            } catch Decompression.Problem.tooLarge {
                throw Problem.tooLarge
            } catch let Decompression.Problem.unknownKind(kind) {
                throw Problem.unknownFormat(kind)
            }
        }

        // Some have a list of all files in there. Only the start of the note itself matters.
        try? read("control.tar", limit: 16 << 20) { entry in
            guard entry.path == "control", case let .file(contents) = entry.kind else { return }
            describe(String(decoding: contents.prefix(64 << 10), as: UTF8.self))
        }
        // Each has a few lines in it, so this is plenty for all of them.
        var filters: [String: Filter] = [:], filterSpace = 1 << 20
        var links: [(name: String, target: String)] = []
        var count = 0, size = 0
        try read("data.tar", limit: Self.limit) { entry in
            guard let place = Self.place(for: entry.path) else { return }
            count += 1
            guard count <= Self.mostFiles else { throw Problem.tooLarge }
            switch (place, entry.kind) {
            case let (.filter(library), .file(contents)):
                filterSpace -= contents.count
                guard filterSpace >= 0 else { return }
                filters[library] = Filter(contents)
            case let (.file(path, loads), .file(contents)):
                let output = folder.appending(path: path)
                try FileManager.default.createDirectory(
                    at: output.deletingLastPathComponent(), withIntermediateDirectories: true
                )
                try contents.write(to: output)
                size += contents.count
                if loads { libraries.append(output.lastPathComponent) }
            case let (.file(path, _), .link(target)) where path.hasSuffix(".dylib"):
                links.append(((path as NSString).lastPathComponent, (target as NSString).lastPathComponent))
            default: break
            }
        }
        // Libraries often have more than one name, each of them a link to the next. A copy does the same and is simpler
        // to sign, but takes space.
        let all = folder.appending(path: Self.librariesName)
        for link in [links, links, links].joined() {
            let library = all.appending(path: link.target), copy = all.appending(path: link.name)
            guard Self.isRegularFile(library), !FileManager.default.fileExists(atPath: copy.path) else { continue }
            size += try library.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size <= Self.limit else { throw Problem.tooLarge }
            try FileManager.default.copyItem(at: library, to: copy)
        }
        func filter(of library: String) -> Filter? { filters[(library as NSString).deletingPathExtension] }
        // Even packages for apps can have parts that change iOS itself.
        for library in Set(libraries) where filter(of: library)?.isForSystem == true {
            libraries.removeAll { $0 == library }
            try FileManager.default.removeItem(at: all.appending(path: library))
        }
        guard !TweakReport.libraries(in: folder).isEmpty else { throw Problem.nothingToLoad }
        libraries = Array(Set(libraries)).sorted()
        let wanted = Set(libraries.flatMap { filter(of: $0)?.bundles ?? [] })
        targets = Array(wanted.map { $0.cut(to: 300) }.sorted().prefix(1000))
        // Every app uses these, so this is how a tweak says that it is for all of them.
        let everywhere = ["UIKit", "Foundation", "CoreFoundation", "Security"].map { "com.apple.\($0)" }
        if targets.contains(where: everywhere.contains) { targets = [] }
    }

    private mutating func describe(_ control: String) {
        for line in control.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2, !parts[1].isEmpty else { continue }
            switch parts[0].lowercased() {
            case "name": name = parts[1].cut(to: 100)
            case "version": version = parts[1].cut(to: 50)
            default: break
            }
        }
    }

    /// Which programs a library is for. It gets loaded into those that match any of this.
    private struct Filter {
        let bundles: [String], programs: [String], hasClasses: Bool

        init(_ file: Data) {
            let filter = PropertyList(contents: file)?.dictionaryValue?["Filter"]?.dictionaryValue ?? [:]
            bundles = filter["Bundles"]?.stringsValue ?? []
            programs = filter["Executables"]?.stringsValue ?? []
            hasClasses = filter["Classes"] != nil
        }

        /// Whether it names nothing but parts of iOS.
        var isForSystem: Bool {
            guard !hasClasses, !bundles.isEmpty || !programs.isEmpty else { return false }
            return programs.allSatisfy(Self.isPartOfSystem) && bundles.allSatisfy {
                $0.hasPrefix("com.apple.") && Self.isPartOfSystem(String($0.dropFirst("com.apple.".count)))
            }
        }

        /// The two that most tweaks change, and whatever runs in the background, which has a name like `cfprefsd`.
        private static func isPartOfSystem(_ program: String) -> Bool {
            ["springboard", "preferences"].contains(program.lowercased())
                || program.hasSuffix("d") && program == program.lowercased()
        }
    }

    private enum Place {
        case file(String, loads: Bool)
        /// Says which apps the library of that name is for.
        case filter(String)
    }

    /// Where something in a package belongs. Nil for everything that only makes sense on a jailbroken device, such as
    /// pages for the Settings app.
    private static func place(for path: String) -> Place? {
        var parts = path.pathParts
        // Packages for newer jailbreaks have everything in here.
        if parts.starts(with: ["var", "jb"]) { parts.removeFirst(2) }
        guard parts.count > 1, let last = parts.last else { return nil }
        let name = freeName(last)
        func inside(_ ending: String) -> String? {
            parts.firstIndex { $0.hasSuffix(ending) }.map { parts[$0...].joined(separator: "/") }
        }

        let folder = parts[parts.count - 2]
        if ["DynamicLibraries", "TweakInject"].contains(folder) {
            if name.hasSuffix(".dylib") { return .file("\(librariesName)/\(name)", loads: true) }
            guard name.hasSuffix(".plist") else { return nil }
            return .filter((freeName((name as NSString).deletingPathExtension + ".dylib") as NSString).deletingPathExtension)
        }
        let isShared = parts.starts(with: ["Library", "Frameworks"]) || parts.starts(with: ["usr", "lib"])
        if isShared, let framework = inside(".framework") { return .file("\(librariesName)/\(framework)", loads: false) }
        if isShared, name.hasSuffix(".dylib") { return .file("\(librariesName)/\(name)", loads: false) }
        if parts.starts(with: ["Library", "Application Support"]), let bundle = inside(".bundle") {
            return .file("\(bundlesName)/\(bundle)", loads: false)
        }
        return nil
    }
}
