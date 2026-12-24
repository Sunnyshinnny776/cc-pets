# Contributing

English | [简体中文](./CONTRIBUTING.zh-CN.md)

Thank you for contributing to CC Pets. Before submitting a change:

1. Keep the change focused on one clear problem and avoid unrelated formatting.
2. Submit only original assets or assets with an explicit license that permits modification and redistribution.
3. Never submit Codex or Claude sessions, quota caches, API keys, cookies, personal paths, or other sensitive information.
4. Run `npm test` and confirm that the native build, hooks, quota collection, uninstall, and wrapper tests pass.
5. Update `README.md` and `CHANGELOG.md` for user-visible behavior changes.

For a substantial feature, open a GitHub Issue before sending a Pull Request so the
scope can be agreed on first.

## Build and test cache

`npm run build` and `npm test` share object files and linked binaries under
`.build/clang-cache/cc-pets`. Changes to sources, project headers, compiler flags,
the toolchain, or SDK invalidate the cache; temporary output paths do not.
Empty-resource builds, normal builds, and installation checks still refresh resources
and signatures. Every test runs each time; passing results are never cached.
Logs show compilation progress, compiled/reused counts, test phases, and elapsed time.
Executables are staged on the destination filesystem, ad-hoc signed and verified, then
atomically renamed into place. This also applies when the cache is disabled; executable
files must not be overwritten in place on macOS. Builds check that the resulting CLI can
run `--version`, and early test failures report their phase, location, and exit status.

The test runner assigns a fresh `CC_PETS_PREFERENCES_DOMAIN` on every run. Changing
`HOME` alone does not isolate macOS `CFPreferences`. Launch protection defaults to off
in this domain, so wrapper and shim tests do not depend on your VPN or live exit probes.

Use `CC_PETS_NO_BUILD_CACHE=1 npm run build` or `CC_PETS_NO_BUILD_CACHE=1 npm test`
to bypass the cache and compile with the original clang command. This does not read
or write this cache. The existing `cc-pets clean` command removes these artifacts
along with the application's other caches.

## Signing the npm release

The release Mac needs the `CC Pets Release` identity and its private key in Keychain. `release-signing.sha1` pins the public certificate. Keep a password-protected backup of the identity.

Run `npm pack` to test, build and sign the universal app and CLI. Each release embeds the same signed `Resources/RemoteHelper/cc-pets-remote` in the app. Its SHA-256 is pinned in `Resources/RemoteHelper/sha256`. Both the CLI and the app launch that helper; Keychain authorizes its code hash separately from the app version. Source installations keep the matching development helper in `.cc-pets-remote` beside the installed app. Keep this directory with the app if moving it. Development helpers are bound to their host builds and may require fresh authorization.

Slack is the first provider. Add future providers to the same helper and keep each provider’s Keychain items separate. To ship a change to the helper itself, run `zsh scripts/build-remote-helper.zsh --publisher Resources/RemoteHelper/cc-pets-remote` on the signing Mac. Review the new binary and digest together. Replacing this artifact may require users to grant access again. Keep it unchanged for ordinary app updates. On migration, test the existing saved credentials through Remote Connections, authorize both items if prompted and verify silent access after a second upgrade.

Run `zsh tests/remote-helper-upgrade.zsh` on a Mac with Keychain Services to verify this boundary. It uses a disposable file keychain, suppresses system prompts, and mocks the Slack network requests. Two distinct clients reuse the same helper; a changed helper must be denied.

## Branch and release policy

Develop, test, and prepare preview releases on `publish`. Preview releases must be
marked as GitHub prereleases and use a prerelease version such as `2.2.1-rc.1`.
Install preview builds explicitly; the automatic updater accepts stable versions only.
`main` is reserved for stable releases, including the stable GitHub Release and tag.
Complete implementation, documentation, screenshots, and validation on `publish`
before submitting to `main`; repeat integration checks there before a stable release.
The latest stable GitHub release is **v2.6.0**, covering HD ByteMochi, pet discovery and Pet Studio, Antigravity CLI and App tracking, CC Bridge messaging and file transfers across Macs via Slack, and crash and terminal-jump fixes.
See [release status](docs/release-status.md) for validation and handoff details.

