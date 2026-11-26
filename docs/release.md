# Releasing Tony Stark

This is the process for shipping a signed, notarized build with automatic updates. Everything that needs a secret is driven by environment variables; nothing secret is in the repository. A step that has not been done yet is marked **TODO** so you can see what is left.

## What is frozen

The bundle identifier is **`tech.studyd.tonystark.gestures`** (also in `macos/scripts/release.conf`, the one place scripts read it). macOS stores the Camera, Microphone, Speech Recognition and Accessibility grants against the identifier plus the code signature's *designated requirement*. Changing the identifier makes every installed copy ask for every permission again, and Sparkle would treat it as a different app. Do not change it. `scripts/verify-app.sh` and the test suite fail if it changes.

The designated requirement is chosen by the signing mode:

| Mode | How | Designated requirement | Grants survive an update? |
| --- | --- | --- | --- |
| Developer ID | `DEVELOPER_ID_APPLICATION` set | `identifier "tech.studyd.tonystark.gestures" and anchor apple generic and certificate leaf[subject.OU] = "<TEAMID>"` | Yes, for any later build signed by the same team, including after the certificate is renewed. |
| Development identity | `SIGN_IDENTITY` set | `identifier "…" and certificate leaf = H"<certificate SHA-1>"` | Yes, while you keep using that same certificate. |
| Ad hoc | nothing set | The code hash of this one build | **No.** Every rebuild looks like a new app; macOS asks again, and old Accessibility rows go stale. |

`build-app.sh` writes the requirement explicitly and then runs `verify-app.sh`, which fails the build if the app does not carry the expected one.

## One-time setup

### 1. Apple Developer ID certificate

1. In your Apple Developer account, create a **Developer ID Application** certificate (Certificates, Identifiers & Profiles → Certificates → +). Use a certificate signing request from Keychain Access.
2. Install it in your login keychain. In Keychain Access, export the certificate **with its private key** as a `.p12` and choose a password.
3. Your team id is the ten-character string in the certificate name, "Developer ID Application: Your Name (ABCDE12345)".

### 2. Notarization credentials (choose one)

- **App Store Connect API key (recommended for CI).** Users and Access → Integrations → App Store Connect API → generate a key with the Developer role. Download `AuthKey_XXXX.p8` (it can be downloaded once). Note the key id and the issuer id.
- **Keychain profile (for your own Mac).** `xcrun notarytool store-credentials tonystark --apple-id you@example.com --team-id ABCDE12345` stores an app-specific password in your keychain; then set `NOTARY_KEYCHAIN_PROFILE=tonystark`.
- **Apple ID + app-specific password.** `APPLE_ID`, `APPLE_APP_PASSWORD`, `APPLE_TEAM_ID`.

### 3. Sparkle signing keys

Update archives are signed with an EdDSA key pair. The private half must stay secret; losing it means existing installs can never update to a build signed with a new key, so back it up in a password manager.

```sh
cd macos && swift package resolve
.build/artifacts/sparkle/Sparkle/bin/generate_keys          # stores the private key in your login keychain, prints the public key
.build/artifacts/sparkle/Sparkle/bin/generate_keys -x sparkle_private_key   # exports it (to a file; put it in a secret, then delete the file)
.build/artifacts/sparkle/Sparkle/bin/generate_keys -p       # prints the public key again
```

Put the public key in `DEFAULT_PUBLIC_ED_KEY` in `macos/scripts/release.conf` (it is public by design) or in the `SU_PUBLIC_ED_KEY` secret. A release build (`RELEASE=1`) refuses to build while it is empty, and so does the release workflow when the signing secrets are present. **TODO:** generate the key pair and set the public key.

### 4. Where the update feed lives

`DEFAULT_FEED_URL` in `release.conf` points at `https://github.com/ajdsbs/tonystark/releases/download/appcast/appcast.xml`: an asset on a release tagged `appcast`. One feed serves both channels (items for the beta channel are marked and only beta users see them). **TODO:** create the release once: `gh release create appcast --title "Update feed" --notes "Sparkle appcast; do not delete." appcast.xml` (after the first appcast exists), or point `SU_FEED_URL` at another https host.

### 5. GitHub secrets

Repository → Settings → Secrets and variables → Actions:

| Secret | Value |
| --- | --- |
| `DEVELOPER_ID_CERT_P12_BASE64` | `base64 -i certificate.p12 \| pbcopy` |
| `DEVELOPER_ID_CERT_PASSWORD` | the .p12 password |
| `APPLE_API_KEY_P8` | the full text of `AuthKey_XXXX.p8` |
| `APPLE_API_KEY_ID` | the key id |
| `APPLE_API_ISSUER_ID` | the issuer id |
| `SPARKLE_PRIVATE_KEY` | the text from `generate_keys -x` |
| `SU_PUBLIC_ED_KEY` | the public key |

Without the certificate secrets the release workflow still runs and uploads an ad hoc disk image named `…-adhoc-UNSIGNED.dmg`; it never creates a release from it.

## Build locally

