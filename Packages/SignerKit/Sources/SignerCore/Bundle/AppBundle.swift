import Foundation
import SignerMachO
import SignerStrings

/// An app as it lies unpacked in a folder, with everything in it that is code.
public struct AppBundle: Sendable {
    public enum Problem: Error, Equatable {
        case noInfo(path: String)
        case noExecutable(path: String)
        /// The program itself is broken, or not one that can be signed.
        case badExecutable(path: String, MachOProblem)
        case encrypted(path: String)
        /// More programs or more entitlements than any real app has.
        case tooMuch
    }

    /// Why no iPhone or iPad can run a program, however well it is signed.
    public enum Obstacle: String, Sendable, Codable {
        /// From before 2017, when iOS stopped running these.
        case only32Bit
        /// Built for the simulator on a Mac.
        case simulator
        /// For a Mac, an Apple TV or something else.
        case otherSystem

        init?(_ program: MachOFile) {
            let fitting = program.slices.filter(\.architecture.isARM64)
            if fitting.contains(where: { $0.platform == .iOS || $0.platform == nil }) { return nil }
            let platforms = program.slices.compactMap(\.platform)
            if platforms.contains(.iOSSimulator) {
                self = .simulator
            } else if platforms.contains(where: { $0 != .iOS }) {
                self = .otherSystem
            } else {
                self = .only32Bit
            }
        }
    }

    /// The app itself or a bundle inside of it that has a program or a library of its own.
    public struct Part: Sendable {
        public enum Kind: Sendable, Equatable {
            /// The app, or an Apple Watch app that comes with it.
            case app
            case appExtension
            case framework
            case other
        }

        /// Where it is in the app, such as `PlugIns/Widget.appex`. Empty for the app itself.
        public let path: String
        public let folder: URL
        public internal(set) var info: [String: PropertyList]
        /// The name of its program, which is in the folder itself.
        public let executable: String
        /// Other code that belongs to it and is in no bundle, relative to its folder.
        public let looseCode: [String]
        /// What the program was allowed to do so far. Nil when it is not signed, so there is no telling.
        public let entitlements: [String: PropertyList]?
        public let obstacle: Obstacle?

        public var kind: Kind {
            switch (path as NSString).pathExtension.lowercased() {
            case "app", "": .app
            case "appex": .appExtension
            case "framework": .framework
            default: .other
            }
        }

        /// Whether iOS starts it as a program of its own, which takes a profile and entitlements.
        public var isProgram: Bool { kind == .app || kind == .appExtension }

        public var bundleID: String { info["CFBundleIdentifier"]?.stringValue ?? "" }

        /// For people to read, so there is a limit to how long it can be.
        public var name: String {
            for key in ["CFBundleDisplayName", "CFBundleName"] {
                if let name = info[key]?.stringValue, !name.isEmpty { return name.cut(to: 300) }
            }
            return executable
        }

        var infoFile: URL { folder.appending(path: "Info.plist") }
        public var executableFile: URL { folder.appending(path: executable) }

        /// The name of something in this part, seen from the app.
        public func inApp(_ name: String) -> String { path.isEmpty ? name : "\(path)/\(name)" }
    }

    public let folder: URL
    /// From the inside out, with the app itself at the end. Signing has to go in this order, because the signature of
    /// each part covers the finished parts inside of it.
    public internal(set) var parts: [Part]

    public var main: Part { parts[parts.count - 1] }

