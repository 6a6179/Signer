import Foundation
import SignerStrings

/// Repos rarely stick to the format, so whatever can be missing may be. An app that makes no sense is left out and does
/// not take the others with it.
enum RepoReader {
    /// The screens go through all of them again and again. Nobody wants one that is older than that.
    private static let mostVersions = 500

    static func repo(from data: Data, at address: URL) throws(RepoProblem) -> Repo {
        // The example in AltStore's own manual has commas where JSON does not allow them, so many repos do too.
        let json = (try? JSONSerialization.jsonObject(with: data))
            ?? (try? JSONSerialization.jsonObject(with: data, options: .json5Allowed))
        guard let root = Entry(json), let list = root.values["apps"] as? [Any] else {
            throw data.isWebPage ? .webPage : .notARepo
        }

        var apps: [Repo.App] = []
        var places: [String: Int] = [:]
        var merged: Set<Int> = []
        var skipped = 0
        for item in list {
            guard let app = Entry(item).flatMap(app) else {
                skipped += 1
                continue
            }
            // Some repos have no lists of versions and name the app again for each one.
            if let place = places[app.id] {
                apps[place].versions += app.versions
                merged.insert(place)
            } else {
                places[app.id] = apps.count
                apps.append(app)
            }
        }
        for place in merged { apps[place].versions = Array(inOrder(apps[place].versions).prefix(mostVersions)) }

        return Repo(
            name: root.text("name") ?? address.host() ?? "Repo", subtitle: root.text("subtitle"),
            about: root.text("description", limit: 5000), iconURL: root.url("iconURL"), website: root.url("website"),
            featured: root.texts("featuredApps"), apps: apps, skipped: skipped
        )
    }

    private static func app(_ entry: Entry) -> Repo.App? {
        guard let bundleID = entry.text("bundleIdentifier", "bundleID") else { return nil }
        let isBeta = entry.flag("beta")
        var versions = entry.entries("versions").compactMap { version($0, isBeta: isBeta) }
        // From before there were lists of versions, the one there is stands in the app itself.
        if versions.isEmpty, let only = version(entry, isBeta: isBeta) { versions = [only] }
        guard !versions.isEmpty else { return nil }
        versions = Array(versions.prefix(mostVersions))
        for index in versions.indices { versions[index].id = index }

        let screenshots = entry.values["screenshots"]
        let byDevice = Entry(screenshots)
        var phone = pictures(byDevice?.values["iphone"] ?? screenshots)
        if phone.isEmpty { phone = pictures(entry.values["screenshotURLs"]) }

        let permissions = Entry(entry.values["appPermissions"])
        return Repo.App(
            bundleID: bundleID, name: entry.text("name") ?? bundleID, developer: entry.line("developerName"),
            subtitle: entry.line("subtitle"), about: entry.text("localizedDescription", limit: 20000),
            iconURL: entry.url("iconURL"), category: entry.text("category"), isBeta: isBeta,
            needsPatreon: Entry(entry.values["patreon"]).map { !$0.values.isEmpty } ?? false,
            screenshots: phone, iPadScreenshots: pictures(byDevice?.values["ipad"]), versions: versions,
            entitlements: permissions?.texts("entitlements") ?? [], privacy: privacy(permissions?.values["privacy"])
        )
    }

    private static func version(_ entry: Entry, isBeta: Bool) -> Repo.Version? {
        guard let url = entry.url("downloadURL"),
              let version = entry.text("version", "absoluteVersion", "marketingVersion", "buildVersion")
        else { return nil }
        if let platform = entry.text("platform")?.lowercased(), !["ios", "ipados", "iphoneos"].contains(platform) {
            return nil
        }
        let build = entry.text("buildVersion")
        return Repo.Version(
            id: 0, version: version, build: build, title: entry.text("marketingVersion") ?? version,
            date: entry.text("date", "versionDate").flatMap(date),
            notes: entry.text("versionDescription", limit: 20000)
                ?? (entry.values["bundleIdentifier"] == nil ? entry.text("localizedDescription", limit: 20000) : nil),
            url: url, size: entry.number("size").flatMap { $0 > 0 ? $0 : nil },
            minimumOS: entry.systemVersion("minOSVersion"), maximumOS: entry.systemVersion("maxOSVersion"),
            isBeta: isBeta || entry.flag("isBeta"), sha256: entry.text("sha256").flatMap(checksum)
        )
    }

    /// By date, as far as there are any. Otherwise they stay as they were.
    private static func inOrder(_ versions: [Repo.Version]) -> [Repo.Version] {
        var sorted = versions.enumerated().sorted { first, second in
            let dates = (first.element.date ?? .distantPast, second.element.date ?? .distantPast)
            return dates.0 == dates.1 ? first.offset < second.offset : dates.0 > dates.1
        }.map(\.element)
        for index in sorted.indices { sorted[index].id = index }
        return sorted
    }

    private static func pictures(_ value: Any?) -> [Repo.Screenshot] {
        (value as? [Any] ?? []).prefix(30).compactMap { item in
            if let entry = Entry(item) {
                return entry.url("imageURL").map {
                    Repo.Screenshot(url: $0, width: entry.length("width"), height: entry.length("height"))
                }
            }
            return Entry(["url": item])?.url("url").map { Repo.Screenshot(url: $0) }
        }
    }

