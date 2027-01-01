import Foundation
import SignerStrings
import ZIPFoundation

/// What an IPA says about the app inside it, read without unpacking the archive.
public struct IPAInfo: Sendable, Equatable {
    public enum Problem: Error, Equatable {
        /// Not a zip archive, or one that is damaged.
        case unreadable
        /// A zip archive without exactly one app in `Payload`.
        case noApp
        /// The app's Info.plist is missing something it cannot do without.
        case incomplete(String)
        case tooLarge(String)
    }

    public var bundleID: String
    public var name: String
    public var version: String
    public var build: String
    /// The app's folder in the archive, such as `Payload/Thing.app`.
    public var folder: String
    public var fileSize: Int64
    /// The provisioning profile the app was signed with, exactly as it is in the archive.
    public var profile: Data?

    public init(contentsOf file: URL) throws(Problem) {
        guard let archive = try? Archive(url: file, accessMode: .read, pathEncoding: nil) else { throw .unreadable }

        var plists: [(folder: String, entry: Entry)] = []
        var profiles: [String: Entry] = [:]
        for entry in archive where entry.type == .file {
            let parts = entry.path.pathParts
            guard parts.count == 3, parts[0] == "Payload", parts[1].hasSuffix(".app") else { continue }
            let folder = parts[..<2].joined(separator: "/")
            if parts[2] == "Info.plist" {
                plists.append((folder, entry))
            }
            if parts[2] == "embedded.mobileprovision" {
                profiles[folder] = entry
            }
        }
        guard plists.count == 1, let (folder, entry) = plists.first else { throw .noApp }

        let data = try Self.read(entry, from: archive)
        guard let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw .incomplete("Info.plist")
        }
        func text(_ key: String) -> String? {
            (plist[key] as? String).flatMap { $0.isEmpty ? nil : $0 }
        }
        guard let bundleID = text("CFBundleIdentifier") else { throw .incomplete("CFBundleIdentifier") }
        guard let executable = text("CFBundleExecutable") else { throw .incomplete("CFBundleExecutable") }

        self.bundleID = bundleID
        self.folder = folder
        name = text("CFBundleDisplayName") ?? text("CFBundleName") ?? executable
        build = text("CFBundleVersion") ?? text("CFBundleShortVersionString") ?? "1"
        version = text("CFBundleShortVersionString") ?? build
        fileSize = Int64((try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        profile = if let entry = profiles[folder] {
            try Self.read(entry, from: archive)
        } else {
            nil
        }
    }

    /// Both files this reads are a few kilobytes in every real app.
    private static let largestFile = 8 * 1024 * 1024

    private static func read(_ entry: Entry, from archive: Archive) throws(Problem) -> Data {
        // What the archive claims is checked first, and what comes out is counted too, because the claim can be a lie.
        guard entry.uncompressedSize <= largestFile else { throw .tooLarge(entry.path) }
        var data = Data()
        do {
            _ = try archive.extract(entry) { chunk in
                data.append(chunk)
                if data.count > largestFile {
                    throw Problem.tooLarge(entry.path)
                }
            }
        } catch let problem as Problem {
            throw problem
        } catch {
            throw .unreadable
        }
        return data
    }
}