    /// Goes through the whole folder. Links are not followed. `room` is how large the entitlements of all programs may be
    /// together, as `PropertyList` counts it.
    public init(folder: URL, room: Int = .max) throws {
        self.folder = folder
        var bundles: [(path: String, info: [String: PropertyList], executable: String)] = []
        var code: Set<String> = []

        for item in try FileTree.items(in: folder) where item.kind == .file {
            let directory = (item.path as NSString).deletingLastPathComponent
            if (item.path as NSString).lastPathComponent == "Info.plist" {
                let info = PropertyList(contentsOf: folder.appending(path: item.path))?.dictionaryValue
                if let info, let executable = info["CFBundleExecutable"]?.stringValue, executable.isFileName {
                    bundles.append((directory, info, executable))
                } else if directory.isEmpty {
                    throw info == nil ? Problem.noInfo(path: "") : Problem.noExecutable(path: "")
                }
            } else if MachOFile.isLikely(at: folder.appending(path: item.path)) {
                code.insert(item.path)
            }
        }
        guard bundles.contains(where: \.path.isEmpty) else { throw Problem.noInfo(path: "") }

        // A bundle counts when its program is really there. Bundles with nothing but resources are only files.
        bundles.removeAll { bundle in
            let program = bundle.path.isEmpty ? bundle.executable : "\(bundle.path)/\(bundle.executable)"
            return !code.contains(program) && !bundle.path.isEmpty && !bundle.path.hasSuffix(".appex")
        }
        for bundle in bundles {
            code.remove(bundle.path.isEmpty ? bundle.executable : "\(bundle.path)/\(bundle.executable)")
        }

        func depth(_ path: String) -> Int { path.isEmpty ? 0 : path.pathParts.count }
        bundles.sort { (depth($1.path), $0.path) < (depth($0.path), $1.path) }

        // The rest belongs to the innermost bundle around it.
        let places = Set(bundles.map(\.path))
        let loose = Dictionary(grouping: code) { Self.host(of: $0, among: places) }

        var parts: [Part] = [], room = room
        for bundle in bundles {
            let partFolder = bundle.path.isEmpty ? folder : folder.appending(path: bundle.path)
            let program = try Self.program(at: partFolder.appending(path: bundle.executable), of: bundle.path)
            // An old signature may well be broken. All that costs is knowing what was in it.
            let entitlements = CodeSignature.entitlements(of: program)
            room -= PropertyList.dictionary(entitlements ?? [:]).size
            guard room >= 0 else { throw Problem.tooMuch }
            parts.append(Part(
                path: bundle.path, folder: partFolder, info: bundle.info, executable: bundle.executable,
                looseCode: (loose[bundle.path] ?? []).compactMap { $0.path(in: bundle.path) }.filter {
                    Self.runs(partFolder.appending(path: $0))
                }.sorted(),
                entitlements: entitlements, obstacle: Obstacle(program)
            ))
        }
        self.parts = parts
    }

    /// The innermost of these bundles that something is in, by their paths. When it is in none, that is the app itself.
    static func host(of path: String, among bundles: Set<String>) -> String {
        var parts = path.pathParts.dropLast()
        while !parts.isEmpty, !bundles.contains(parts.joined(separator: "/")) { parts.removeLast() }
        return parts.joined(separator: "/")
    }

    private static func runs(_ file: URL) -> Bool {
        (try? MachOFile(contentsOf: file))?.slices.allSatisfy(\.kind.runs) == true
    }

    private static func program(at file: URL, of path: String) throws(Problem) -> MachOFile {
        let program: MachOFile
        do {
            program = try MachOFile(contentsOf: file)
        } catch let problem as MachOProblem {
            throw .badExecutable(path: path, problem)
        } catch {
            throw .noExecutable(path: path)
        }
        guard !program.slices.contains(where: \.isEncrypted) else { throw .encrypted(path: path) }
        return program
    }
}

/// The files in a folder.
enum FileTree {
    enum Kind: Sendable {
        case file
        case link
    }

    struct Item: Sendable, Equatable {
        /// Relative to the folder that was gone through.
        var path: String
        var kind: Kind
        var size: Int
    }

    /// Everything that is not a folder, in the order of its path. Links are listed and not followed.
    static func items(in folder: URL) throws -> [Item] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        var failure: (any Error)?
        guard let walk = FileManager.default.enumerator(
            at: folder, includingPropertiesForKeys: Array(keys), options: [.producesRelativePathURLs],
            errorHandler: { _, error in failure = error; return false }
        ) else { throw CocoaError(.fileReadNoSuchFile, userInfo: [NSFilePathErrorKey: folder.path]) }

        var items: [Item] = []
        for case let url as URL in walk {
            let values = try url.resourceValues(forKeys: keys)
            if values.isSymbolicLink == true {
                items.append(Item(path: url.relativePath, kind: .link, size: 0))
            } else if values.isRegularFile == true {
                items.append(Item(path: url.relativePath, kind: .file, size: values.fileSize ?? 0))
            }
        }
        if let failure { throw failure }
        return items.sorted { $0.path < $1.path }
    }
}
