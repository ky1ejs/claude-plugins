# iOS and macOS

Rules for Apple-platform apps. `any-tech.md` applies too.

## Project

- **Generate the Xcode project (XcodeGen or Tuist); don't commit `.xcodeproj`.** A generated project has no merge conflicts and is readable in review. Pin the generator's version in CI.
- **Pin the Xcode version in CI**, and note any difference from the local version. A runner image that moves to a new Xcode changes the SDK and the compiler under you, and a build breaks or behaves differently with no change in the repo.
- **Set the deployment target explicitly.** A default that moves with the Xcode version changes who can install the app without anyone deciding it.
- **Use Swift strict concurrency from the first commit.** Adopting it later costs more.
- **Decide sandboxing and entitlements at the start.** They constrain the design.

## Identity and signing

- **Decide the bundle ID, team and signing identity before the first build that reaches a user.** Changing them later causes keychain prompts, breaks updates and resets permissions.
- **Sign and notarize from the first release.** An unsigned build can't be opened by a normal user.
- **Set `ITSAppUsesNonExemptEncryption = NO`** when the app uses no encryption beyond Apple's, or TestFlight holds its builds.

## Release

- **Verify the shipped artifact in the release job.** Run `codesign --verify`, `stapler validate` and `spctl --assess` on each archive and disk image, and fail the release if any fails. A signing or notarization fault otherwise shows up only when a user's Mac refuses to open the app.
- **Distribute macOS apps as a disk image with a drag-to-Applications window**, plus a zip for the updater. The disk image shows a first-time user where the app goes, so it isn't run from Downloads; updaters such as Sparkle install most reliably from a zip.

## Platform services

- **Put the keychain, notifications, launch-at-login and similar services behind protocols.** Tests must not write to the real keychain, post real notifications or register login items, least of all on a shared machine.
