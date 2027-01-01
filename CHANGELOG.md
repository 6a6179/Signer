# Changelog

Nothing is released yet.

## 1.0

The first version.

- Signs apps on the device with your `.p12` and provisioning profile, and installs them through iOS's own prompt.
- Takes apps from Files, from other apps, from a URL or from a repo.
- Lists all of them in one place, with version and bundle ID, and how many days iOS goes on opening those it signed.
- Says before signing what the certificate does not allow, and which bundle ID the app gets.
- Adds tweaks: `.dylib`, `.deb` and frameworks. Every tweak gets an estimate of whether it works, with the reasons.
- Launch fixes for apps that close when they lose their app groups, keychain groups or iCloud.
- Repos in AltStore's format, with search, updates, older versions and checksums.
- Certificates show when they end and whether Apple has revoked them. Keys stay in the keychain of the device.
- Updates itself from Settings, when it was signed with one of your certificates.
