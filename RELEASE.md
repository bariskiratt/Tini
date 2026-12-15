# Release checks

On pushes to main and pull requests, GitHub Actions runs the offline suite and verifies a local build. Run `Tests/visual.sh` with an app bundle path for the 66 English and Turkish snapshots in a logged-in graphical session. Run `Tests/run.sh` for offline audio, profile, permission and concurrency checks. The optional `Tests/live.sh` and `Tests/live.sh --spotify` exercise isolated audio and read-only Spotify metadata. Run `Tests/live.sh --watch` with a connected AirPods output for a physical cycle. The probe verifies signal in the mixer. It does not measure an acoustic leak before a route change is detected.

Build an update using `scripts/release.sh` on the release Mac. The Keychain identity named `com.baris.tini` must match the Ed25519 public key in Info.plist. Keep the private key out of the repository and release assets. Sparkle verifies both the XML feed and the archive. An ad hoc macOS signature and an Ed25519 signature serve different purposes.

## Apple distribution

For 1.x set `TINI_DISTRIBUTION=1`, `TINI_SIGN_IDENTITY` to the complete Developer ID Application signing identity and `TINI_NOTARY_PROFILE` to a configured notarytool Keychain profile. Use an enrolled team with distribution access. See [Apple’s notarization requirements](https://developer.apple.com/documentation/security/resolving-common-notarization-issues).

The script signs nested helpers first, enables Hardened Runtime with a secure timestamp, submits the archive, checks for Accepted, staples the ticket, verifies it and assesses the app before packaging. Keep the submission result private. Never publish a 1.x archive without these checks. Test the install on a clean Mac and verify Audio Unit hosting before publishing.

## Publishing

Verify the version and build number, changelog, language snapshots and the signatures on the extracted ZIP. Tag the reviewed commit. Upload only the versioned ZIP, appcast.xml and SHA256SUMS as release assets. After publishing, fetch the latest feed and its ZIP again and verify the checksums and both signatures with the pinned Sparkle tools. Never edit a signed feed in place.
