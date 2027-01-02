import Foundation
import SignerArchive
import SignerCore
import SignerInstall
import SignerLibrary
import SignerMachO
import SignerPipeline
import SignerRepos
import SignerTweaks

/// A problem in words: what went wrong, and what to do about it.
nonisolated struct Failure: Error, Equatable {
    var title: String
    var details: String?
    /// The same would happen again with what was chosen in the sheet for signing.
    var needsOtherChoices = false

    init(_ title: String, _ details: String? = nil) {
        self.title = title
        self.details = details
    }

    private static func choices(_ title: String, _ details: String? = nil) -> Failure {
        var failure = Failure(title, details)
        failure.needsOtherChoices = true
        return failure
    }

    /// All of it, for the line below a field.
    var sentences: String { [title + ".", details].compactMap(\.self).joined(separator: " ") }

    static let noCertificate = choices("No certificate", "Choose one to sign with.")
    static let keyIsGone = choices(
        "The certificate's key is gone",
        "Add the certificate again, or use another one."
    )

    static let stopped = Failure(
        "Stopped", "Keep Signer open and try again."
    )
    static let notSigned = Failure(
        "Not signed yet", "This is a new version. Sign it again."
    )
    /// The one that a detour through Safari can help with.
    static let linkRefused = Failure("iOS didn't open the install link", "Use Safari.")

    static func unknownFile(_ name: String) -> Failure {
        Failure(
            "Signer can't use this file",
            "“\(name)” isn't an app, a tweak or a certificate."
        )
    }

    static func notATweak(_ name: String) -> Failure {
        Failure("This isn't a tweak", "“\(name)” isn't a .dylib, .deb or framework.")
    }

    private static let signerIsWrong = "This is a bug in Signer. Please report it with the log."

    init(_ error: any Error) {
        self = switch error {
        case let failure as Failure: failure
        case let problem as IPAArchive.Problem: Failure(problem)
        case let problem as AppBundle.Problem: Failure(problem)
        case let problem as SigningJob.Problem: Failure(problem)
        case let problem as SigningIdentity.Problem: Failure(problem)
        case let problem as RepoProblem: Failure(problem)
        case let problem as Downloader.Problem: Failure(problem)
        case let problem as Installer.Problem: Failure(problem)
        case let problem as Tweak.Problem: Failure(problem)
        case TweakInjector.Problem.onlyTakesItsOwnCode:
            Self.choices("This app can't take tweaks", "It only loads code built for arm64e.")
        case let TweakInjector.Problem.cannotLoad(name):
            Self.choices("“\(name)” can't be loaded", "Turn it off or remove it.")
        case MachOProblem.noRoom:
            Self.choices("There's no room left in this app", "Remove the tweaks and turn off Launch Fixes.")
        case let problem as MachOProblem:
            Failure("This app can't be signed", "A program in it can't be read, because \(Self.text(problem)).")
        case AppChanges.Problem.invalidBundleID:
            Self.choices("That bundle ID can't be used", "Use letters, digits, hyphens and dots, like com.example.app.")
        case CodeSigner.Problem.encrypted: Self.encrypted
        case let problem as KeychainKeys.Problem:
            Failure(
                "The keychain didn't answer",
                problem.status == errSecInteractionNotAllowed
                    ? "Unlock the device and try again."
                    : "Try again or restart the device. (\(problem.status))"
            )
        case CocoaError.fileWriteOutOfSpace, POSIXError.ENOSPC: Self.full
        default: Failure("Something went wrong", error.localizedDescription)
        }
    }

    // MARK: - Files

    private static let encrypted = Failure(
        "This app is locked by the App Store",
        "Signer needs a decrypted copy."
    )
    private static let full = Failure("Not enough space", "Free up some space and try again.")
    private static let unsafe = Failure(
        "This file isn't safe to open", "No real app is built like this."
    )

    private init(_ problem: IPAArchive.Problem) {
        self = switch problem {
        case .noApp: Failure("There's no app in this file")
        case let .notEnoughSpace(needed, free):
            Failure("Not enough space", "Needs \(Self.size(needed)). \(Self.size(free)) is free.")
        case .unsafePath, .duplicate, .tooManyFiles: Self.unsafe
        default: Failure("This file is damaged", "Download it again, or get it from somewhere else.")
        }
    }

    private init(_ problem: AppBundle.Problem) {
        self = switch problem {
        case .encrypted: Self.encrypted
        case .noInfo, .noExecutable: Failure("This app is incomplete")
        case .tooMuch: Self.unsafe
        case let .badExecutable(path, reason):
            Failure(
                "This app is damaged", "\(path.isEmpty ? "Its program" : path) can't be read, because \(Self.text(reason))."
            )
        }
    }

    /// Half a sentence, as most of these have one with them already.
    private static func text(_ problem: MachOProblem) -> String {
        switch problem {
        case .notMachO: "it isn't a program"
        case .truncated: "a part of it is missing"
        case let .damaged(reason), let .unsupported(reason): reason
        case .noRoom: "it has no space for changes"
        }
    }

    private static func size(_ bytes: some BinaryInteger) -> String { Int64(bytes).formatted(.byteCount(style: .file)) }

    // MARK: - Signing

    private init(_ problem: SigningJob.Problem) {
        self = switch problem {
        case let .profileDoesNotCover(bundleID, pattern):
            Self.choices(
                "The profile is for another app",
                "It only covers \(pattern), not \(bundleID). Change the bundle ID."
            )
        case .certificateNotInProfile:
            Self.choices(
                "These two don't belong together",
                "The profile was made for another certificate."
            )
        case let .certificateExpired(date):
            Self.choices(
                "The certificate has expired",
                "On \(date.formatted(date: .long, time: .omitted))."
            )
        case let .profileExpired(date):
            Self.choices(
                "The provisioning profile has expired",
                "On \(date.formatted(date: .long, time: .omitted)). You need a new one."
            )
        case .cannotRun(.only32Bit):
            Failure("This app is too old", "It's for 32-bit iPhones.")
        case .cannotRun(.simulator):
            Failure("This is a simulator build", "It only runs in the simulator on a Mac.")
        case .cannotRun(.otherSystem):
            Failure("This app isn't for iPhone or iPad")
        case let .posesAsSigner(bundleID):
            Self.choices(
                "This can't be signed",
                "\(bundleID) would get the same app ID as Signer. " + Self.ownID
            )
        case let .badResult(problems):
            Failure(
                "The signed app didn't pass the check",
                problems.prefix(5).joined(separator: "\n") + "\n\n" + Self.signerIsWrong
            )
        }
    }

    static let ownID = "Use another certificate, or install Signer under another bundle ID."

    private init(_ problem: SigningIdentity.Problem) {
        self = switch problem {
        case .wrongPassword: Failure("Wrong password")
        case .notAnIdentity:
            Failure(
                "iOS can't read this .p12",
                "It's damaged or has no private key."
            )
        case .unsupportedKey: Failure("This certificate can't sign apps")
        case .notFromApple:
            Failure("This certificate isn't from Apple")
        case let .cannotSign(reason): Failure("iOS refused to sign", reason)
        }
    }

    private init(_ problem: Tweak.Problem) {
        self = switch problem {
        case .notATweak: Failure("This isn't a tweak", "Use a .dylib, .deb or framework.")
        case .damaged: Failure("This tweak is damaged", "Download it again.")
        case .tooLarge: Failure("This tweak is too large")
        case .nothingToLoad:
            Failure(
                "There's no tweak in this package",
                "It may only work on a jailbroken device."
            )
        case let .unknownFormat(kind): Failure("Signer can't open this package", "It's compressed as \(kind).")
        }
    }

    // MARK: - Network

    private init(_ problem: RepoProblem) {
        self = switch problem {
        case let .unreachable(code): Self.unreachable("The repo", code)
        case let .refused(status): Failure("The repo isn't there", "Error \(status)")
        case .tooLarge: Failure("This repo is too large")
        case .webPage: Failure("This is a web page", "The link of a repo usually ends in .json.")
        case .notARepo: Failure("This isn't a repo")
        }
    }

    private init(_ problem: Downloader.Problem) {
        self = switch problem {
        // iOS ends downloads when somebody closes the app in the app switcher.
        case .unreachable(.cancelled): Failure("The download was interrupted")
        case let .unreachable(code): Self.unreachable("The download", code)
        case let .refused(status): Failure("The file isn't there", "Error \(status)")
        case .differentFile:
            Failure(
                "This isn't the file the repo promised",
                "The checksum is different, so Signer deleted it."
            )
        case .webPage:
            Failure(
                "The link leads to a web page",
                "Download the IPA in Safari and share it with Signer."
            )
        case .notAnApp: Failure("The link doesn't lead to an app")
        case .cancelled: Failure("Cancelled")
        case let .cannotStore(reason):
            Failure("The download couldn't be saved", reason)
        case .endsTheApp:
            Failure("This app can't be opened", "It crashed Signer every time.")
        }
    }

    private static func unreachable(_ what: String, _ code: URLError.Code) -> Failure {
        switch code {
        case .notConnectedToInternet, .dataNotAllowed: Failure("You're offline")
        case .timedOut: Failure("\(what) took too long", "Try again later.")
        case .cannotFindHost, .dnsLookupFailed: Failure("No server at this address")
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
             .appTransportSecurityRequiresSecureConnection:
            Failure("No secure connection")
        default: Failure("\(what) can't be reached", "Try again later. (\(code.rawValue))")
        }
    }

    // MARK: - Installing

    private init(_ problem: Installer.Problem) {
        let service = Preferences.manifestService.host() ?? "The service"
        self = switch problem {
        case let .cannotServe(reason): Failure("The app couldn't be handed to iOS", reason)
        case .unusableManifestService, .manifest(.wrongContents):
            Failure("\(service) sent a bad answer", "Check the install service in Settings.")
        case .manifest(.unreachable(.notConnectedToInternet)):
            Failure("You're offline", "iOS needs the internet to install apps.")
        case .manifest(.unreachable), .manifest(.refused):
            Failure(
                "\(service) isn't answering",
                "Your app is signed. Try again later."
            )
        case .linkRefused: Self.linkRefused
        case .noAnswer:
            Failure(
                "The app wasn't installed",
                "iOS never asked for it. Try again and tap Install."
            )
        }
    }
}
