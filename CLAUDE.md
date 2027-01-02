# Signer

An iOS 26+ app that signs an IPA on the phone with a .p12 and a provisioning profile, optionally injects tweaks, and
installs the result through iOS's own install prompt. The project is GPL-3.0.

## Layout

- `project.yml` is the source of truth for the Xcode project. Edit it and run `make gen`; `Signer.xcodeproj` is not
  checked in.
- `App/` is the SwiftUI app: `Model/` has everything the screens show and do, `Views/` the screens. Errors that the
  package throws get their words in `Model/Failure.swift`.
- `Runtime/` goes into the apps that Signer signs, not into Signer. `Hooks.dylib` loads tweaks and has the functions that
  they expect, `Compat.dylib` has the launch fixes. A program with tweaks only names Hooks, which brings Compat along.
  Any other program that needs fixes names Compat.
- `Probe/` is the app of the phone tests, with a tweak and an extension.
- `Packages/SignerKit/` holds everything that does not need a screen, so that it can be tested on a Mac:
  - `SignerArchive` reads IPAs, `SignerMachO` programs. `SignerCore` signs, `SignerTweaks` adds tweaks and launch fixes,
    `SignerPipeline` is all of it from an IPA to a signed IPA, and `signerctl` the same on the command line.
  - `SignerLibrary` stores apps and certificates, `SignerRepos` reads repos and downloads from them, `SignerInstall`
    serves an app to iOS and builds the install link.
  - `CSystemApps` is the only place with private iOS calls. They must fail quietly.
  - `SignerStrings` is for texts that come from somebody else. It takes paths apart by bytes, the way the system does.
    Swift's own `split`, `contains` and `hasPrefix` can miss a slash, so they must not be used on such paths. It also cuts
    texts short, because one character can have megabytes.

## Commands

- `make test` runs the package tests as a debug and as a release build, `make ipas` builds both unsigned IPAs and checks
  them, `make lint` checks the formatting and the scripts. All three must pass before a push.
- `make try-tweaks` injects the test tweak into Probe with the real code and starts it in the simulator that is running.
  All checks in its list should be green, the settings from the second launch on.
- `scripts/check-launch.sh` starts Signer as a release build in a simulator. The pipeline does that before every release,
  because a version that closes right away can't get the next one either.
- `make phone-test` builds `Probe-test.ipa` and `ProbeTweak.deb`, for doing the same on a phone with Signer.
- Some tests only run on request, with what they need in the environment. `SIGNER_LIVE=1` talks to the real manifest
  service (`--filter liveService`), `SIGNER_IPAS=a.ipa:b.ipa` signs real apps and lets Apple's tool check them
  (`--filter RealAppTests`), `SIGNER_GIGABYTES=3` measures a huge app (`--filter HugeAppTests`, as a release build).
- The scripts use the newest Xcode 27 in `/Applications` and fall back to the selected Xcode with a warning.

## Rules

- The IPAs are unsigned on purpose. The owner signs and installs them; never sign with a real certificate or install on
  a device.
- **No test touches a keychain.** `security cms -D` is banned: it looks read-only and saves every certificate it finds in
  the login keychain, which once left 676 of them there. `SecPKCS12Import` writes to the default keychain on a Mac unless
  `kSecImportToMemoryOnly` is set, so tests either set it or run in the simulator.
- A test changes nothing outside its own temporary folder. Before using a system tool in a test, find out what it writes.
- Tests only use certificates and profiles that they make up themselves.
- IPAs, .debs, tweaks, links and what the manifest service sends are untrusted. Check sizes, paths and offsets before
  using them, and never run anything out of a .deb.
- Keys, passwords and profiles never go into a log, a link or the Documents folder.
- No app that Signer signs gets into one of Signer's own keychain groups, whatever it asks for. `EntitlementPlan` sees to
  that, with what `InstalledCopy` reads from Signer's signature.
- There is one group that nobody can be kept out of. With a profile for one app, every app has the same
  `application-identifier`, and with it the group of that name. So the keys of the certificates are never in the keychain
  as they are. `SealedStore` has them in encrypted files in Signer's own folder, and only the key to those in the keychain.
- Signer has to work when its `application-identifier` is not its bundle ID, because that is what such a profile makes of
  it. iOS then does not let it open files where they are, so use `filePicker` and never `fileImporter`. The simulator does
  the same when it is built with `CODE_SIGN_ENTITLEMENTS` for a file with another `application-identifier`.
- What takes the place of Signer gets all of that. So it either comes from Signer's own releases, or somebody has read the
  warning in the sign sheet. Nothing else may sign an IPA that nobody has seen there, such as a retry after an update.
- A new version of Signer has to keep the `application-identifier` of the installed one to the letter, or iOS refuses it.
- The local server listens on 127.0.0.1 only and answers nothing but 404 without its secret path.
- Nothing in the app may claim that an install worked unless iOS said so. "Couldn't confirm" is a valid answer.
- About other apps, iOS tells a sandboxed one nothing but "not installed", even when they are. The simulator does tell, so
  what works there proves nothing. Two things do get through: the last value of iOS's own progress (`InstallWatch`), and
  the tag that every signed copy has, a type of file that nobody uses (`AppChanges.newTag`).
- Texts in the app are short. One that only explains what somebody sees anyway has to go.

## Versions and releases

- A release is a pushed tag `vX.Y` or `vX.Y.Z` on `main`. Its section in `CHANGELOG.md` (`## X.Y`) becomes the text of the
  release, written for someone who uses the app. A tag without one fails.
- Every release has a `repo.json` from `scripts/make-repo.sh`. Every installed Signer looks for it at
  `releases/latest/download/repo.json`, so neither that name nor the format may change. Never make a release by hand:
  without that file, nobody hears about an update any more.
- To try an update without a release, start Signer with `-releases https://…/repo.json`.
