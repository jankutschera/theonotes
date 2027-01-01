# Releasing

How a merged change reaches people, and how to prove it. **A merge to main ships nothing.** CI runs only on releases and by hand, and it never builds the signed bundle ([bugs-and-fixes.md](bugs-and-fixes.md), "Release script stopped at the bundle check"); why CI is manual: [decisions.md](decisions.md). Do not call a version released until the proof shows it: the live update feed for the Mac, TestFlight and then the App Store for iOS (see "Proof").

## Mac (Developer ID, outside the App Store)

1. Write `release-notes/<version>.md`. It is the one source for the update feed, the What's New sheet and the website (`docs/ARCHITECTURE.md`, "Updates of the Mac app").
2. Set the version and build number in `project.yml` (`MARKETING_VERSION`, `CURRENT_PROJECT_VERSION`, on every target), and the version in `Packages/TheoNotesCore/Sources/TheoNotesAutomation/AutomationVersion.swift` and the two plugin manifests under `plugins/theonotes/`.
3. `scripts/release-mac.sh --dry-run` first: no account needed, nothing is sent to Apple, it prints what a real run would do. It may exit 1 with exactly one failure, `aps-environment must be 'production', is 'development'`: the development profile that signs the dry run allows only `development`. The real run signs with the Developer ID profile and checks this strictly before it sends anything to Apple (1.4.3: dry run 1 failed, real run 0 failed). Any other failure is real.
4. `scripts/release-mac.sh`: archive, sign, notarize, staple, disk image, notarize the disk image, Gatekeeper check, then sign the image for Sparkle and write a signed `appcast.xml`. **Nothing is uploaded.** It needs the Developer ID certificate, provisioning profiles and keychain entries named in `config/release.env`, and refuses to start without them. It also needs `MCPB_SIGN_CERT`, `MCPB_SIGN_KEY` (and `MCPB_SIGN_INTERMEDIATE`) set to PEM files of the Developer ID certificate, which sign the Claude extension. It ends by printing the SHA-256 of the disk image.
5. Upload the disk image to `download.theonotes.app` first, then `appcast.xml`, unchanged. Also upload the Claude extension from the app in the disk image (Resources, TheoNotes.mcpb) as theonotes.mcpb: the GitHub release links it as the Claude Desktop extension (1.3.0 and 1.4.0 releases).
6. Set the version, build number and notes in the website's `latest.json` (it lives in the website repository) and deploy it. The script prints the values; versions up to 1.2.0 learn of a new version only from this file.
7. Publish the GitHub release. That starts `.github/workflows/ci.yml`. Tag the commit the binaries were built from; when main moved during the build, that commit is the release branch head, not the merge commit (`v1.4.0` points at `efc6fcbe`, PR 61).

Source: `scripts/release-mac.sh` (header and last lines), `scripts/release/appcast.py`.

### No copy stays behind

A Release copy left in a build folder has the bundle id, library and update feed of the installed app. Started by accident, it updates itself and the installed app stays old ([bugs-and-fixes.md](bugs-and-fixes.md)). So `release-mac.sh` ends every run, failed ones too, by renaming each `Theo Notes.app` under `--out` and in the archive to `Theo Notes.app.disabled`. The app people get is in the disk image; the symbols for crash reports stay in the archive's `dSYMs` folder. `--archive` accepts a disabled archive.

### Launch check of the released app

Run it from the disk image, never from a copy in a build folder. A read-only image cannot be updated in place.

1. `hdiutil attach -nobrowse -readonly -mountpoint <temporary folder>/dmg <image>.dmg`
2. Start `<temporary folder>/dmg/Theo Notes.app/Contents/MacOS/Theo Notes --data-dir <temporary folder>/library` under the sandbox profile of [testing.md](testing.md), "Starting a signed build for a check".
3. Bring that process to the front (`NSRunningApplication(processIdentifier:)`, `activate`, then a "reopen" Apple event to the same process). Started from a background shell it may run without opening its main window: 1.4.4 and the published 1.4.3 both did on 2027-01-01, and the window came at once after the activation. Address it by process id, never by name or bundle id: those start the installed app.
4. Quit it and `hdiutil detach <temporary folder>/dmg`.

## iPhone, iPad and Watch

`scripts/release-ios.sh` archives the Release configuration, exports, validates with Apple and uploads a TestFlight build. It does **not** submit for review. `--no-upload` stops after validation. It needs the App Store Connect key variables named in its header. Apple refuses a build number it has already seen for that version: raise `CURRENT_PROJECT_VERSION` in `project.yml` before a second upload.

**A second iOS build for the same version** (1.4.3: Mac 16, iPhone and iPad 17): the build number in `project.yml` and `AutomationVersion.swift` covers every target, so raise it for all, build and upload only iOS, and leave the feed, `latest.json` and the disk image alone. The Mac is not affected: Sparkle compares `sparkle:version` in the feed with the `CFBundleVersion` of the installed app, and both stay 16. The next Mac release needs a new version and a build number above every number used so far, so 18 or higher after 1.4.3 (17). Do not release a Mac 1.4.3 (17): the disk image is named after the version only and would replace the published one.

## Merging the release pull request

The required checks of `main` come from `ci.yml`, which does not run on a pull request, so a release pull request shows only CLA, CodeQL and Codex, and its owner merges it with `gh pr merge --squash --admin` (PR 74, PR 84).

## Proof

- The live feed `https://download.theonotes.app/appcast.xml` shows the new version and build.
- `https://theonotes.app/latest.json` shows it too (the README's release badge reads this file).
- The downloaded disk image has the SHA-256 the script printed.
- For iOS: the build appears in TestFlight; review and release are separate steps outside the script.

## Traps

- **`scripts/acknowledgements-config.json`:** a change that adds files to the app bundle must update it, or the release script stops at the bundle check, which CI cannot see (f125c2d7, PR 35; [bugs-and-fixes.md](bugs-and-fixes.md)).
- **Unsigned CI:** a green CI run says nothing about signing, notarization or the bundle check. Only a real release run does.
- **Sparkle feed rules:** the feed and the disk image both carry an EdDSA signature; a feed that fails the check is never accepted, so a lost key means people download the next version by hand (`docs/ARCHITECTURE.md`).
- **Launch check of the signed app:** `--data-dir` alone is not safe; see "Launch check of the released app" above.
- **New disk image not reachable at once:** its address still failed right after the upload reported success and worked within two minutes (1.4.3; cause not confirmed, the address had been requested once before the upload). Check that the download answers 200 before uploading `appcast.xml`.
- **Not in this repository:** the written release procedure that the script header points to; see [conventions.md](conventions.md).
