#!/bin/zsh
set -eu

SCRIPT_DIR="${0:A:h}"
PROJECT_DIR="${SCRIPT_DIR:h}"
source "${PROJECT_DIR}/scripts/i18n.zsh"
# Registry packages already contain the two signed executables. Every build/repair
# entry point comes through here, including installs with skipped lifecycle scripts.
if [[ ! -f "${PROJECT_DIR}/Sources/CCPets/App/main.m" ]]; then
  runtime="${PROJECT_DIR}/.build/release"
  packed="${PROJECT_DIR}/.build/npm-runtime"
  if [[ ! -d "$runtime" && -d "$packed" ]]; then
    # Expose the runtime at the existing hook path only after verification.
    # A concurrent first launch may already have completed the same rename.
    if /bin/zsh "${SCRIPT_DIR}/verify-release.zsh" "$packed" && mv "$packed" "$runtime"; then
      exit 0
    fi
  fi
  exec /bin/zsh "${SCRIPT_DIR}/verify-release.zsh" "$runtime"
fi
source "${PROJECT_DIR}/scripts/compile-cached.zsh"
BUILD_DIR="${PROJECT_DIR}/.build/release"
REMOTE_FLAGS=()
if [[ "${1:-}" == --universal ]]; then
  BUILD_DIR="${2:?missing release staging directory}"
  helper_asset="${PROJECT_DIR}/Resources/RemoteHelper/cc-pets-remote"
  helper_hash="$(<"${helper_asset:h}/sha256")"
  /usr/bin/shasum -a 256 --check --status <<< "$helper_hash  $helper_asset"
  child_hashes=()
  for arch in arm64 x86_64; do
    cdhash="$(/usr/bin/codesign -d --arch "$arch" --verbose=4 "$helper_asset" 2>&1 | /usr/bin/sed -n 's/^CDHash=//p')"
    [[ "$cdhash" =~ '^[[:xdigit:]]{40}$' ]] || exit 1
    child_hashes+=("cdhash H\"$cdhash\"")
  done
  child_requirement="${(j: or :)child_hashes}"
  REMOTE_FLAGS=(-arch arm64 -arch x86_64 "-DCC_PETS_REMOTE_RELEASE_HASH=\"$helper_hash\""
    "-DCC_PETS_REMOTE_CHILD_REQUIREMENT=\"${child_requirement//\"/\\\"}\"")
