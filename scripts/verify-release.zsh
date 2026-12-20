#!/bin/zsh
set -eu

root=${0:A:h:h}
runtime=${1:?missing runtime directory}
cd "$runtime"
if [[ ! -s SHA256SUMS ]]; then
  print -u2 "Missing signed release contents. Reinstall CC Pets from the published npm package."
  exit 1
fi
if ! /usr/bin/shasum -a 256 -c --strict --quiet SHA256SUMS; then
  print -u2 "CC Pets runtime integrity check failed. Reinstall the published npm package."
  exit 1
fi
app="./CC Pets.app"
version="$(/usr/bin/plutil -extract version raw -o - "$root/package.json")"
app_version="$(/usr/bin/plutil -extract CFBundleVersion raw -o - "$app/Contents/Info.plist")"
if [[ "$app_version" != "$version" || "$(./cc-pets --version)" != "cc-pets $version" ]]; then
  print -u2 "Signed CC Pets runtime does not match package version $version."
  exit 1
fi
