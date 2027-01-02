import Foundation

/// What Signer or a part of it may be used for, out of the files that come with the source code.
struct Licence: Identifiable {
    let name: String
    /// Short, such as "MIT".
    let kind: String
    let text: String

    var id: String { name }

    static let all: [Licence] = {
        let own = Licence(name: "Signer", kind: "GPL-3.0", text: joined(contents(of: "LICENSE")))
        return [own] + parts(of: contents(of: "THIRD_PARTY_NOTICES.md"))
    }()

    private static func contents(of name: String) -> String {
        Bundle.main.url(forResource: name, withExtension: nil).flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
    }

    /// A table says which licence each part has, and then every part has a heading with its licence below.
    static func parts(of notices: String) -> [Licence] {
        let chapters = notices.components(separatedBy: "\n## ")
        let table = chapters[0].split(separator: "\n").filter { $0.hasPrefix("|") }.map { line in
            line.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
        }
        return chapters.dropFirst().map { chapter in
            let (name, rest) = halves(of: chapter, at: "\n")
            let text = rest.split(separator: "\n", omittingEmptySubsequences: false)
                .filter { !$0.hasPrefix("```") }.joined(separator: "\n").replacing("`", with: "")
            let kind = table.first { $0.count > 2 && $0[0] == name }?[2] ?? ""
            return Licence(name: name, kind: kind, text: joined(text))
        }
    }

    private static func halves(of text: String, at mark: String) -> (String, String) {
        guard let range = text.range(of: mark) else { return (text, "") }
        return (String(text[..<range.lowerBound]), String(text[range.upperBound...]))
    }

    /// Licences are broken into lines that are too long for a phone, which breaks each of them once more. Takes those
    /// breaks out, and leaves the ones between paragraphs, items of a list and titles.
    static func joined(_ text: String) -> String {
        var result = "", last = ""
        for line in text.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n") {
            let words = line.trimmingCharacters(in: .whitespaces)
            let goesOn = !last.isEmpty && goesOn(after: last, with: line)
            // Titles are in the middle of a page that is much wider than this one.
            let isTitle = line.prefix { $0 == " " }.count > 8
            result += goesOn ? " " + words : (result.isEmpty ? "" : "\n") + (isTitle ? words : line)
            last = words.isEmpty ? "" : line
        }
        return result
    }

    private static func goesOn(after last: String, with line: String) -> Bool {
        let words = line.drop { $0 == " " }
        guard let first = words.first, !words.hasPrefix("Copyright"),
              !last.drop(while: { $0 == " " }).hasPrefix("Copyright"),
              words.prefixMatch(of: /([-*]|[a-z0-9]{1,2}[.)])\s/) == nil else { return false }
        if first.isLowercase { return true }
        // A short line ends on purpose. So does a sentence in a part that is moved in, where each may stand for itself.
        let margin = line.count - words.count
        return last.count >= 55 && (margin == 0 || margin == last.prefix { $0 == " " }.count && last.last != ".")
    }
}
