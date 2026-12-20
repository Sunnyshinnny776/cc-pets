#!/bin/zsh
set -eu

SCRIPT_DIR="${0:A:h}"
PROJECT_DIR="${SCRIPT_DIR:h}"
source "${PROJECT_DIR}/scripts/i18n.zsh"
SOURCE_APP="${PROJECT_DIR}/.build/release/CC Pets.app"
APPLICATIONS_DIR="${CC_PETS_APPLICATIONS_DIR:-${HOME}/Applications}"
TARGET_APP="${APPLICATIONS_DIR}/CC Pets.app"

if [[ ! -d "${SOURCE_APP}" ]]; then
  "${PROJECT_DIR}/scripts/build.sh" >/dev/null
fi

mkdir -p "${APPLICATIONS_DIR}"
STAGING_DIR="$(mktemp -d "${APPLICATIONS_DIR}/.cc-pets-install.XXXXXX")"
STAGING_APP="${STAGING_DIR}/CC Pets.app"
BACKUP_APP="${STAGING_DIR}/previous.app"

cleanup() {
  rm -rf "${STAGING_DIR}"
}
trap cleanup EXIT

/usr/bin/ditto "${SOURCE_APP}" "${STAGING_APP}"
# The source-built helper pins the already signed app, so it lives beside
# that sealed bundle. Install its own pair before making the app visible.
if [[ ! -f "${STAGING_APP}/Contents/Helpers/cc-pets-remote" ]]; then
  hash="$(/usr/bin/codesign -dv --verbose=4 "$STAGING_APP" 2>&1 | /usr/bin/sed -n 's/^CDHash=//p')"
  [[ "$hash" =~ '^[[:xdigit:]]{40}$' ]] || exit 1
  pair=".cc-pets-remote/$hash"
  source "$SCRIPT_DIR/remote-dev-pair.zsh"
  cc_pets_install_dev_pair "${SOURCE_APP:h}/$pair/current" "$STAGING_DIR/$pair"
  env -u SLACK_APP_TOKEN -u SLACK_BOT_TOKEN "$STAGING_APP/Contents/MacOS/cc-pets" bridge slack --help >/dev/null
  cc_pets_install_dev_pair "$STAGING_DIR/$pair/current" "$APPLICATIONS_DIR/$pair"
fi
if [[ -e "${TARGET_APP}" ]]; then
  mv "${TARGET_APP}" "${BACKUP_APP}"
fi
if ! mv "${STAGING_APP}" "${TARGET_APP}"; then
  if [[ -e "${BACKUP_APP}" ]]; then
    mv "${BACKUP_APP}" "${TARGET_APP}"
  fi
  print -u2 "$(cc_pets_t "Failed to install CC Pets.app; the existing app was kept.")"
  exit 1
fi

# 在安装进程里一次性解码默认精灵图，缓存不可写时桌宠仍能直接加载原图。
if [[ -f "$TARGET_APP/Contents/Resources/BundledPets/ByteMochi/spritesheet.webp" ]]; then
  "$TARGET_APP/Contents/MacOS/cc-pets" --prepare-bundled-frames || true
fi

# 装进去的 App 是拷贝，自己找不到 npm 包在哪；留个记号让诊断页能对上包的版本和 hook 路径。
APP_SUPPORT_DIR="${CC_PETS_APPLICATION_SUPPORT_DIR:-${HOME}/Library/Application Support/CC Pets}"
if [[ ! -f "${APP_SUPPORT_DIR}/package-dir" || "$(<"${APP_SUPPORT_DIR}/package-dir")" != "${PROJECT_DIR}" ]]; then
  mkdir -p "${APP_SUPPORT_DIR}" && print -r -- "${PROJECT_DIR}" > "${APP_SUPPORT_DIR}/package-dir" || true
fi

print "$(cc_pets_t "App installed: {targetApp}" targetApp="${TARGET_APP}")"
