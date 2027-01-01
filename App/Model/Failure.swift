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

    init(_ title: String, _ details: String? = nil) {
        self.title = title
        self.details = details
    }

    static let noCertificate = Failure("No certificate", "Choose the certificate to sign this app with.")
    static let keyIsGone = Failure(
        "The certificate's key is gone",
        "iOS keeps it for Signer alone, and lost it when Signer was reinstalled or signed by someone else. "
            + "Delete the certificate and add it again."
    )

    static let stopped = Failure(
        "The job was stopped", "Either you ended it from outside of Signer, or iOS did. Stay in Signer and try again."
    )
    static let notSigned = Failure(
        "There's no signed copy", "A new version took the place of the one that was signed. Sign the app again."
    )
    /// The one that a detour through Safari can help with.
    static let linkRefused = Failure("iOS didn't open the install link", "Safari may still do it.")

    static func unknownFile(_ name: String) -> Failure {
        Failure(
            "Signer can't use this file",
            "“\(name)” is not an app, a tweak or a part of a certificate, or it's damaged."
        )
    }

    static func notATweak(_ name: String) -> Failure {
        Failure("This isn't a tweak", "“\(name)” is not a .dylib, a .deb or a framework, or it's damaged.")
    }

    private static let signerIsWrong = "This is a mistake in Signer. Please report it with the log."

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
            Failure("This app can't take tweaks", "It's built so that iOS only loads code into it that signs its pointers.")
        case let TweakInjector.Problem.cannotLoad(name):
            Failure(
                "“\(name)” can't be loaded",
                "It's damaged or encrypted, or it wasn't made for iPhones. Turn it off or remove it, and sign the app again."
            )
        case MachOProblem.noRoom:
            Failure(
                "There's no room left in this app",
                "Its program has no space for tweaks. Remove them, turn off Launch Fixes in Options, and sign it again."
            )
        case let problem as MachOProblem:
            Failure("A program in the app can't be signed", "The reason is that \(Self.text(problem)).")
        case AppChanges.Problem.invalidBundleID:
            Failure("That bundle ID can't be used", "Use letters, digits, hyphens and dots, like com.example.app.")
        case CodeSigner.Problem.encrypted: Self.encrypted
        case let problem as KeychainStore.Problem:
            Failure(
                "The keychain didn't answer",
                problem.status == errSecInteractionNotAllowed
                    ? "iOS keeps keys locked away while the device is locked. Unlock it and try again."
                    : "Try again. If that doesn't help, restart the device. (\(problem.status))"
            )
        case CocoaError.fileWriteOutOfSpace, POSIXError.ENOSPC: Self.full
        default: Failure("Something went wrong", error.localizedDescription)
        }
    }

    // MARK: - Files

    private static let encrypted = Failure(
        "This app is locked by the App Store",
        "Only the account that bought it can open it. Signer needs a decrypted copy of the app."
    )
    private static let full = Failure("Not enough space", "Free up some space on this device and try again.")
    private static let unsafe = Failure(
        "This file isn't safe to open", "It's put together in a way that no real app is."
    )

    private init(_ problem: IPAArchive.Problem) {
        self = switch problem {
        case .noApp: Failure("There's no app in this file", "An IPA has a folder called Payload with one app in it.")
        case let .notEnoughSpace(needed, free):
            Failure("Not enough space", "This takes \(Self.size(needed)), and \(Self.size(free)) is free.")
        case .unsafePath, .duplicate, .tooManyFiles: Self.unsafe
        default: Failure("This file is damaged", "Download it again, or get it from somewhere else.")
        }
    }

    private init(_ problem: AppBundle.Problem) {
        self = switch problem {
        case .encrypted: Self.encrypted
        case .noInfo, .noExecutable: Failure("This app is incomplete", "Something every app needs is missing from it.")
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
            Failure(
                "The profile is for another app",
                "It only covers \(pattern), and this app wants to be \(bundleID). Change the bundle ID, or remove the "
                    + "extension if it belongs to one."
            )
        case .certificateNotInProfile:
            Failure(
                "These two don't belong together",
                "The provisioning profile was made for another certificate. Ask for the pair that belongs together."
            )
        case let .certificateExpired(date):
            Failure(
                "The certificate has expired",
                "It ended on \(date.formatted(date: .long, time: .omitted)). iOS doesn't open anything signed with it."
            )
        case let .profileExpired(date):
            Failure(
                "The provisioning profile has expired",
                "It ended on \(date.formatted(date: .long, time: .omitted)). Ask for a new one. The .p12 can stay the same."
            )
        case .cannotRun(.only32Bit):
            Failure("This app is too old", "It was made for 32-bit iPhones. iOS stopped running those apps in 2017.")
        case .cannotRun(.simulator):
            Failure("This is a simulator build", "It only runs on a Mac. Ask the developer for a build for devices.")
        case .cannotRun(.otherSystem):
            Failure("This app isn't for iPhone or iPad", "It was built for another kind of device.")
        case let .posesAsSigner(bundleID):
            Failure(
                "This app poses as Signer",
                "With the bundle ID \(bundleID), it could read the keys of your certificates. Signer doesn't sign that."
            )
        case let .badResult(problems):
            Failure(
                "The signed app didn't pass the check",
                problems.prefix(5).joined(separator: "\n") + "\n\n" + Self.signerIsWrong
            )
        }
    }

    private init(_ problem: SigningIdentity.Problem) {
        self = switch problem {
        case .wrongPassword: Failure("Wrong password", "The password comes from whoever gave you the certificate.")
        case .notAnIdentity:
            Failure(
                "iOS can't read this .p12",
                "It's damaged, has no private key in it, or was made with settings that iOS doesn't know."
            )
        case .unsupportedKey: Failure("This certificate can't sign apps", "Its key is of a kind that Apple doesn't use.")
        case .notFromApple:
            Failure("This certificate isn't from Apple", "iOS only opens apps signed with a certificate that Apple issued.")
        case let .cannotSign(reason): Failure("iOS refused to sign", reason)
        }
    }

    private init(_ problem: Tweak.Problem) {
        self = switch problem {
        case .notATweak: Failure("This isn't a tweak", "Signer takes .dylib and .deb files, and frameworks.")
        case .damaged: Failure("This tweak is damaged", "Download it again, or get it from somewhere else.")
        case .tooLarge: Failure("This tweak is too large", "It unpacks to more than any real tweak has.")
        case .nothingToLoad:
            Failure(
                "There's no tweak in this package",
                "It has nothing that an app could load. Some packages only make sense on a jailbroken device."
            )
        case let .unknownFormat(kind): Failure("Signer can't open this package", "It's compressed as \(kind).")
        }
    }

    // MARK: - Network

    private init(_ problem: RepoProblem) {
        self = switch problem {
        case let .unreachable(code): Self.unreachable("The repo", code)
        case let .refused(status): Failure("The repo isn't there", "Its server answered with error \(status).")
        case .tooLarge: Failure("This repo is too large", nil)
        case .webPage: Failure("This is a web page", "Look for the address of the repo itself. It usually ends in .json.")
        case .notARepo: Failure("This isn't a repo", "Signer reads repos in the format that AltStore uses.")
        }
    }

    private init(_ problem: Downloader.Problem) {
        self = switch problem {
        // iOS ends downloads when somebody closes the app in the app switcher.
        case .unreachable(.cancelled): Failure("The download was interrupted", "Tap Retry to start it again.")
        case let .unreachable(code): Self.unreachable("The download", code)
        case let .refused(status): Failure("The file isn't there", "The server answered with error \(status).")
        case .differentFile:
            Failure(
                "This isn't the file the repo promised",
                "Its checksum is different, so the file was swapped or damaged. Signer deleted it."
            )
        case .webPage:
            Failure(
                "The link leads to a web page",
                "It isn't the address of the IPA itself. Download the app in Safari, and share the file with Signer."
            )
        case .notAnApp: Failure("The link doesn't lead to an app", "What came from there isn't an IPA. Signer deleted it.")
        case .cancelled: Failure("Cancelled")
        case let .cannotStore(reason):
            Failure("The download couldn't be saved", "There may be no space left. Free some up and try again. (\(reason))")
        case .endsTheApp:
            Failure("This app can't be opened", "Signer closed every time it looked into the file, so it stopped trying.")
        }
    }

    private static func unreachable(_ what: String, _ code: URLError.Code) -> Failure {
        switch code {
        case .notConnectedToInternet, .dataNotAllowed: Failure("You're offline", "Connect to the internet and try again.")
        case .timedOut: Failure("\(what) took too long", "Try again later.")
        case .cannotFindHost, .dnsLookupFailed: Failure("There's no server at this address", "Check it for mistakes.")
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
             .appTransportSecurityRequiresSecureConnection:
            Failure("There's no secure connection", "Signer doesn't load anything without encryption.")
        default: Failure("\(what) can't be reached", "Try again later. (\(code.rawValue))")
        }
    }

    // MARK: - Installing

    private init(_ problem: Installer.Problem) {
        let service = Preferences.manifestService.host() ?? "The service"
        self = switch problem {
        case let .cannotServe(reason): Failure("The app couldn't be handed to iOS", reason)
        case .unusableManifestService, .manifest(.wrongContents):
            Failure("\(service) sent something wrong", "Check the install service in Settings, or try again later.")
        case .manifest(.unreachable(.notConnectedToInternet)):
            Failure("You're offline", "iOS needs an internet connection to install apps.")
        case .manifest(.unreachable), .manifest(.refused):
            Failure(
                "\(service) isn't answering",
                "iOS can't install apps without it. The app is signed, so try again later."
            )
        case .linkRefused: Self.linkRefused
        case .noAnswer:
            Failure(
                "The app wasn't installed",
                "iOS never came to get it, most likely because nobody tapped Install. It's signed, so you can install it "
                    + "whenever you like."
            )
        }
    }
}
