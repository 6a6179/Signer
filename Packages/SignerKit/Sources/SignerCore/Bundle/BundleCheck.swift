import Foundation
import SignerMachO

/// Goes over a signed app once more, starting from nothing but the files. Installing an app that fails this only ends
/// in a message from iOS that does not say why.
public enum BundleCheck {
    /// Everything that is wrong, in words, with where it is. Empty when the app is ready. `signer` is the one that the
    /// entitlements were planned with.
    public static func problems(
        in folder: URL, profile: ProvisioningProfile, signer: InstalledCopy? = nil
    ) async throws -> [String] {
        let app = try AppBundle(folder: folder)
        var problems: [String] = []
        var teams: Set<String?> = []

        func note(_ found: [String], in path: String) {
            problems += found.map { "\(path.isEmpty ? app.main.executable : path): \($0)" }
        }
        func check(_ file: URL, _ path: String, info: Data? = nil, seal: Data? = nil) throws -> CodeSignature? {
            let program = try MachOFile(contentsOf: file)
            for slice in program.slices {
                note(CodeSignature.problems(of: slice, infoPlist: info, resources: seal), in: path)
                if let signature = try? CodeSignature(of: slice) { teams.formUnion(signature.directories.map(\.teamID)) }
            }
            return program.slices.lazy.compactMap { try? CodeSignature(of: $0) }.first
        }

        let items = try FileTree.items(in: folder)
        let hashes = try await FileHasher.hashes(
            of: items.filter { $0.kind == .file }.map { ($0.path, folder.appending(path: $0.path), $0.size) },
            finished: { _ in }
        )
        let names = Dictionary(uniqueKeysWithValues: app.parts.filter(\.isProgram).map { ($0.path, $0.bundleID) })
        let programs = Set(names.keys)
        if Set(names.values).count < names.count { problems.append("two programs have the same bundle ID") }
        for part in app.parts {
            try Task.checkCancellation()
            for name in part.looseCode { _ = try check(part.folder.appending(path: name), part.inApp(name)) }

            let prefix = part.path.isEmpty ? "" : part.path + "/"
            let seal = try? Data(contentsOf: part.folder.appending(path: ResourceSeal.path))
            let expected = try ResourceSeal.make(
                items: FileTree.items(in: part.folder), executable: part.executable, hashes: { hashes[prefix + $0] },
                target: { try FileManager.default.destinationOfSymbolicLink(atPath: part.folder.appending(path: $0).path) }
            )
            if seal != expected { note(["its files are not the ones that were signed"], in: part.path) }

            let signature = try check(
                part.executableFile, part.inApp(part.executable), info: Data(contentsOf: part.infoFile), seal: seal
            )
            guard part.isProgram else { continue }
            if (try? Data(contentsOf: part.folder.appending(path: "embedded.mobileprovision"))) != profile.file {
                note(["its profile is missing"], in: part.path)
            }
            let replaced = part.path.isEmpty && signer?.isReplaced(by: part.bundleID, with: profile) == true ? signer : nil
            let identifier = replaced?.identifier ?? "\(profile.identifierPrefix).\(part.bundleID)"
            note(excess(in: signature?.entitlements ?? [:], of: part, named: identifier, profile), in: part.path)
            let host = names[AppBundle.host(of: part.path, among: programs)] ?? ""
            if !part.path.isEmpty, !part.bundleID.hasPrefix(host + ".") {
                note(["its bundle ID does not start with the one of the app it is in"], in: part.path)
            }
        }
        if teams.count > 1 { problems.append("not everything is signed by the same team") }
        return problems
    }

    /// iOS refuses an app that asks for more than its profile gives.
    private static func excess(
        in entitlements: [String: PropertyList], of part: AppBundle.Part, named identifier: String,
        _ profile: ProvisioningProfile
    ) -> [String] {
        var problems: [String] = []
        if entitlements[EntitlementPlan.Key.identifier]?.stringValue != identifier {
            problems.append("its entitlements are for another app")
        }
        if !profile.covers(part.bundleID) { problems.append("the profile does not cover \(part.bundleID)") }
        for (key, value) in entitlements where key != EntitlementPlan.Key.identifier {
            if !isWithin(profile.entitlements[key], value) { problems.append("the profile does not allow \(key)") }
        }
        return problems
    }

    private static func isWithin(_ limit: PropertyList?, _ value: PropertyList) -> Bool {
        guard let limit else { return false }
        if limit == value || limit == .string("*") { return true }
        switch (limit, value) {
        case let (.string(pattern), .string(text)):
            return EntitlementPlan.matches(text, pattern)
        case let (.array(patterns), .array(items)):
            return items.allSatisfy { item in patterns.contains { isWithin($0, item) } }
        case let (.array(patterns), _):
            return patterns.contains { isWithin($0, value) }
        default:
            return false
        }
    }
}
