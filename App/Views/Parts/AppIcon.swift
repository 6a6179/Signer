import SignerLibrary
import SignerRepos
import SwiftUI

/// The icon of an app, in the shape iOS gives them.
struct AppIcon: View {
    /// For the top of a page.
    static let large: CGFloat = 110

    /// On this device or in a repo.
    let url: URL?
    var size: CGFloat = 60

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)
        Picture(url: url, length: size) {
            Rectangle().fill(.fill.tertiary).overlay {
                Image(systemName: "app.dashed").font(.system(size: size * 0.45)).foregroundStyle(.tertiary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(shape)
        .overlay { shape.strokeBorder(.primary.opacity(0.12), lineWidth: 0.5) }
        .accessibilityHidden(true)
    }
}

/// A picture from a file or from the web, loaded no larger than it is shown.
struct Picture<Placeholder: View>: View {
    let url: URL?
    /// The longer side, in points.
    let length: CGFloat
    /// Shows all of it in its own shape. Otherwise it fills the space there is.
    var isWhole = false
    @ViewBuilder var placeholder: Placeholder

    @State private var image: UIImage?
    @Environment(\.displayScale) private var scale

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image).resizable().aspectRatio(contentMode: isWhole ? .fit : .fill).transition(.opacity)
            } else {
                placeholder
            }
        }
        .task(id: url) {
            guard let url else { return image = nil }
            let loaded = await Pictures.picture(at: url, pixels: length * scale)
            withAnimation(.easeOut(duration: 0.2)) { image = loaded }
        }
    }
}

private enum Pictures {
    /// Large enough for any screenshot, and too small to be a problem.
    private nonisolated static let limit = 20 << 20

    private nonisolated static let session: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.httpCookieStorage = nil
        configuration.urlCache = URLCache(memoryCapacity: 0, diskCapacity: 200 << 20)
        configuration.requestCachePolicy = .returnCacheDataElseLoad
        configuration.timeoutIntervalForResource = 60
        return URLSession(configuration: configuration)
    }()

    /// It can be used from any thread, which the SDK does not say in Swift's terms.
    private nonisolated(unsafe) static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = 64 << 20
        return cache
    }()

    @concurrent
    static func picture(at url: URL, pixels: CGFloat) async -> UIImage? {
        let key = "\(url.absoluteString) \(Int(pixels))" as NSString
        if let known = cache.object(forKey: key) { return known }
        guard let data = await contents(of: url),
              let image = await Thumbnailer.shared.thumbnail(of: data, length: pixels)
        else { return nil }
        let picture = UIImage(cgImage: image)
        cache.setObject(picture, forKey: key, cost: image.bytesPerRow * image.height)
        return picture
    }

    private nonisolated static func contents(of url: URL) async -> Data? {
        if url.isFileURL { return try? Data(contentsOf: url) }
        guard let (data, response) = try? await session.load(URLRequest(url: url), upTo: limit),
              response.statusCode == 200
        else { return nil }
        return data
    }
}
