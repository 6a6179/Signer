import UniformTypeIdentifiers

extension UTType {
    static let ipa = UTType(importedAs: "com.apple.itunes.ipa", conformingTo: .archive)
    static let deb = UTType(importedAs: "org.debian.deb-archive", conformingTo: .archive)
}
