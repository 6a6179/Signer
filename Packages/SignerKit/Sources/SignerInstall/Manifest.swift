import Foundation

/// Fetches the manifest before iOS does. iOS says nothing useful when a manifest is missing or wrong (often nothing at
/// all), so this is where a dead or misbehaving service gets noticed.
public enum Manifest {
    public enum Problem: Error, Equatable {
        case unreachable(URLError.Code)
        case refused(status: Int)
        /// It answered with something that is not a manifest, or a manifest for something else.
        case wrongContents(String)
    }

    public static func check(_ link: InstallLink, session: URLSession? = nil) async throws(Problem) {
        let session = session ?? URLSession(configuration: .ephemeral)
        var request = URLRequest(url: link.manifestURL, cachePolicy: .reloadIgnoringLocalCacheData)
        request.timeoutInterval = 15

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw .unreachable((error as? URLError)?.code ?? .unknown)
        }
        if let status = (response as? HTTPURLResponse)?.statusCode, status != 200 {
            throw .refused(status: status)
        }
        try validate(data, for: link)
    }

    static func validate(_ data: Data, for link: InstallLink) throws(Problem) {
        guard let root = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let items = root["items"] as? [[String: Any]], items.count == 1, let item = items.first
        else { throw .wrongContents("not a manifest with one app in it") }

        let assets = item["assets"] as? [[String: Any]] ?? []
        let packages = assets.filter { $0["kind"] as? String == "software-package" }
        guard packages.count == 1, packages.first?["url"] as? String == link.ipaURL.absoluteString else {
            throw .wrongContents("it points at a different file")
        }

        let metadata = item["metadata"] as? [String: Any] ?? [:]
        guard metadata["bundle-identifier"] as? String == link.item.bundleID else {
            throw .wrongContents("it names a different bundle ID")
        }
        guard metadata["bundle-version"] as? String == link.item.version else {
            throw .wrongContents("it names a different version")
        }
        guard metadata["title"] as? String == link.item.name else {
            throw .wrongContents("it names a different app")
        }
    }
}
