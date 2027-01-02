import Foundation

/// Names for what apps can be allowed to do. iOS only has technical ones.
enum Abilities {
    private static let names = [
        "aps-environment": "Push notifications",
        "com.apple.security.application-groups": "Sharing data with its extensions",
        "com.apple.developer.applesignin": "Sign in with Apple",
        "com.apple.developer.associated-domains": "Opening links from websites",
        "com.apple.developer.authentication-services.autofill-credential-provider": "Filling in passwords",
        "com.apple.developer.carplay-audio": "CarPlay",
        "com.apple.developer.carplay-communication": "CarPlay",
        "com.apple.developer.carplay-maps": "CarPlay",
        "com.apple.developer.carplay-messaging": "CarPlay",
        "com.apple.developer.carplay-video": "CarPlay",
        "com.apple.developer.declared-age-range": "Knowing your age range",
        "com.apple.developer.default-data-protection": "Extra protection for its files",
        "com.apple.developer.device-information.user-assigned-device-name": "Seeing the name of your device",
        "com.apple.developer.family-controls": "Screen Time",
        "com.apple.developer.game-center": "Game Center",
        "com.apple.developer.group-session": "SharePlay",
        "com.apple.developer.healthkit": "Health",
        "com.apple.developer.homekit": "Home",
        "com.apple.developer.in-app-payments": "Apple Pay",
        "com.apple.developer.kernel.extended-virtual-addressing": "Using more memory",
        "com.apple.developer.kernel.increased-memory-limit": "Using more memory",
        "com.apple.developer.networking.multicast": "Finding devices in your network",
        "com.apple.developer.networking.networkextension": "VPN and network filters",
        "com.apple.developer.networking.vpn.api": "VPN and network filters",
        "com.apple.developer.networking.wifi-info": "Seeing the name of your Wi-Fi",
        "com.apple.developer.nfc.readersession.formats": "NFC",
        "com.apple.developer.pass-type-identifiers": "Wallet",
        "com.apple.developer.siri": "Siri",
        "com.apple.developer.storekit.external-purchase": "Buying outside of the App Store",
        "com.apple.developer.usernotifications.communication": "Notifications with pictures of people",
        "com.apple.developer.usernotifications.critical-alerts": "Critical alerts",
        "com.apple.developer.usernotifications.filtering": "Hiding notifications",
        "com.apple.developer.usernotifications.time-sensitive": "Time Sensitive notifications",
        "com.apple.developer.weatherkit": "Weather",
        "com.apple.external-accessory.wireless-configuration": "Setting up accessories",
        "get-task-allow": "Debugging",
        "inter-app-audio": "Audio between apps",
        "keychain-access-groups": "Sharing passwords between its parts",
    ]

    private static let families = [
        ("com.apple.developer.icloud", "iCloud"), ("com.apple.developer.ubiquity", "iCloud"),
        ("com.apple.developer.healthkit", "Health"), ("com.apple.developer.carplay", "CarPlay"),
        ("com.apple.developer.associated-", "Opening links from websites"),
    ]

    /// Every app has these, or they say nothing about what it can do.
    private static let unremarkable: Set = [
        "application-identifier", "com.apple.developer.team-identifier", "beta-reports-active",
    ]

    /// Several technical names can mean the same to a person, so every name comes only once.
    static func names(for keys: some Sequence<String>) -> [String] {
        Set(keys.filter { !unremarkable.contains($0) }.map(name))
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// For the page of an app. Nearly every one of them has these, and nobody has to think about that.
    static func permissions(for keys: some Sequence<String>) -> [String] {
        names(for: keys.filter { $0 != "keychain-access-groups" && $0 != "get-task-allow" })
    }

    private static func name(for key: String) -> String {
        if let name = names[key] ?? families.first(where: { key.hasPrefix($0.0) })?.1 { return name }
        // Better the technical name than none.
        return key.replacing("com.apple.developer.", with: "").replacing("com.apple.", with: "")
    }

    /// The keys an app has to explain itself for, by what they ask for.
    private static let access = [
        "NSAppleMusicUsageDescription": "Music and media", "NSBluetoothAlwaysUsageDescription": "Bluetooth",
        "NSBluetoothPeripheralUsageDescription": "Bluetooth", "NSCalendarsUsageDescription": "Calendars",
        "NSCalendarsFullAccessUsageDescription": "Calendars", "NSCameraUsageDescription": "Camera",
        "NSContactsUsageDescription": "Contacts", "NSFaceIDUsageDescription": "Face ID",
        "NSHealthShareUsageDescription": "Health", "NSHealthUpdateUsageDescription": "Health",
        "NSHomeKitUsageDescription": "Home", "NSLocalNetworkUsageDescription": "Local network",
        "NSLocationAlwaysAndWhenInUseUsageDescription": "Location, also in the background",
        "NSLocationAlwaysUsageDescription": "Location, also in the background",
        "NSLocationWhenInUseUsageDescription": "Location", "NSMicrophoneUsageDescription": "Microphone",
        "NSMotionUsageDescription": "Motion and fitness", "NSPhotoLibraryAddUsageDescription": "Adding to Photos",
        "NSPhotoLibraryUsageDescription": "Photos", "NSRemindersUsageDescription": "Reminders",
        "NSRemindersFullAccessUsageDescription": "Reminders", "NSSiriUsageDescription": "Siri",
        "NSSpeechRecognitionUsageDescription": "Speech recognition", "NSUserTrackingUsageDescription": "Tracking",
    ]

    static func accessName(for key: String) -> String {
        access[key] ?? key.replacing("UsageDescription", with: "").replacing(/^NS/, with: "")
    }
}
