# Release notes for the maintainer (nothing here has been published)

## What a public release needs
| Step | Needs | Cost |
|---|---|---|
| Developer ID signing | Apple Developer Program membership, a "Developer ID Application" certificate | USD 99 per year |
| Notarization | the same membership, an app-specific password, `xcrun notarytool` (included with Xcode command line tools) | free with the membership |
| Hosting the Uzbek model | a GitHub Release asset or a Hugging Face repo you own (about 190 MB for small, about 540 MB for medium) | free |
| The dmg | `scripts/package.sh` | free |

Without signing, the dmg still works: each user right-clicks Jiyan, chooses Open, and confirms once. macOS will warn that the developer cannot be verified.

## Steps (after you have the membership)
1. `export SIGN_ID="Developer ID Application: Your Name (TEAMID)"`
2. `scripts/package.sh` (signs inside-out with the hardened runtime)
3. `xcrun notarytool submit dist/Jiyan.dmg --apple-id <id> --team-id <TEAMID> --password <app-specific-password> --wait`
4. `xcrun stapler staple dist/Jiyan.dmg`
5. Upload `dist/Jiyan.dmg` and the Uzbek `.bin` to a release; put the model URL in `JIYAN_UZ_MODEL_URL` or in `Setup.swift`.

## Before publishing the repository
- History is squashed into one clean commit before the first push.
- `THIRD_PARTY_LICENSES.md`: Piper is GPL-3.0 and ships as a separate process: keep the source offer. Do not bundle edge-tts (unofficial endpoint).
- Re-run `tests/` and the benchmark with your real recordings.
- Entitlements for the hardened runtime: microphone, Apple Events (browser control), screen capture are requested at run time; the app is not sandboxed (it must control other apps), so it cannot go on the Mac App Store.
