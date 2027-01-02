import Foundation
import SignerStrings

/// What someone wants to be different about an app before it gets signed.
public struct AppChanges: Sendable, Equatable, Codable {
    /// Nil keeps what the app has.
    public var bundleID: String?
    public var name: String?
    public var version: String?
    public var removesExtensions = false
    public var removesWatchApp = false
    /// Nil is no. Records from before this was a choice do not have it.
    public var removesClips: Bool?

    public init(bundleID: String? = nil, name: String? = nil, version: String? = nil) {
        self.bundleID = bundleID
        self.name = name
        self.version = version
    }

    public enum Problem: Error, Equatable {
        case invalidBundleID(String)
    }

    /// A name for one signed copy of an app, in the form of a type of file that the app says it knows.
    ///
    /// iOS does not tell others whether an app is installed, but it does tell them which types of files there are. So this
    /// one is known from the moment on that the copy is installed. No file is ever of that type.
    public static func newTag() -> String { tagPrefix + UUID().uuidString.lowercased() }

    private static let tagPrefix = "cat.string.signer.copy."

    private static func add(_ tag: String, to info: inout [String: PropertyList]) {
        // Somebody can have signed the app with Signer before.
        let others = (info["UTExportedTypeDeclarations"]?.arrayValue ?? []).filter {
            $0.dictionaryValue?["UTTypeIdentifier"]?.stringValue?.hasPrefix(tagPrefix) != true
        }
        info["UTExportedTypeDeclarations"] = .array(others + [.dictionary([
            "UTTypeIdentifier": .string(tag), "UTTypeDescription": .string("Signed with Signer"),
            "UTTypeConformsTo": .array([]), "UTTypeTagSpecification": .dictionary([:]),
        ])])
    }

    public static let longestBundleID = 155

    /// Letters, digits, dots and hyphens, with something between the dots.
    public static func isValid(bundleID: String) -> Bool {
        let parts = bundleID.split(separator: ".", omittingEmptySubsequences: false)
        return bundleID.utf8.count <= longestBundleID && parts.count >= 2 && parts.allSatisfy { part in
            !part.isEmpty && part.unicodeScalars.allSatisfy(isAllowed)
        }
    }

    /// In a bundle ID, between the dots.
    public static func isAllowed(_ character: Unicode.Scalar) -> Bool {
        switch character {
        case "a" ... "z", "A" ... "Z", "0" ... "9", "-": true
        default: false
        }
    }

    /// Changes the unpacked app, and clears away what is left of its old signature. Gives back what is there now.
    public func apply(to app: AppBundle, tag: String? = nil) throws -> AppBundle {
        if let bundleID, !Self.isValid(bundleID: bundleID) { throw Problem.invalidBundleID(bundleID) }
        let files = FileManager.default
        func remove(_ path: String) throws {
            let url = app.folder.appending(path: path)
            // Not whether it exists, because that follows links, and a link that leads nowhere has to go as well.
            guard (try? files.attributesOfItem(atPath: url.path)) != nil else { return }
            try files.removeItem(at: url)
        }

        if removesExtensions {
            // A watch app has extensions as well, and does not work without them.
            for part in app.parts where part.kind == .appExtension && part.path.path(in: "Watch") == nil {
                try remove(part.path)
            }
            try remove("Extensions")
        }
        if removesExtensions || removesClips == true { try remove("AppClips") }
        if removesWatchApp {
            try remove("Watch")
            try remove("com.apple.WatchPlaceholder")
        }

        var app = app
        app.parts.removeAll { !files.fileExists(atPath: $0.folder.path) }
        for part in app.parts {
            for leftover in [ResourceSeal.folderName, "CodeResources", "SC_Info", "_MASReceipt"] {
                try remove(part.inApp(leftover))
            }
            if part.isProgram { try remove(part.inApp("embedded.mobileprovision")) }
        }

        let before = Dictionary(app.parts.map { ($0.path, $0.info) }) { first, _ in first }, old = app.main.bundleID
        try limitSiri(in: &app)
        rename(&app)
        if let name { try setName(name, of: &app) }
        if let version { app.parts[app.parts.count - 1].info["CFBundleShortVersionString"] = .string(version) }
        // Apple cuts apps down to one model of phone and notes it here. On any other one iOS then refuses to install.
        app.parts[app.parts.count - 1].info["UISupportedDevices"] = nil
        if let tag { Self.add(tag, to: &app.parts[app.parts.count - 1].info) }

        for part in app.parts where part.info != before[part.path] {
            try PropertyListSerialization.data(
                fromPropertyList: PropertyList.dictionary(part.info).foundationValue, format: .binary, options: 0
            ).write(to: part.infoFile, options: .atomic)
        }
        if let bundleID, bundleID != old { try renameExtensionPoints(in: app.folder, from: old, to: bundleID) }
        return app
    }

