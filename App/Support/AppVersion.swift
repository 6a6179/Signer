import Foundation

/// Which version of Signer this is.
nonisolated struct AppVersion {
    /// What it is called before anybody signs it, which can change that.
    static let bundleID = "cat.string.signer"
    static let sourceCode = URL(string: "https://github.com/6a6179/Signer")!
    /// A repo with the newest version in it, which every release brings along.
    static let releases = sourceCode.appending(path: "releases/latest/download/repo.json")
    /// The same for people.
    static let releasePage = sourceCode.appending(path: "releases/latest")

    let number: String
    let build: String
    let commit: String

    var text: String { "\(number) (\(build))" }

    static let current: AppVersion = {
        let info = Bundle.main.infoDictionary ?? [:]
        func text(_ key: String) -> String { info[key] as? String ?? "?" }
        return AppVersion(
            number: text("CFBundleShortVersionString"), build: text("CFBundleVersion"), commit: text("SignerGitSHA")
        )
    }()
}
