#!/bin/zsh
set -eu
root=${0:A:h:h}
area="$(mktemp -d /tmp/cc-pets-helper-upgrade.XXXXXX)"
export CC_PETS_HOME="$area/home" CC_PETS_STATE_DIR="$area/state"
export CC_PETS_FIXTURE_KEYCHAIN="$area/fixture.keychain-db"
cleanup() {
  if [[ -f "$CC_PETS_FIXTURE_KEYCHAIN" ]]; then /usr/bin/security delete-keychain "$CC_PETS_FIXTURE_KEYCHAIN"; fi
  rm -rf -- "$area"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
mkdir -p "$CC_PETS_HOME"
security create-keychain -p temporary "$CC_PETS_FIXTURE_KEYCHAIN"
security unlock-keychain -p temporary "$CC_PETS_FIXTURE_KEYCHAIN"
src="$root/Sources/CCPets"
headers=("$src"/**/*.h(N))
flags=(-I${^${(u)headers:h}} -fobjc-arc -Os -mmacosx-version-min=13.0 -Wl,-dead_strip
    -framework Cocoa -framework Security -framework IOKit -Wno-deprecated-declarations)
fixture="$root/tests/remote-helper-upgrade-fixture.m"
callers=()
for version in 1 2; do
  mkdir -p "$area/runtime-$version"
  clang "${flags[@]}" "-DTEST_CLIENT_VERSION=$version" "-DCC_PETS_REMOTE_DEV_HELPER=\"$area/runtime-$version/cc-pets-remote\"" \
    '-DCC_PETS_REMOTE_CHILD_REQUIREMENT="identifier \"com.universewang.cc-pets.slack-test\" or identifier \"com.universewang.cc-pets.slack-negative\""' \
    "$fixture" "$src/Bridge/CCPetsRemoteService.m" "$src/Support/CCPetsL10n.m" \
    "$src/Integrations/CCPetsCLISupport.m" -o "$area/client-$version"
  codesign -fs - "$area/client-$version"
  hash="$(codesign -dv --verbose=4 "$area/client-$version" 2>&1 | sed -n 's/^CDHash=//p')"
  callers+=("cdhash H\"$hash\"")
done
[[ ${callers[1]} != ${callers[2]} ]]
caller="${(j: or :)callers}"
clang "${flags[@]}" "-DCC_PETS_REMOTE_PARENT_REQUIREMENT=\"${caller//\"/\\\"}\"" \
  "$root/Sources/RemoteHelper/main.m" "$fixture" \
  "$src"/Bridge/CCPets{Bridge,BridgeStore,BridgeCore,BridgeRemote,BridgeAttachments,BridgeSlack,BridgeSlackFiles,SlackConfiguration}.m \
  "$src"/Integrations/CCPets{Profiles,CLISupport}.m "$src"/Support/CCPets{L10n,JSON,Paths}.m -o "$area/cc-pets-remote"
codesign -fs - --options runtime -i com.universewang.cc-pets.slack-test "$area/cc-pets-remote"
for version in 1 2; do cp -p "$area/cc-pets-remote" "$area/runtime-$version/cc-pets-remote"; done
rc=0
"$area/client-1" unknown-provider || rc=$?
[[ $rc == 2 ]]
"$area/client-1" cancel
[[ ! -f "$CC_PETS_HOME/bridge-remote.json" ]]
"$area/client-1" create
cp "$CC_PETS_HOME/bridge-remote.json" "$area/first.json"
"$area/client-2" reuse
print -r -- '{}' > "$CC_PETS_HOME/bridge-enabled"
for mask in app bot app-bot; do
  (
    unset SLACK_APP_TOKEN SLACK_BOT_TOKEN
    if [[ "$mask" == *app* ]]; then export SLACK_APP_TOKEN=xapp-foreground; fi
    if [[ "$mask" == *bot* ]]; then export SLACK_BOT_TOKEN=xoxb-foreground; fi
    rc=0
    CC_PETS_FIXTURE_OVERRIDES="$mask" "$area/client-2" foreground > "$area/adapter.log" 2>&1 || rc=$?
    [[ $rc == 1 ]] && grep -Fq 'cc-bridge Slack: invalid_auth' "$area/adapter.log"
  )
done
# The CLI resolves its language file before the helper starts.
print -r -- zh-Hans > "$CC_PETS_HOME/language"
env -u CC_PETS_LANGUAGE LC_ALL=C CC_PETS_LOCALIZATION_DIR="$root/Resources" "$area/client-2" help 2>&1 | grep -q '用法：'
# A state root that is a regular file produces a storage exception before networking.
touch "$area/blocked-state"
rc=0
CC_PETS_STATE_DIR="$area/blocked-state" "$area/client-2" foreground > "$area/adapter.log" 2>&1 || rc=$?
[[ $rc == 1 ]]
grep -Fq 'blocked-state' "$area/adapter.log"
node -e 'const fs = require("node:fs"); const read = p => JSON.parse(fs.readFileSync(p, "utf8")); require("node:assert/strict").deepEqual(read(process.argv[1]), read(process.argv[2]))' "$area/first.json" "$CC_PETS_HOME/bridge-remote.json"
if "$area/cc-pets-remote" slack configure </dev/null; then exit 1; fi
# Same caller, different helper code identity: the real previously created ACL
# must refuse silent reads. Restore the original helper to remove its items.
cp -p "$area/cc-pets-remote" "$area/other"
codesign -fs - --options runtime -i com.universewang.cc-pets.slack-negative "$area/other"
mv "$area/other" "$area/runtime-2/cc-pets-remote"
"$area/client-2" expect-denied
cp -p "$area/cc-pets-remote" "$area/restored"
mv "$area/restored" "$area/runtime-2/cc-pets-remote"
"$area/client-2" remove