    /// iOS does not install an app when Siri can do more with it on the watch than on the phone, which is what happens when
    /// the extension for Siri goes on the phone and stays on the watch.
    private func limitSiri(in app: inout AppBundle) throws {
        let extensions = app.parts.filter {
            $0.info["NSExtension"]?.dictionaryValue?["NSExtensionPointIdentifier"] == .string("com.apple.intents-service")
        }
        func intents(_ part: AppBundle.Part) -> Set<String> {
            let more = part.info["NSExtension"]?.dictionaryValue?["NSExtensionAttributes"]?.dictionaryValue
            return Set(part.info["INIntentsSupported"]?.stringsValue ?? [])
                .union(more?["IntentsSupported"]?.stringsValue ?? [])
        }
        func isOnWatch(_ part: AppBundle.Part) -> Bool { part.path.path(in: "Watch") != nil }

        let known = extensions.filter { !isOnWatch($0) }.reduce(intents(app.main)) { $0.union(intents($1)) }
        for part in extensions where isOnWatch(part) && !intents(part).isSubset(of: known) {
            try FileManager.default.removeItem(at: part.folder)
            app.parts.removeAll { $0.path == part.path || $0.path.path(in: part.path) != nil }
        }
        for (index, part) in app.parts.enumerated()
            where part.kind == .app && isOnWatch(part) && !intents(part).isSubset(of: known) {
            app.parts[index].info["INIntentsSupported"] = nil
        }
    }

    // MARK: - Bundle ID

    /// `com.old.app.widget` becomes `com.new.app.widget`. Nil for names that have nothing to do with the app's.
    private static func renamed(_ name: String, from old: String, to new: String) -> String? {
        if name == old { return new }
        return name.hasPrefix(old + ".") ? new + name.dropFirst(old.count) : nil
    }

    /// What the app and all programs in it are going to be called, by their paths. `parts` has their names from before.
    ///
    /// iOS insists on three things, or it does not install the app: a program is named after the one it is in, no two
    /// have the same name, and in `Extensions` only one more word may follow. Apps that were put together wrong do not
    /// keep to that, for instance when somebody only changed the ID of the app itself. Those get repaired.
    public func bundleIDs(of parts: [(path: String, bundleID: String)]) -> [String: String] {
        let old = Dictionary(parts.map { ($0.path, $0.bundleID) }) { first, _ in first }, programs = Set(old.keys)
        var new = ["": bundleID ?? old[""] ?? ""], taken = Set(new.values)
        // From the outside in, so that the one around it has its name already.
        for path in old.keys.sorted(by: { ($0.pathParts.count, $0) < ($1.pathParts.count, $1) }) where !path.isEmpty {
            let host = AppBundle.host(of: path, among: programs), id = old[path] ?? "", start = (old[host] ?? "") + "."
            var rest = id.hasPrefix(start) ? String(id.dropFirst(start.count)) : ""
            if rest.isEmpty || (rest.contains(".") && path.path(in: host)?.path(in: "Extensions") != nil) {
                rest = id.split(separator: ".").last.map(String.init) ?? "extension"
            }
            let name = (new[host] ?? "") + "." + rest
            var free = name, count = 1
            while !taken.insert(free).inserted {
                count += 1
                free = name + "\(count)"
            }
            new[path] = free
        }
        return new
    }

