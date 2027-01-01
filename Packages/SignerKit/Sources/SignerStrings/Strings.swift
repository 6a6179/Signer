/// For texts that somebody else wrote. What Swift takes for one character can be made of any number of them.
///
/// A slash next to certain marks melts into another character, so `split`, `contains` and `hasPrefix` go right past it.
/// The system only looks at bytes and still finds a slash there. Whoever makes an IPA or a package can hide a way out of a
/// folder like that. So everything that takes the path of somebody else apart does it with these.
package extension String {
    /// The names between the slashes. One is empty when nothing is between two slashes, or before the first.
    var pathParts: [String] {
        utf8.split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: false).map { String(Substring($0)) }
    }

    var isAbsolutePath: Bool { utf8.first == UInt8(ascii: "/") }

    /// Whether something in a folder can be called that, and it is not a way to somewhere else.
    var isFileName: Bool {
        !isEmpty && self != "." && self != ".." && utf8.allSatisfy { $0 != 0 && $0 != UInt8(ascii: "/") }
    }

    /// The rest of a path that starts with this folder. Nil when it does not. An empty folder is where all paths start.
    func path(in folder: String) -> String? {
        if folder.isEmpty { return self }
        let start = folder + "/"
        return utf8.starts(with: start.utf8) ? String(Substring(utf8.dropFirst(start.utf8.count))) : nil
    }

    /// No more than the start of a text. A letter with a million accents counts as what it is.
    func cut(to length: Int) -> String { String(String.UnicodeScalarView(unicodeScalars.prefix(length))) }
}
