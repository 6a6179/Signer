import Foundation
import Network

/// One line each about the device and its network, for logs people send. Nothing in it says whose device it is.
enum DeviceSummary {
    static var system: String {
        var info = utsname()
        uname(&info)
        let model = withUnsafeBytes(of: &info.machine) { bytes in
            String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
        }
        let version = ProcessInfo.processInfo.operatingSystemVersionString.replacing("Version ", with: "")
        return "\(model), iOS \(version)"
    }

    static func network() async -> String {
        let monitor = NWPathMonitor()
        for await path in monitor {
            guard path.status == .satisfied else { return "no connection" }
            var parts: [String] = []
            if path.usesInterfaceType(.wifi) {
                parts.append("Wi-Fi")
            }
            if path.usesInterfaceType(.cellular) {
                parts.append("cellular")
            }
            if path.usesInterfaceType(.wiredEthernet) {
                parts.append("wired")
            }
            if path.availableInterfaces.contains(where: { $0.name.hasPrefix("utun") }) {
                parts.append("VPN")
            }
            return parts.isEmpty ? "connected" : parts.joined(separator: ", ")
        }
        return "unknown"
    }
}