else
  # The helper can only pin the hosts after they are signed. A local build
  # key lets those hosts authenticate the resulting helper pin in return.
  key_dir="$PROJECT_DIR/.build/remote-dev-signing"
  mkdir -p -m 700 "$key_dir"
  dev_key="$key_dir/key.pem"
  if [[ ! -s "$dev_key" ]]; then
    (
      umask 077
      scratch="$(mktemp -d "$key_dir/.new.XXXXXX")"
      trap 'rm -rf -- "$scratch"' EXIT
      /usr/bin/openssl ecparam -name prime256v1 -genkey -noout -out "$scratch/key.pem"
      ln "$scratch/key.pem" "$dev_key" || [[ -s "$dev_key" ]]
    )
  fi
  dev_public="$(set -o pipefail; /usr/bin/openssl ec -in "$dev_key" -pubout -outform DER 2>/dev/null | tail -c 65 | /usr/bin/base64)"
  [[ ${#dev_public} == 88 ]] || exit 1
  REMOTE_FLAGS=("-DCC_PETS_REMOTE_DEV_PUBLIC_KEY=\"$dev_public\"")
fi
CACHE_DIR="${PROJECT_DIR}/.build/clang-cache"
APP_DIR="${BUILD_DIR}/CC Pets.app"
APP_MACOS_DIR="${APP_DIR}/Contents/MacOS"
APP_RESOURCES_DIR="${APP_DIR}/Contents/Resources"
RESOURCE_DIR="${CC_PETS_RESOURCE_DIR:-${PROJECT_DIR}/Sources/CCPets/Resources}"
PACKAGE_VERSION="$(/usr/bin/plutil -extract version raw -o - "${PROJECT_DIR}/package.json")"
mkdir -p "${BUILD_DIR}" "${CACHE_DIR}" "${APP_MACOS_DIR}" "${APP_RESOURCES_DIR}"

# 之前没有任何优化和告警选项：默认等于 -O0，且第一次开启 -Wall -Wextra 就抓到了
# 真实错误（atomic 属性只自定义了一半访问器）。CC_PETS_STRICT=1 时把告警升级为错误，
# 供 CI 使用，本地开发保持只警告。
WARNING_FLAGS=(-Wall -Wextra -Wno-unused-parameter)
if [[ "${CC_PETS_STRICT:-0}" == "1" ]]; then
  WARNING_FLAGS+=(-Werror)
fi

# 源码按模块分子目录存放：递归收集 .m 和 .c，并把每个含头文件的目录加进 -I，
# 这样 #import "CCPetsXxx.h" 不用写相对路径，文件挪目录也不用改这里。
SOURCES=("${PROJECT_DIR}"/Sources/CCPets/**/*.(m|c)(N))
# The host only reads non-secret configuration and connection status.
SOURCES=("${(@)SOURCES:#*/CCPetsBridgeSlack.m}")
SOURCES=("${(@)SOURCES:#*/CCPetsBridgeSlackFiles.m}")
HEADERS=("${PROJECT_DIR}"/Sources/CCPets/**/*.h(N))
INCLUDE_FLAGS=(-I${^${(u)HEADERS:h}})
if (( ${#SOURCES[@]} == 0 )); then
  print -u2 "$(cc_pets_t "Build failed: no .m source files found in Sources/CCPets.")"
  exit 1
fi

CLANG_MODULE_CACHE_PATH="${CACHE_DIR}" cc_pets_compile \
  -DCC_PETS_SLACK_CLIENT_ONLY=1 "${REMOTE_FLAGS[@]}" \
  -fobjc-arc \
  -fmodules-cache-path="${CACHE_DIR}" \
  -mmacosx-version-min=13.0 \
  -Os \
  "${WARNING_FLAGS[@]}" \
  "-DCC_PETS_VERSION=\"${PACKAGE_VERSION}\"" \
  "${INCLUDE_FLAGS[@]}" \
  -framework Cocoa \
  -framework CoreServices \
  -framework CoreText \
  -framework ImageIO \
  -framework Security -framework IOKit \
  -framework QuartzCore \
  -framework UserNotifications \
  -lsqlite3 -lcompression \
  "${SOURCES[@]}" \
  -o "${BUILD_DIR}/cc-pets"

find "${BUILD_DIR}" -maxdepth 1 -type f \( -name '*.webp' -o -name '*.png' \) -delete
find "${APP_MACOS_DIR}" -maxdepth 1 -type f \( -name '*.webp' -o -name '*.png' \) -delete
find "${APP_RESOURCES_DIR}" -maxdepth 1 -type f \( -name '*.webp' -o -name '*.png' \) -delete
SPRITES=("${RESOURCE_DIR}"/*.webp(N) "${RESOURCE_DIR}"/*.png(N))
if (( ${#SPRITES[@]} > 0 )); then
  cp "${SPRITES[@]}" "${BUILD_DIR}/"
  cp "${SPRITES[@]}" "${APP_RESOURCES_DIR}/"
fi
# 每只增强宠物保留独立目录，避免把动作条带和图层当成单独的宠物。
# 清理上一轮构建产物，切换到空素材目录时也不能残留旧包。
for dest in "$BUILD_DIR" "$APP_RESOURCES_DIR"; do
  rm -rf -- "$dest/BundledPets"
  for manifest in "$RESOURCE_DIR"/*/pet.json(N.); do
    pet_dir="${manifest:h}"
    target="$dest/BundledPets/${pet_dir:t}"
    mkdir -p "$target"
    cp "$manifest" "$pet_dir"/cc-pet.json(N.) "$pet_dir"/*.(webp|png)(N.) "$target/"
  done
done
# Studio 只随应用分发。安装到各客户端的操作由 AI 制作页显式触发。
studio_src="$PROJECT_DIR/skills/cc-pets-studio"
for dest in "$BUILD_DIR" "$APP_RESOURCES_DIR"; do
  studio="$dest/Skills/cc-pets-studio"
  rm -rf -- "$studio"
  for rel in VERSION SKILL.md agents/openai.yaml references/{hd-clips,gestures}.md; do
    mkdir -p "$studio/${rel:h}"
    cp "$studio_src/$rel" "$studio/$rel"
  done
done
# Agent 图标放独立目录，避免被当作宠物精灵图扫描；同时支持裸二进制与 App。
mkdir -p "${BUILD_DIR}/AgentIcons" "${APP_RESOURCES_DIR}/AgentIcons"
cp "${PROJECT_DIR}"/Resources/AgentIcons/* "${BUILD_DIR}/AgentIcons/"
cp "${PROJECT_DIR}"/Resources/AgentIcons/* "${APP_RESOURCES_DIR}/AgentIcons/"
# 离线 IDEA 插件和 VS Code 扩展随 App 和裸二进制分发；普通安装不需要 Java、Node 或 SDK。
mkdir -p "${BUILD_DIR}/IDEPlugins" "${APP_RESOURCES_DIR}/IDEPlugins"
for ide_plugin in cc-pets-terminal.zip cc-pets-terminal.vsix; do
  cp "${PROJECT_DIR}/Resources/IDEPlugins/${ide_plugin}" "${BUILD_DIR}/IDEPlugins/"
  cp "${PROJECT_DIR}/Resources/IDEPlugins/${ide_plugin}" "${APP_RESOURCES_DIR}/IDEPlugins/"
done
/usr/bin/ditto "${PROJECT_DIR}/Resources/ClaudeMarketplace" "${BUILD_DIR}/ClaudeMarketplace"
/usr/bin/ditto "${PROJECT_DIR}/Resources/ClaudeMarketplace" "${APP_RESOURCES_DIR}/ClaudeMarketplace"
# 默认台词。代码里不再留内置词库，这个文件就是默认台词的唯一来源，
# 首次启动时被拷到 ~/.cc-pets/phrases.txt。
# 裸二进制旁边也放一份：直接跑 .build/release/cc-pets 时没有 app bundle。
# 每种界面语言一份：phrases.default.<语言>.txt。加语言只加文件，这里按通配符全拷。
for PHRASES_FILE in "${PROJECT_DIR}"/Resources/phrases.default*.txt(N); do
  cp "${PHRASES_FILE}" "${APP_RESOURCES_DIR}/${PHRASES_FILE:t}"
  cp "${PHRASES_FILE}" "${BUILD_DIR}/${PHRASES_FILE:t}"
done
# 界面文案（各语言的 Localizable.strings，英文是源码原文不需要表）和 Info.plist 的本地化
# （各语言的 InfoPlist.strings）。有哪些 .lproj 就支持哪些语言，app 运行时同样按目录发现。
# 裸二进制旁边同样放一份，CCPetsL10n.m 会去可执行文件旁边找。
for LPROJ_DIR in "${PROJECT_DIR}"/Resources/*.lproj(N/); do
  rm -rf "${APP_RESOURCES_DIR}/${LPROJ_DIR:t}" "${BUILD_DIR}/${LPROJ_DIR:t}"
  cp -R "${LPROJ_DIR}" "${APP_RESOURCES_DIR}/${LPROJ_DIR:t}"
  cp -R "${LPROJ_DIR}" "${BUILD_DIR}/${LPROJ_DIR:t}"
done
cc_pets_publish_binary "${BUILD_DIR}/cc-pets" "${APP_MACOS_DIR}/cc-pets"
cp "${PROJECT_DIR}/THIRD_PARTY_NOTICES.md" "${APP_RESOURCES_DIR}/THIRD_PARTY_NOTICES.md"
rm -f "${APP_RESOURCES_DIR}/tomlc17-LICENSE.txt"
cp "${PROJECT_DIR}/Resources/Info.plist" "${APP_DIR}/Contents/Info.plist"
cp "${PROJECT_DIR}/Resources/AppIcon.icns" "${APP_RESOURCES_DIR}/AppIcon.icns"
/usr/libexec/PlistBuddy -c "Add :CFBundleShortVersionString string ${PACKAGE_VERSION}" "${APP_DIR}/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Add :CFBundleVersion string ${PACKAGE_VERSION}" "${APP_DIR}/Contents/Info.plist"
# 支持的语言按 Resources 下的 .lproj 目录生成，加语言不用改 Info.plist 模板。
/usr/libexec/PlistBuddy -c "Add :CFBundleLocalizations array" "${APP_DIR}/Contents/Info.plist"
LOCALIZATIONS=(en "${PROJECT_DIR}"/Resources/*.lproj(N/:t:r))
for LOCALIZATION in ${(u)LOCALIZATIONS}; do
  /usr/libexec/PlistBuddy -c "Add :CFBundleLocalizations: string ${LOCALIZATION}" \
    "${APP_DIR}/Contents/Info.plist"
done
if [[ "${1:-}" == --universal ]]; then
  mkdir -p "${APP_DIR}/Contents/Helpers"
  /usr/bin/ditto "$helper_asset" "${APP_DIR}/Contents/Helpers/cc-pets-remote"
fi
/usr/bin/codesign --force --sign - "${APP_DIR}" >/dev/null
/usr/bin/codesign --verify --strict "${APP_DIR}"
if [[ "${1:-}" != --universal ]]; then
  /bin/zsh "${SCRIPT_DIR}/build-remote-helper.zsh" --development "${BUILD_DIR}/cc-pets-remote"
fi
# 磁盘签名可验证不等于能执行；被系统以 SIGKILL 拒绝时不能仍然报告构建成功。
BUILT_VERSION="$("${BUILD_DIR}/cc-pets" --version)" || {
  print -u2 -- '[build] cc-pets could not execute --version after signing.'
  exit 1
}
if [[ "${BUILT_VERSION}" != "cc-pets ${PACKAGE_VERSION}" ]]; then
  print -u2 -- "[build] Unexpected executable version: ${BUILT_VERSION}"
  exit 1
fi
print "$(cc_pets_t "Built: {buildDir}/cc-pets" buildDir="${BUILD_DIR}")"
print "$(cc_pets_t "App bundle ready: {appDir}" appDir="${APP_DIR}")"