```sh
cd macos
export DEVELOPER_ID_APPLICATION="Developer ID Application: Your Name (ABCDE12345)"
export NOTARY_KEYCHAIN_PROFILE=tonystark          # or the API-key variables
export APP_VERSION=1.2.0 BUILD_NUMBER=45 RELEASE=1 SU_PUBLIC_ED_KEY=…
bash scripts/build-app.sh        # build, sign inside-out, verify, notarize, staple, verify again
bash scripts/make-dmg.sh         # build/TonyStark-1.2.0.dmg: signed, notarized, stapled
bash scripts/verify-app.sh --dmg build/TonyStark-1.2.0.dmg --require-notarized
```

`BUILD_NUMBER` must go up with every release: Sparkle compares it, not the version string. The workflow uses the run number.

With nothing set, `build-app.sh` signs ad hoc, exactly as before.

### Signing details

- Nested code is signed first, inside out: `libmediapipe.dylib`, then Sparkle's `Autoupdate`, `Updater.app`, and `Sparkle.framework`, then the app. `--deep` is never used.
- Developer ID builds use `--options runtime --timestamp`. Notarization rejects anything without the hardened runtime and a secure timestamp.
- Sparkle's XPC services are removed. They exist for sandboxed apps; this app cannot be sandboxed because Accessibility control does not work in a sandbox, so Sparkle runs its installer in process (see Sparkle's "Sandboxing" documentation, "Removing XPC Services"). Set `KEEP_SPARKLE_XPC=1` to keep them.

### Entitlements: the minimum, and how to relax

The generated entitlements are exactly:

| Entitlement | Why |
| --- | --- |
| `com.apple.security.device.camera` | Hardened runtime blocks the camera without it. |
| `com.apple.security.device.audio-input` | The same for the microphone (voice). |

Everything else is off, which is the strict default. Relax only when the live test shows a failure, and only that one:

| Symptom on a signed build | Variable | Entitlement |
| --- | --- | --- |
| The app fails to launch, or `dlopen` of a bundled library is refused ("library load disallowed by system policy") | `ENT_DISABLE_LIBRARY_VALIDATION=1` | `com.apple.security.cs.disable-library-validation` |
| A runtime (for example a GPU or Core ML path) crashes with a code-signing/JIT error | `ENT_ALLOW_JIT=1` | `com.apple.security.cs.allow-jit` |
| Same, mentioning executable memory | `ENT_ALLOW_UNSIGNED_EXECUTABLE_MEMORY=1` | `com.apple.security.cs.allow-unsigned-executable-memory` |

The bundled MediaPipe library and Sparkle are re-signed with the same Developer ID as the app, so library validation should pass without relaxing. This is not provable without a Mac; the live test (`docs/live-test.md`) loads the tracker and checks. `verify-app.sh` reports any relaxed entitlement as a warning so it cannot slip in unnoticed.

## Cut a release

1. Merge to main. Make sure CI is green.
2. Write `RELEASE_NOTES.md` at the repository root (Markdown: headings, bullets, paragraphs). It is embedded in the appcast and the GitHub release. Delete it after the release, or it is reused.
3. Tag and push: `git tag v1.2.0 && git push origin v1.2.0`. A tag like `v1.2.0-beta.1` is a beta: the draft release is marked pre-release and the appcast item is on the beta channel.
4. The `Release` workflow builds on macos-15, signs, notarizes, staples, builds the disk image, writes `SHA256SUMS.txt`, generates the appcast and creates a **draft** GitHub release with everything attached. The temporary keychain is deleted at the end, even on failure.
5. Install the disk image on a clean Mac and run the live test (`bash macos/scripts/live-test.sh --core`, sections `pre` and `update` at least). Check `shasum -a 256 -c SHA256SUMS.txt`.
6. Publish the draft release. The disk image is now downloadable.
7. Publish the feed, which is what actually offers the update to installed apps: `gh release upload appcast appcast.xml --clobber` using the `appcast.xml` from the release. Do it only after step 5 passes.

A manual run of the workflow (Actions → Release → Run workflow) is a dry run: it builds and uploads artifacts and creates no release.

## Rollback

- **Before step 7:** delete the draft. No user has seen it.
- **After step 7:** re-upload the previous appcast (`gh release download` it from the previous release's assets, then `gh release upload appcast appcast.xml --clobber`). Sparkle only offers versions newer than the installed one, so people who already updated stay on the bad build until a fixed build with a higher `BUILD_NUMBER` ships. Publish the fix as the next release; there is no downgrade.
- **A compromised or lost Sparkle key** needs a new key and a manual reinstall for existing users, because installed copies trust only the old public key.
- **A certificate problem:** revoke the certificate in the developer account; macOS then refuses new downloads of builds signed with it, so rebuild with a new certificate. The designated requirement uses the team id, so grants continue.

## Checks that run in CI

- `Packaging scripts (Linux)`: shellcheck, actionlint, and `scripts/tests/run.sh`, which runs the build, sign, notarize, DMG and appcast scripts against stand-in Apple tools and checks order, flags, requirement, release-mode refusals, key handling and error paths (it cannot say what Apple's tools would answer).
- `Package app and disk image (macOS)`: builds with Sparkle embedded in ad hoc mode, runs `verify-app.sh`, creates and mounts the disk image, and tries a throwaway development identity.
