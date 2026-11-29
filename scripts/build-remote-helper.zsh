#!/bin/zsh
# Explicit publisher build, or a checkout-only helper pinned to the just-built hosts.
set -eu
root=${0:A:h:h}
mode=${1:?expected --publisher or --development}
output=${2:?missing output path}
mkdir -p "${output:h}"
stage="$(mktemp -d "${output:h}/.remote-helper.XXXXXX")"
trap 'rm -rf -- "$stage"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
pin="$(<"$root/release-signing.sha1")"
case "$mode" in
  --publisher)
    signer="$pin"
    arches=(-arch arm64 -arch x86_64)
    caller="identifier \"com.universewang.cc-pets\" and certificate leaf = H\"$pin\""
    defines=(-DCC_PETS_REMOTE_PUBLISHER=1)
    ;;
  --development)
    signer=-
    arches=()
    defines=()
    callers=()
    host_hashes=()
    for target in "${output:h}/cc-pets" "${output:h}/CC Pets.app"; do
      hash="$(/usr/bin/codesign -dv --verbose=4 "$target" 2>&1 | /usr/bin/sed -n 's/^CDHash=//p')"
      [[ "$hash" =~ '^[[:xdigit:]]{40}$' ]] || exit 1
      host_hashes+=("$hash")
      callers+=("cdhash H\"$hash\"")
    done
    caller="${(j: or :)callers}"
    ;;
  *) exit 2 ;;
esac
src="$root/Sources/CCPets"
headers=("$src"/**/*.h(N))
includes=(-I${^${(u)headers:h}})
sources=("$root/Sources/RemoteHelper/main.m"
    "$src"/Bridge/CCPets{Bridge,BridgeStore,BridgeCore,BridgeRemote,BridgeAttachments,BridgeSlack,BridgeSlackFiles,SlackConfiguration}.m
    "$src"/Integrations/CCPets{Profiles,CLISupport}.m
    "$src"/Support/CCPets{L10n,JSON,Paths}.m)
# Cache objects as for the app, independently of its version. ld only keeps
# routines reachable from the Slack entry point.
PROJECT_DIR="$root"
source "$root/scripts/compile-cached.zsh"
cc_pets_compile "${arches[@]}" -fobjc-arc -mmacosx-version-min=13.0 -Os -Wall -Wextra -Wno-unused-parameter \
    "-DCC_PETS_REMOTE_PARENT_REQUIREMENT=\"${caller//\"/\\\"}\"" "${defines[@]}" "${includes[@]}" \
    -Wl,-dead_strip -framework Foundation -framework Security -framework IOKit -framework Cocoa \
    "${sources[@]}" -o "$stage/cc-pets-remote"
/usr/bin/codesign --force --options runtime --identifier com.universewang.cc-pets.remote-helper \
    --sign "$signer" "$stage/cc-pets-remote"
/usr/bin/codesign --verify --strict --all-architectures "$stage/cc-pets-remote"
if [[ "$mode" == --development ]]; then
  cdhash="$(/usr/bin/codesign -dv --verbose=4 "$stage/cc-pets-remote" 2>&1 | /usr/bin/sed -n 's/^CDHash=//p')"
  [[ "$cdhash" =~ '^[[:xdigit:]]{40}$' ]] || exit 1
  print -rn -- "$cdhash" > "$stage/cdhash"
  /usr/bin/openssl dgst -sha256 -sign "$root/.build/remote-dev-signing/key.pem" -out "$stage/cdhash.sig" "$stage/cdhash"
  source "$root/scripts/remote-dev-pair.zsh"
  for host_hash in "${host_hashes[@]}"; do
    cc_pets_install_dev_pair "$stage" "${output:h}/.cc-pets-remote/$host_hash"
  done
fi
mv -f "$stage/cc-pets-remote" "$output"
if [[ "$mode" == --publisher ]]; then
  /usr/bin/shasum -a 256 "$output" | /usr/bin/awk '{print $1}' > "$stage/sha256"
  mv -f "$stage/sha256" "${output:h}/sha256"
fi