    private func rename(_ app: inout AppBundle) {
        let old = app.main.bundleID, new = bundleID ?? old
        let ids = bundleIDs(of: app.parts.filter(\.isProgram).map { ($0.path, $0.bundleID) }), programs = Set(ids.keys)
        for index in app.parts.indices where app.parts[index].isProgram {
            let path = app.parts[index].path
            var info = app.parts[index].info
            info["CFBundleIdentifier"] = ids[path].map(PropertyList.string)

            // Both a watch app and its extension say which app they belong to, and iOS checks that.
            let host = path.path(in: "Watch") == nil ? nil : ids[AppBundle.host(of: path, among: programs)]
            func change(_ path: String..., to name: String? = nil) {
                Self.change(path[...], in: &info) { value in
                    (name ?? value.stringValue.flatMap { Self.renamed($0, from: old, to: new) }).map(PropertyList.string)
                }
            }
            change("WKCompanionAppBundleIdentifier", to: host)
            change("NSExtension", "NSExtensionAttributes", "WKAppBundleIdentifier", to: host)
            change("EXAppExtensionAttributes", "EXExtensionPointIdentifier")

            // Programs announce their background tasks here, and crash when they register one that is missing. Some
            // have the names written into them and some make them up from their bundle ID, so both have to be there.
            if let tasks = info["BGTaskSchedulerPermittedIdentifiers"]?.stringsValue {
                let more = tasks.compactMap { Self.renamed($0, from: old, to: new) }.filter { !tasks.contains($0) }
                info["BGTaskSchedulerPermittedIdentifiers"] = .array((tasks + more).map(PropertyList.string))
            }
            app.parts[index].info = info
        }
    }

    private static func change(
        _ path: ArraySlice<String>, in dictionary: inout [String: PropertyList],
        _ change: (PropertyList) -> PropertyList?
    ) {
        guard let key = path.first, let value = dictionary[key] else { return }
        if path.count == 1 {
            if let new = change(value) { dictionary[key] = new }
        } else if var inner = value.dictionaryValue {
            Self.change(path.dropFirst(), in: &inner, change)
            dictionary[key] = .dictionary(inner)
        }
    }

    /// An app can offer places for extensions, which are named after it as well.
    private func renameExtensionPoints(in folder: URL, from old: String, to new: String) throws {
        let extensions = folder.appending(path: "Extensions")
        let files = (try? FileManager.default.contentsOfDirectory(at: extensions, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.pathExtension == "appexpt" {
            guard let points = PropertyList(contentsOf: file)?.dictionaryValue else { continue }
            let renamed = Dictionary(points.map { (Self.renamed($0, from: old, to: new) ?? $0, $1) }) { first, _ in first }
            guard renamed != points else { continue }
            try PropertyListSerialization.data(
                fromPropertyList: PropertyList.dictionary(renamed).foundationValue, format: .binary, options: 0
            ).write(to: file, options: .atomic)
        }
    }

    // MARK: - Name

    /// The name can also be translated, and a translation wins over what is in Info.plist.
    private func setName(_ name: String, of app: inout AppBundle) throws {
        app.parts[app.parts.count - 1].info["CFBundleDisplayName"] = .string(name)
        let keys = ["CFBundleDisplayName", "CFBundleName"]
        let entries = try FileManager.default.contentsOfDirectory(at: app.folder, includingPropertiesForKeys: nil)
        var files = entries.filter { $0.pathExtension == "lproj" }.map { $0.appending(path: "InfoPlist.strings") }
        files.append(app.folder.appending(path: "InfoPlist.loctable"))

        for file in files {
            guard var table = PropertyList(contentsOf: file)?.dictionaryValue else { continue }
            let before = table
            for key in keys { table[key] = nil }
            // One file for all languages has a table for each of them inside.
            for (language, value) in table {
                guard var inner = value.dictionaryValue else { continue }
                for key in keys { inner[key] = nil }
                table[language] = .dictionary(inner)
            }
            guard table != before else { continue }
            try PropertyListSerialization.data(
                fromPropertyList: PropertyList.dictionary(table).foundationValue, format: .binary, options: 0
            ).write(to: file, options: .atomic)
        }
    }
}