    /// There are about forty things an app has to ask for, so a longer list is nonsense that nobody has to look at.
    private static func privacy(_ value: Any?) -> [String: String] {
        if let entry = Entry(value) {
            return entry.values.keys.sorted().prefix(100).reduce(into: [:]) {
                $0[$1.cut(to: 300)] = entry.text($1, limit: 1000)
            }
        }
        return (value as? [Any] ?? []).prefix(100).compactMap(Entry.init).reduce(into: [:]) { result, item in
            guard let name = item.text("name") else { return }
            let key = name.hasPrefix("NS") ? name : "NS\(name)UsageDescription"
            result[key] = item.text("usageDescription", limit: 1000)
        }
    }

    /// Takes everything that is in use: a day alone, months without a leading zero, any number of digits after the
    /// seconds, and times with and without a zone. Written by hand because large repos have thousands of these, and
    /// everything ready-made is either too strict or a hundred times slower.
    static func date(_ text: String) -> Date? {
        let halves = text.split(maxSplits: 1) { $0 == "T" || $0 == " " }
        guard let day = halves.first?.split(separator: "-").map({ Int($0) ?? -1 }), day.count == 3,
              1970 ... 9999 ~= day[0], 1 ... 12 ~= day[1], 1 ... 31 ~= day[2]
        else { return nil }

        // Days since 1970, counting years from March so that the odd day of leap years comes last.
        let year = day[1] > 2 ? day[0] : day[0] - 1
        let dayOfYear = (153 * (day[1] + (day[1] > 2 ? -3 : 9)) + 2) / 5 + day[2] - 1
        var seconds = (year * 365 + year / 4 - year / 100 + year / 400 + dayOfYear - 719_468) * 86400

        if halves.count == 2 {
            var time = halves[1]
            if let sign = time.lastIndex(where: { $0 == "+" || $0 == "-" }) {
                let digits = time[sign...].filter(\.isNumber)
                guard digits.count == 4 || digits.count == 2, let hours = Int(digits.prefix(2)) else { return nil }
                let offset = hours * 3600 + (Int(digits.dropFirst(2)) ?? 0) * 60
                seconds += time[sign] == "-" ? offset : -offset
                time = time[..<sign]
            }
            let parts = time.split { ":.,Z ".contains($0) }.prefix(3).map { Int($0) ?? -1 }
            guard parts.count >= 2, 0 ... 23 ~= parts[0], parts.allSatisfy({ 0 ... 60 ~= $0 }) else { return nil }
            seconds += zip(parts, [3600, 60, 1]).reduce(0) { $0 + $1.0 * $1.1 }
        }
        return Date(timeIntervalSince1970: TimeInterval(seconds))
    }

    private static func checksum(_ text: String) -> String? {
        let digits = text.lowercased().split(separator: ":").last.map(String.init) ?? ""
        return digits.count == 64 && digits.allSatisfy(\.isHexDigit) ? digits : nil
    }
}

extension Data {
    /// Whether it starts like one, after the marks and spaces that can come first.
    var isWebPage: Bool {
        prefix(300).first { ![0xEF, 0xBB, 0xBF, 0x20, 0x09, 0x0A, 0x0D].contains($0) } == UInt8(ascii: "<")
    }
}

/// A JSON object of which nothing is certain.
private struct Entry {
    let values: [String: Any]

    init?(_ value: Any?) {
        guard let values = value as? [String: Any] else { return nil }
        self.values = values
    }

    /// The first of these that says anything. Numbers count as text, because versions often are written as such.
    func text(_ keys: String..., limit: Int = 300) -> String? {
        for key in keys {
            let text: String? = switch values[key] {
            case let text as String: text
            case let number as NSNumber where CFGetTypeID(number) != CFBooleanGetTypeID(): number.stringValue
            default: nil
            }
            guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { continue }
            return text.cut(to: limit)
        }
        return nil
    }

    /// A text that has to do with one line on the screen, whatever is in it.
    func line(_ key: String) -> String? {
        text(key)?.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// A list of texts, or of objects with a name.
    func texts(_ key: String) -> [String] {
        (values[key] as? [Any] ?? []).prefix(500).compactMap { item in
            Entry(item)?.text("name") ?? Entry(["text": item])?.text("text")
        }
    }

    func entries(_ key: String) -> [Entry] { (values[key] as? [Any] ?? []).compactMap(Entry.init) }

    func flag(_ key: String) -> Bool { values[key] as? Bool ?? false }

    func number(_ key: String) -> Int64? {
        switch values[key] {
        case let number as NSNumber: Int64(exactly: number.doubleValue.rounded())
        case let text as String: Int64(text)
        default: nil
        }
    }

    func length(_ key: String) -> Double? {
        number(key).flatMap { 1 ... 20000 ~= $0 ? Double($0) : nil }
    }

    /// Nothing is ever loaded without encryption. Most servers that are named without it have it all the same.
    func url(_ key: String) -> URL? {
        text(key, limit: 4000).flatMap(WebAddress.secured)
    }

    func systemVersion(_ key: String) -> String? {
        text(key).flatMap { text in
            let parts = text.split(separator: ".", omittingEmptySubsequences: false)
            return 1 ... 3 ~= parts.count && parts.allSatisfy { 0 ... 999 ~= Int($0) ?? -1 } ? text : nil
        }
    }
}
