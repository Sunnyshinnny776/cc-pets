#!/bin/zsh
set -eu

root=${0:A:h:h}
if [[ ! -f "$root/release-signing.sha1" ]]; then
  print -u2 "Set the publisher certificate fingerprint in release-signing.sha1 (see CONTRIBUTING.md)."
  exit 1
fi
identity="$(<"$root/release-signing.sha1")"
if [[ ! "$identity" =~ '^[[:xdigit:]]{40}$' ]]; then
  print -u2 "Expected a 40-digit certificate fingerprint in release-signing.sha1."
  exit 1
fi
mkdir -p "$root/.build"
stage="$(mktemp -d "$root/.build/package.XXXXXX")"
runtime="$stage/runtime"
destination="$root/.build/npm-runtime"
cleanup() {
  if [[ -d "$stage/previous" && ! -e "$destination" ]]; then
    mv "$stage/previous" "$destination" || return 1
  fi
  rm -rf -- "$stage"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# Build from an empty output directory to keep old resources and developer
# artifacts out of the package. Only the two production entry points are signed.
unset CC_PETS_RESOURCE_DIR
"$root/scripts/build.sh" --universal "$runtime"
# Both launch paths need the complete built-in pet, including its layered idle and clips.
for dest in "$runtime" "$runtime/CC Pets.app/Contents/Resources"; do
  for rel in VERSION SKILL.md agents/openai.yaml scripts/studio.py references/{hd-clips,gestures}.md; do
    cmp "$root/skills/cc-pets-studio/$rel" "$dest/Skills/cc-pets-studio/$rel"
  done
  for asset in "$root"/Sources/CCPets/Resources/ByteMochi/*.(webp|png|json)(.); do
    cmp "$asset" "$dest/BundledPets/ByteMochi/${asset:t}"
  done
done
# npm always drops .DS_Store from the tarball. Remove it before signing so neither
# the app seal nor SHA256SUMS lists a file that customers never receive.
/usr/bin/find "$runtime" -name .DS_Store -type f -delete
identifier=com.universewang.cc-pets
requirement="identifier \"$identifier\" and certificate leaf = H\"$identity\""
for target in "$runtime/cc-pets" "$runtime/CC Pets.app"; do
  /usr/bin/codesign --force --options runtime --entitlements "$root/scripts/release-entitlements.plist" \
    --sign "$identity" --identifier "$identifier" -r="designated => $requirement" "$target"
  /usr/bin/codesign --verify --strict --all-architectures -R="$requirement" "$target"
done
helper="$runtime/CC Pets.app/Contents/Helpers/cc-pets-remote"
/usr/bin/codesign --verify --strict --all-architectures -R="identifier \"com.universewang.cc-pets.remote-helper\" and certificate leaf = H\"$identity\"" "$helper"
# Exercise mutual compatibility with this host before shipping. Help does not
# start a connection or access Keychain.
"$runtime/cc-pets" bridge slack --help >/dev/null
"$runtime/CC Pets.app/Contents/MacOS/cc-pets" bridge slack --help >/dev/null
for executable in "$runtime/cc-pets" "$runtime/CC Pets.app/Contents/MacOS/cc-pets" "$helper"; do
  architectures=( $(/usr/bin/lipo -archs "$executable") )
  if [[ ${architectures[(Ie)arm64]} == 0 || ${architectures[(Ie)x86_64]} == 0 ]]; then
    print -u2 "Incomplete universal binary: $executable (${architectures[*]})"
    exit 1
  fi
done
# Anchor installed bytes to the verified release in the npm tarball. This also
# works on customers' Macs without adding the publisher's root to their keychain.
(
  cd "$runtime"
  /usr/bin/find . -type f -exec /usr/bin/shasum -a 256 -- {} + > "$stage/checksums"
)
mv "$stage/checksums" "$runtime/SHA256SUMS"
/bin/zsh "$root/scripts/verify-release.zsh" "$runtime"
if [[ -e "$destination" ]]; then
  mv "$destination" "$stage/previous"
fi
mv "$runtime" "$destination"
