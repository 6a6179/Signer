// swift-tools-version: 6.2
import PackageDescription

let strict: [SwiftSetting] = [
    .defaultIsolation(nil),
    .enableUpcomingFeature("ExistentialAny"),
    .enableUpcomingFeature("MemberImportVisibility"),
]

let package = Package(
    name: "SignerKit",
    platforms: [.iOS(.v26), .macOS(.v26)],
    products: [
        .library(name: "SignerArchive", targets: ["SignerArchive"]),
        .library(name: "SignerCore", targets: ["SignerCore"]),
        .library(name: "SignerInstall", targets: ["SignerInstall"]),
        .library(name: "SignerLibrary", targets: ["SignerLibrary"]),
        .library(name: "SignerMachO", targets: ["SignerMachO"]),
        .library(name: "SignerPipeline", targets: ["SignerPipeline"]),
        .library(name: "SignerRepos", targets: ["SignerRepos"]),
        .library(name: "SignerTweaks", targets: ["SignerTweaks"]),
        .executable(name: "signerctl", targets: ["signerctl"]),
    ],
    dependencies: [
        // 0.9.21 is the first release that stops an archive from escaping its folder through chained symlinks.
        .package(url: "https://github.com/weichsel/ZIPFoundation", exact: "0.9.21"),
    ],
    targets: [
        .target(name: "SignerStrings", swiftSettings: strict),
        .target(name: "SignerArchive", dependencies: ["SignerStrings", "ZIPFoundation"], swiftSettings: strict),
        .target(name: "SignerMachO", swiftSettings: strict),
        .target(name: "SignerCore", dependencies: ["SignerMachO", "SignerStrings"], swiftSettings: strict),
        .target(
            name: "SignerPipeline",
            dependencies: ["SignerArchive", "SignerCore", "SignerMachO", "SignerStrings", "SignerTweaks"],
            swiftSettings: strict
        ),
        .target(
            name: "CDecompress", exclude: ["zstd"], linkerSettings: [.linkedLibrary("z"), .linkedLibrary("bz2")]
        ),
        .target(
            name: "SignerTweaks", dependencies: ["CDecompress", "SignerCore", "SignerMachO", "SignerStrings"],
            swiftSettings: strict
        ),
        .target(name: "CSystemApps"),
        .target(name: "SignerInstall", dependencies: ["CSystemApps"], swiftSettings: strict),
        .target(name: "SignerRepos", dependencies: ["SignerStrings"], swiftSettings: strict),
        .target(
            name: "SignerLibrary", dependencies: ["SignerCore", "SignerPipeline", "SignerRepos", "SignerTweaks"],
            swiftSettings: strict
        ),
        // The same engine on a Mac, for trying it on real apps.
        .executableTarget(
            name: "signerctl", dependencies: ["SignerCore", "SignerPipeline", "SignerRepos", "SignerTweaks"],
            swiftSettings: strict
        ),
        .testTarget(
            name: "SignerArchiveTests",
            dependencies: ["SignerArchive", "ZIPFoundation"],
            swiftSettings: strict,
        ),
        .target(
            name: "SignerTestSupport", dependencies: ["SignerCore", "SignerMachO"], path: "Tests/SignerTestSupport",
            swiftSettings: strict
        ),
        .testTarget(
            name: "SignerCoreTests", dependencies: ["SignerCore", "SignerMachO", "SignerTestSupport"],
            swiftSettings: strict
        ),
        .testTarget(
            name: "SignerPipelineTests",
            dependencies: [
                "SignerPipeline", "SignerArchive", "SignerCore", "SignerMachO", "SignerTestSupport", "SignerTweaks",
            ],
            swiftSettings: strict
        ),
        .testTarget(
            name: "SignerLibraryTests",
            dependencies: [
                "SignerLibrary", "SignerArchive", "SignerCore", "SignerPipeline", "SignerRepos", "SignerTestSupport",
                "SignerTweaks",
            ],
            swiftSettings: strict
        ),
        .testTarget(
            name: "SignerTweaksTests",
            dependencies: [
                "SignerTweaks",
                "SignerArchive",
                "SignerCore",
                "SignerMachO",
                "SignerPipeline",
                "SignerTestSupport"
            ],
            swiftSettings: strict
        ),
        .testTarget(
            name: "SignerReposTests", dependencies: ["SignerRepos", "SignerInstall", "SignerTestSupport"],
            swiftSettings: strict
        ),
        .testTarget(name: "SignerInstallTests", dependencies: ["SignerInstall"], swiftSettings: strict),
    ],
    swiftLanguageModes: [.v6],
)