## Localization

UI text is written in English in the source, and that text is the key into every
other language's table:

- Objective-C: wrap user-visible strings in `L(@"…")` (`Sources/CCPets/Support/CCPetsL10n.h`).
  Use `%1$@` / `%2$@` when a translation needs a different argument order. Command-line
  output can instead use `{name}` placeholders filled by `CCPetsInterpolate(L(@"…"), @{…})`.
- zsh: use `cc_pets_t "…" name="$value"` from `scripts/i18n.zsh`, which looks the text up
  through the native `cc-pets --localize`. The text must be a literal; put variables in
  `{name}` placeholders, never directly in the text.

The app, the command-line tools and the zsh scripts share one table per language:
`Resources/<language>.lproj/Localizable.strings`.

When you add or change an English string, update its key in every table.
`node tests/check-l10n.mjs` (also part of `npm test`) reports missing, stale and
mismatched-placeholder entries for each language.

### Adding a language

Adding a language only adds files; no code changes are needed. For a language `xx`
(use the macOS identifier, such as `ja` or `zh-Hant`):

1. `Resources/xx.lproj/Localizable.strings`: copy the `zh-Hans` table and translate
   each value. Set the two metadata entries: `"Language Name"` (the name shown in the
   **Language** menu, written in that language) and `"Release Notes Section"` (the
   heading of that language's section in GitHub release notes; separate alternatives
   with `|`).
2. `Resources/xx.lproj/InfoPlist.strings`: translate `NSAppleEventsUsageDescription`.
3. Optional: `Resources/phrases.default.xx.txt` with default pet lines, translated from
   `phrases.default.en.txt`. Without it the pet falls back to the English lines.

`node tests/check-l10n.mjs --missing xx` lists the keys still to translate. The app
discovers languages from the `.lproj` directories, `build.sh` writes
`CFBundleLocalizations` from them, and `package.json` already includes them by pattern.

### GitHub Release notes

Every GitHub Release body must keep each language in its own section. Use the exact
headings `## English` and `## 简体中文`, followed by that language's top-level bullet
highlights. The updater reads only the section whose heading exactly matches the
current UI language; it never falls back to the full body or another language. If the
matching section is missing, the update dialog shows no highlights and does not guess
from other text. Keep the English and Simplified Chinese bullets semantically aligned.

Write the body in `docs/release-notes-vX.Y.Z.md`, commit it before creating the tag,
and publish with `gh release create vX.Y.Z --notes-file docs/release-notes-vX.Y.Z.md`.
The updater reads this file from the tag (raw.githubusercontent.com, then jsDelivr)
and only falls back to the rate-limited GitHub Release API, so editing the Release on
GitHub afterwards does not change the in-app highlights.

For every release, update `package.json`, both READMEs, both changelogs, the cover
version, and `docs/release-status.md` together. Move shipped changes from
`Unreleased` into the dated version section and preserve historical entries and
release notes. Keep exactly three top-level highlights per language, each at most
50 characters; use prose for additional detail and link to the matching tagged
changelog. Verify the final body with the app's release-note parser before tagging,
and publish that committed file without regenerating the body on GitHub.

## Asset requirements

- Use PNG or WebP with a transparent background.
- The built-in ByteMochi pack lives in `Sources/CCPets/Resources/ByteMochi/`.
  Its `3072×3744` sheet uses an `8×9` grid of `384×416` cells. Standard external Codex/PetDex assets support
  `spriteVersionNumber` v1 (`1536×1872`, `8×9`) and v2 (`1536×2288`, `8×11`),
  with `192×208` cells.
- The nine standard animation rows contain `6/8/8/4/5/8/6/6/6` frames. Keep unused cells transparent.
  ByteMochi uses the last four cells of the fourth row for its celebration animation.
- State the asset author, source, and license in the Pull Request.
