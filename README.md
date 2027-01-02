# Signer

Signs iOS apps on the iPhone or iPad itself, with your own certificate, and installs them without a computer.

**[Get the newest version](https://github.com/6a6179/Signer/releases/latest).** The IPA is not signed, so install it once with
your certificate the way you install other apps. From then on, Signer updates itself. Tweaks have only been tried in the
simulator so far.

- **Sign and install in three taps.** Open an IPA, tap Sign & Install, and confirm iOS's own prompt.
- **See what gets lost before it does.** Your certificate rarely allows everything that an app was made to use.
- **Add tweaks.** `.dylib`, `.deb` and frameworks, with an estimate of whether they work.
- **Launch fixes.** Some apps close right away when they lose their app groups, keychain groups or iCloud. Signer gives
  them something else to work with.
- **Repos and URLs.** Browse sources in AltStore's format, get apps from them and see when there is an update. Or paste
  the address of an IPA.
- **Updates itself.** When there is a new version, one tap in Settings gets it, signs it and hands it to iOS.

You need iOS 26 and a certificate: a `.p12` with its password, and the provisioning profile (`.mobileprovision`) that
belongs to it. The profile has to be one for development, ad hoc or enterprise. The first two only work on the devices
that they list, and development needs Developer Mode. Signer has no certificates of its own, and does not sign in with an
Apple Account.

**If you bought the certificate or share it:** anybody else who has the one that Signer is signed with can make an app
that takes the place of Signer, and gets the certificates and passwords in it. So do not add a private certificate to such
a Signer, and do not install apps that somebody else signed with the same one.

## Certificates for one app ID

Many profiles name a single app ID, and not a wildcard such as `*`. You can sign any number of apps with one of those. They
keep their bundle IDs and all get that one app ID in their signature. iOS installs them, but parts of it then take them for
another app:

- Choosing files does nothing in some apps, and some downloads in the background never arrive.
- Apps can't be told apart by their app ID, so they can read and delete what others keep under it in the keychain. Signer
  gives every app a place of its own there, which most of them use without knowing.
- App clips and watch apps have to go.

An app that needs one of these can have the app ID for its bundle ID. Only one app at a time can. Signer itself works under
its own, except that it can't take frameworks as tweaks then, because those are folders.

## How installing works

iOS only installs an app from a link if a web server that is not the device itself describes the app. Signer uses the
public service at `api.palera.in` for that, and serves the app from the device to itself.

That service sees your IP address and the app's **name, bundle ID and version**. It never sees the app, your certificate
or your password. You can choose another one in Settings. It tells iOS what to download, so only use one that you trust.

iOS doesn't tell Signer whether an app is installed. So every copy that Signer signs has a random tag in its `Info.plist`, as
a type of file it knows, and Signer asks iOS for that.

## How updates work

Signer asks GitHub for the newest release when you open it. GitHub sees what it sees of any app that does so: your IP
address, your language, and the versions of Signer and iOS. The new version takes the place of the old one and keeps your
certificates, apps and settings.

iOS only takes a new version from the developer who signed the old one. So Signer needs the certificate that it was
signed with itself. Without it, install the new version the way you installed Signer.

iOS can't replace an app that is open, so Signer closes itself at the end.

Every release also is a repo for other apps that read AltStore's format:

```text
https://github.com/6a6179/Signer/releases/latest/download/repo.json
```

## What tweaks can do

A tweak can see and do everything that the app can. Only add those that you trust.

iOS does not let an app change code while it runs, so not everything from a jailbroken device works:

| A tweak that | |
|---|---|
| changes Objective-C methods | works |
| changes C functions of iOS | works for calls that the app and its libraries make |
| changes C functions inside of the app | does nothing |
| overwrites code | does nothing |

Some tweaks need a library that comes in a package of its own, such as Orion or Cephei. Signer says which one is missing,
and takes that package like any other tweak.

When an app with tweaks closes right after it was opened, it starts without them the next time and says so.

## Repos

Nobody checks what is in a repo. Only add it if you trust whoever runs it.

Signer reads the format that AltStore and SideStore use. When a repo gives the SHA-256 of a download (`sha256` of a
version), a file that is different gets refused.

These links offer to add a repo, and to download an app:

```text
signer://source?url=https://example.com/repo.json
signer://install?url=https://example.com/app.ipa
```

## Building

You need Xcode 27 and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
make ipa         # build/out/Signer-…-unsigned.ipa
make test        # tests, on the Mac
make try-tweaks  # starts an app with a tweak in the simulator
make phone-test  # an app and a tweak for trying everything on a device
make open        # opens the project in Xcode
```

The IPAs are not signed. Sign them with your own certificate.

## Licence

[GPL-3.0](LICENSE). The parts written by others are listed in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
