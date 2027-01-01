import Foundation

/// Finds the address of a repo or an app in what somebody typed or pasted.
public enum WebAddress {
    /// Takes `example.com/repo.json` as well as the links that sites have for other apps, such as
    /// `altstore://source?url=https://…` and `feather://install/https://…`. Nil when there is no address in it.
    public static func url(from text: String) -> URL? {
        // Links in messages often stand between these.
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "<>\"'“”")))
        // A space can be a part of an address, but not when another address comes after it.
        guard !text.isEmpty, !text.contains(where: \.isNewline), text.firstRange(of: /\s\w+:\/\//) == nil else { return nil }
        if let scheme = text.firstRange(of: "://"), !["http", "https"].contains(text[..<scheme.lowerBound].lowercased()) {
            let named = URLComponents(string: text)?.queryItems?.first { $0.name.lowercased() == "url" }?.value
            let rest = String(text[scheme.upperBound...])
            guard let inner = named ?? rest.firstRange(of: /https?(:|%3A)/.ignoresCase())
                .map({ String(rest[$0.lowerBound...]) })
            else { return nil }
            text = inner.contains("://") ? inner : inner.removingPercentEncoding ?? inner
        }
        if text.firstRange(of: "://") == nil { text = "https://" + text }
        guard let url = secured(text), let host = url.host(), host.contains(".") else { return nil }
        return rawFile(url)
    }

    /// Whether an address looks like the one of an app.
    public static func isApp(_ url: URL) -> Bool { ["ipa", "tipa"].contains(url.pathExtension.lowercased()) }

    /// The address in a text, always with encryption. Nil when it is none of the web.
    static func secured(_ text: String) -> URL? {
        guard let url = read(text), url.host()?.isEmpty == false else { return nil }
        switch url.scheme?.lowercased() {
        case "https": return url
        case "http":
            var parts = URLComponents(url: url, resolvingAgainstBaseURL: true)
            parts?.scheme = "https"
            if parts?.port == 80 { parts?.port = nil }
            return parts?.url
        default: return nil
        }
    }

    /// Like a browser, which only encodes what is not encoded yet. Foundation takes `My%20App [2]` for a name with a
    /// percent sign in it, so nothing after the host may be left for it to encode.
    private static func read(_ text: String) -> URL? {
        if let url = URL(string: text, encodingInvalidCharacters: false) { return url }
        guard let scheme = text.firstRange(of: "://"),
              let path = text[scheme.upperBound...].firstIndex(where: { "/?#".contains($0) })
        else { return URL(string: text) }
        let rest = text[path...].replacing(/%(?![0-9A-Fa-f]{2})/, with: "%25")
            .addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed.union(CharacterSet(charactersIn: "#%")))
        return URL(string: text[..<path] + (rest ?? ""))
    }

    /// The page GitHub shows for a file, turned into the address of the file itself.
    private static func rawFile(_ url: URL) -> URL {
        let parts = url.pathComponents
        guard url.host()?.lowercased() == "github.com", parts.count > 5, parts[3] == "blob" else { return url }
        return URL(string: "https://raw.githubusercontent.com")?
            .appending(path: (parts[1 ... 2] + parts[4...]).joined(separator: "/")) ?? url
    }
}
