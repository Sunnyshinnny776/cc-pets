#!/bin/zsh
set -eu
source "${0:A:h}/i18n.zsh"

APPLICATIONS_DIR="${CC_PETS_APPLICATIONS_DIR:-${HOME}/Applications}"
TARGET_APP="${APPLICATIONS_DIR}/CC Pets.app"
TARGET_EXECUTABLE="${TARGET_APP}/Contents/MacOS/cc-pets"

if [[ -e "${TARGET_APP}" ]]; then
  BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' \
    "${TARGET_APP}/Contents/Info.plist" 2>/dev/null || true)"
  if [[ "${BUNDLE_ID}" != "com.universewang.cc-pets" ]]; then
    print -u2 "$(cc_pets_t "Refusing to delete: {targetApp} isn't the CC Pets app (bundle ID mismatch)." targetApp="${TARGET_APP}")"
    exit 2
  fi
fi

if [[ "${CC_PETS_SKIP_APP_STOP:-0}" != "1" ]] && pgrep -f "${TARGET_EXECUTABLE}" >/dev/null 2>&1; then
  pkill -f "${TARGET_EXECUTABLE}" || true
fi

if [[ -e "${TARGET_APP}" ]]; then
  dev_hash=""
  if [[ ! -e "$TARGET_APP/Contents/Helpers/cc-pets-remote" ]]; then
    dev_hash="$(/usr/bin/codesign -dv --verbose=4 "$TARGET_APP" 2>&1 | /usr/bin/sed -n 's/^CDHash=//p')"
  fi
  rm -rf "${TARGET_APP}"
  pair_root="$APPLICATIONS_DIR/.cc-pets-remote"
  if [[ "$dev_hash" =~ '^[[:xdigit:]]{40}$' && ! -L "$pair_root" && -L "$pair_root/$dev_hash/current" ]]; then
    rm -rf -- "$pair_root/$dev_hash"
    rmdir "$pair_root" 2>/dev/null || true
  fi
  print "$(cc_pets_t "App removed: {targetApp}" targetApp="${TARGET_APP}")"
else
  print "$(cc_pets_t "App not installed: {targetApp}" targetApp="${TARGET_APP}")"
fi
