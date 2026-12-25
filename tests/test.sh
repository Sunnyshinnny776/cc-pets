#!/bin/zsh
set -eu
setopt NO_BG_NICE

SCRIPT_DIR="${0:A:h}"
PROJECT_DIR="${SCRIPT_DIR:h}"
source "${PROJECT_DIR}/scripts/compile-cached.zsh"
TEST_STARTED=$SECONDS
print -u2 -- '[test] 开始完整测试（复用编译缓存，所有测试照常执行）'
TEST_PHASE='准备隔离环境'
TEST_PHASE_STARTED=$SECONDS
test_phase() {
  print -u2 -- "[test] ${TEST_PHASE}: $(( SECONDS - TEST_PHASE_STARTED ))s"
  TEST_PHASE="$1"
  TEST_PHASE_STARTED=$SECONDS
  print -u2 -- "[test] 开始：${TEST_PHASE}"
}
# 裸 [[ ... ]] 断言在 set -e 下会静默退出；保留失败码并报告阶段及调用位置。
TRAPZERR() {
  local failure_status=$?
  print -u2 -- "[test] 失败：${TEST_PHASE}；位置 ${funcfiletrace[1]:-unknown}；退出码 ${failure_status}"
  return "${failure_status}"
}
typeset -a TEST_EXTRA_TEMP_DIRS=()

cleanup_test_temp_dirs() {
  local parameter_name cleanup_path
  for parameter_name in ${(k)parameters}; do
    [[ "${parameter_name}" == *_TMP || "${parameter_name}" == *_TMP_DIR ]] || continue
    [[ "${parameters[$parameter_name]}" == *array* ]] && continue
    cleanup_path="${(P)parameter_name}"
    if [[ -d "${cleanup_path}" &&
          ("${cleanup_path}" == /tmp/cc-pets-* || "${cleanup_path}" == /private/tmp/cc-pets-*) ]]; then
      /bin/rm -rf -- "${cleanup_path}"
    fi
  done
  for cleanup_path in "${TEST_EXTRA_TEMP_DIRS[@]}"; do
    if [[ -d "${cleanup_path}" &&
          ("${cleanup_path}" == /tmp/cc-pets-* || "${cleanup_path}" == /private/tmp/cc-pets-*) ]]; then
      /bin/rm -rf -- "${cleanup_path}"
    fi
  done
}
trap cleanup_test_temp_dirs EXIT

# 测试跑包装脚本和 hook，它们都会写事件/状态文件。凡是忘了给 CC_PETS_STATE_DIR 的地方，
# 都会写进用户真实的事件流里，把正在运行的桌宠打回“正在启动”。这里记下基线偏移，
# 收尾时只检查新增的那一段。
#
# 判据是行内的 testMark 而不是文件大小：这台机器上随时可能有真实的 Claude / Codex 会话
# 在写同一个文件（开发时几乎总有），按大小判会把它们的写入算到测试头上，npm publish
# 撞上就会莫名其妙失败。标记由 CC_PETS_TEST_MARK 注入，测试起的每个子进程都带着它，
# 漏设 CC_PETS_STATE_DIR 的用例照样会被抓到。
export CC_PETS_TEST_MARK="test-$$"
# CFPreferences 按当前 macOS 用户读取，不受下面的临时 HOME 隔离影响。
# 每轮使用全新的偏好域，不继承开发者的启动保护开关，也不复用旧测试的设置。
# 未设置的启动保护默认关闭，包装器 / shim 测试因此不依赖 VPN 或真实网络。
export CC_PETS_PREFERENCES_DOMAIN="com.universewang.cc-pets.tests.$(/usr/bin/uuidgen)"
# 界面语言固定为中文：断言都按中文写，不能随开发机的系统语言变。
# 源码里是英文原文，中文要查 Resources/zh-Hans.lproj 的表；harness 是单独编译的、没有
# app bundle，所以统一指过去。英文输出由下面的多语言测试单独覆盖。
export CC_PETS_LANGUAGE=zh-Hans
export CC_PETS_LOCALIZATION_DIR="${PROJECT_DIR}/Resources"
# 在 Claude Code 会话里跑测试时会继承会话级的 CLAUDE_CONFIG_DIR。记录端按它选额度文件，
# 桌宠端只认默认目录，两边对不上就读不到用例写的额度窗口。需要它的用例各自在命令前设置。
unset CLAUDE_CONFIG_DIR
# 包装脚本和 Hook 命令会给会话注入账号身份，测试里的事件和 Bridge 会话不能沾上开发者自己的账号。
unset CC_PETS_PROFILE_ID CC_PETS_PROFILE_NAME CC_PETS_PROFILE_HOME

# 额度快照的 resets_at 必须落在当前窗口里（见 CCPetsUsage.m 的 QuotaWindowLooksCurrent），
# 写死的时间戳一旦成为过去就会被合理地拒收，用例会在某天突然全红。统一按运行时刻算。
QUOTA_FUTURE_FIVE=$(( $(date +%s) + 3600 ))
QUOTA_FUTURE_WEEK=$(( $(date +%s) + 86400 ))
LIVE_EVENT_LOG="${${TMPDIR:-/tmp/}%/}/cc-pets-$(id -u)-agent-events.ndjson"
LIVE_EVENT_BASELINE=0
[[ -f "${LIVE_EVENT_LOG}" ]] && LIVE_EVENT_BASELINE="$(wc -c < "${LIVE_EVENT_LOG}")"

# 卸载逻辑在没有 CC_PETS_SHIM_DIR 时会回退到 ~/.cc-pets/shims，删掉里面指向
# bin/{codex,claude}-with-pet 的软链——开发机上那正是用户自己那份，删完 codex /
# claude 的桌宠集成就失效了。逐处补变量挡不住新增用例，所以在这里给全局兜底：
# 漏设的用例自动落到临时目录，需要独立目录的用例再就近覆盖。
SHIM_GUARD_TMP="$(mktemp -d /tmp/cc-pets-shim-guard.XXXXXX)"
export CC_PETS_SHIM_DIR="${SHIM_GUARD_TMP}/shims"
# 同理：卸载 / 安装流程会读写 ~/.cc-pets/bridge-enabled（CC Bridge 开关），开启过 CC Bridge 的开发机上
# 跑测试会把它删掉并去注销真实的 MCP 注册。统一指到临时目录。
export CC_PETS_HOME="${SHIM_GUARD_TMP}/home"

# 兜底本身失灵是最坏的情况，所以再记一份真实 shim 的快照，收尾比对。
LIVE_SHIM_DIR="${HOME}/.cc-pets/shims"
live_shim_snapshot() {
  local name entry snapshot=""
  if [[ ! -d "${LIVE_SHIM_DIR}" ]]; then
    print -r -- "absent"
    return
  fi
  for name in codex claude; do
    entry="${LIVE_SHIM_DIR}/${name}"
    if [[ -L "${entry}" ]]; then
      snapshot+="${name} -> $(readlink "${entry}")"$'\n'
    elif [[ -e "${entry}" ]]; then
      snapshot+="${name} present"$'\n'
    else
      snapshot+="${name} missing"$'\n'
    fi
  done
  print -r -- "${snapshot}"
}
LIVE_SHIM_BASELINE="$(live_shim_snapshot)"

# 安装 / 卸载 / profile 命令的隐式范围是 $HOME 下的官方 ~/.claude、~/.codex 和
# ~/.cc-pets/agent-profiles.json 里登记的 Home，CLAUDE_CONFIG_DIR / CODEX_HOME 挡不住。
# 漏设的用例会改到开发机上真实的 Hook，所以整份测试跑在一个空的假 HOME 里。
export HOME="${SHIM_GUARD_TMP}/user-home"
mkdir -p "${HOME}"
# 需要被当成官方 Home 的临时配置目录，挂到一个独立假 HOME 的 .claude / .codex 下。
agent_home_for() {
  local home="$(mktemp -d /tmp/cc-pets-agent-home.XXXXXX)"
  mkdir -p "$1" "$2"
  ln -s "$1" "${home}/.claude"
  ln -s "$2" "${home}/.codex"
  print -r -- "${home}"
}

# 数出 file 里 skip 字节之后、由本次测试写入的事件条数。
marked_event_count() {
  local file="$1" skip="$2" size=0
  [[ -f "${file}" ]] || { print 0; return }
  size="$(wc -c < "${file}")"
  (( size < skip )) && skip=0
  (( size > skip )) || { print 0; return }
  tail -c "+$(( skip + 1 ))" "${file}" | grep -c "\"testMark\":\"${CC_PETS_TEST_MARK}\"" || true
}

# main.m 已按模块拆分，源码级断言要覆盖 Sources/CCPets 下所有实现与头文件。
# 源码按模块分子目录存放：PET_SRC 按文件名查路径，PET_INCLUDE_FLAGS 覆盖所有含头文件的目录，
# 文件挪目录时这里的断言和 harness 编译命令都不用改。取值一律写 ${PET_SRC[名字]:?}，
# 文件名写错或文件被删会直接报错退出，而不是让 grep 拿空路径静默放过。
PET_SOURCE_DIR="${PROJECT_DIR}/Sources/CCPets"
PET_SOURCES=("${PET_SOURCE_DIR}"/**/*.(m|c|h)(N))
if (( ${#PET_SOURCES[@]} == 0 )); then
  print -u2 "找不到任何 Objective-C 源文件"
  exit 1
fi
typeset -A PET_SRC=()
for source_file in "${PET_SOURCES[@]}"; do
  if (( ${+PET_SRC[${source_file:t}]} )); then
    print -u2 "源文件重名：${PET_SRC[${source_file:t}]} 与 ${source_file}"
    exit 1
  fi
  PET_SRC[${source_file:t}]="${source_file}"
done
PET_INCLUDE_FLAGS=(-I${^${(u)${(M)PET_SOURCES:#*.h}:h}})
if /usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "${PROJECT_DIR}/Resources/Info.plist" >/dev/null 2>&1 || \
   /usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "${PROJECT_DIR}/Resources/Info.plist" >/dev/null 2>&1; then
  print -u2 "Info.plist 模板不应硬编码版本，版本必须来自 package.json"
  exit 1
fi
test_phase '构建、资源与发布包'
EMPTY_RESOURCE_TMP="$(mktemp -d /tmp/cc-pets-empty-resources-test.XXXXXX)"
CC_PETS_RESOURCE_DIR="${EMPTY_RESOURCE_TMP}" "${PROJECT_DIR}/scripts/build.sh" >/dev/null
[[ ! -e "${PROJECT_DIR}/.build/release/BundledPets" ]]
[[ ! -e "${PROJECT_DIR}/.build/release/CC Pets.app/Contents/Resources/BundledPets" ]]
if find "${PROJECT_DIR}/.build/release" \
  "${PROJECT_DIR}/.build/release/CC Pets.app/Contents/MacOS" \
  "${PROJECT_DIR}/.build/release/CC Pets.app/Contents/Resources" \
  -maxdepth 1 -type f \( -name '*.webp' -o -name '*.png' \) | grep -q .; then
  print -u2 "空素材构建仍残留精灵图"
  exit 1
fi
print "空素材目录构建测试通过"

# npm 包直接安装预构建产物，必须含签名资源，且不能走源码构建分支。
NPM_CACHE_TMP="$(mktemp -d /tmp/cc-pets-npm-cache-test.XXXXXX)"
PACK_LIST="$(cd "${PROJECT_DIR}" && env npm_config_cache="${NPM_CACHE_TMP}" \
  npm pack --dry-run --json --ignore-scripts 2>/dev/null)"
print -r -- "${PACK_LIST}" | node -e '
  const [pkg] = Object.values(JSON.parse(require("fs").readFileSync(0, "utf8")));
  const files = new Set(pkg.files.map(f => f.path));
  for (const path of ["release-signing.sha1", "scripts/build.sh", "scripts/verify-release.zsh",
                      "skills/cc-pets-studio/SKILL.md", "skills/cc-pets-studio/VERSION",
                      "skills/cc-pets-studio/agents/openai.yaml",
                      "skills/cc-pets-studio/references/hd-clips.md",
                      "skills/cc-pets-studio/references/gestures.md"]) {
    if (!files.has(path)) throw Error("Missing from npm package: " + path);
  }
  if (files.has("Sources/CCPets/App/main.m")) throw Error("npm package would compile on install");
  if ([...files].some(path => path.endsWith(".py"))) throw Error("Unexpected Python file in package");
  if (files.has(".build/release/cc-pets")) throw Error("npm package includes a development build");
'
for resource_file in "${PROJECT_DIR}"/Resources/*(N.) "${PROJECT_DIR}"/Resources/*.lproj/*(N.); do
  relative="${resource_file#${PROJECT_DIR}/}"
  if ! print -r -- "${PACK_LIST}" | grep -Fq "\"${relative}\""; then
    print -u2 "发布包缺少资源 ${relative}；检查 package.json 的 files 字段"
    exit 1
  fi
done
print "发布包运行文件完整性测试通过"
"${PROJECT_DIR}/scripts/build.sh"
[[ -x "${PROJECT_DIR}/.build/release/cc-pets" ]]
[[ -x "${PROJECT_DIR}/.build/release/cc-pets-remote" ]]
"${PROJECT_DIR}/.build/release/cc-pets" bridge slack --help >/dev/null
if "${PROJECT_DIR}/.build/release/cc-pets-remote" slack connect --help 2>/dev/null; then
  print -u2 "Slack helper accepted an unrelated parent"
  exit 1
fi
[[ -x "${PROJECT_DIR}/.build/release/CC Pets.app/Contents/MacOS/cc-pets" ]]
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleDisplayName' "${PROJECT_DIR}/.build/release/CC Pets.app/Contents/Info.plist")" == "CC Pets" ]]
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "${PROJECT_DIR}/.build/release/CC Pets.app/Contents/Info.plist")" == "com.universewang.cc-pets" ]]
PACKAGE_VERSION="$(node -p "require('${PROJECT_DIR}/package.json').version")"
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "${PROJECT_DIR}/.build/release/CC Pets.app/Contents/Info.plist")" == "${PACKAGE_VERSION}" ]]
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "${PROJECT_DIR}/.build/release/CC Pets.app/Contents/Info.plist")" == "${PACKAGE_VERSION}" ]]
[[ "$("${PROJECT_DIR}/.build/release/cc-pets" --version)" == "cc-pets ${PACKAGE_VERSION}" ]]
[[ "$("${PROJECT_DIR}/.build/release/cc-pets" -v)" == "cc-pets ${PACKAGE_VERSION}" ]]
[[ "$("${PROJECT_DIR}/.build/release/cc-pets" -version)" == "cc-pets ${PACKAGE_VERSION}" ]]
[[ "$("${PROJECT_DIR}/.build/release/cc-pets" --compare-versions 0.2.13 0.2.14)" == "-1" ]]
[[ "$("${PROJECT_DIR}/.build/release/cc-pets" --compare-versions 1.0.0 0.99.99)" == "1" ]]
[[ "$("${PROJECT_DIR}/.build/release/cc-pets" --compare-versions 0.2.13 0.2.13)" == "0" ]]
if "${PROJECT_DIR}/.build/release/cc-pets" --compare-versions latest 0.2.14 >/dev/null 2>&1; then
  print -u2 "非法版本号不应通过自动更新校验"
  exit 1
fi
if "${PROJECT_DIR}/.build/release/cc-pets" --compare-versions 01.0.0 1.0.0 >/dev/null 2>&1; then
  print -u2 "带前导零的版本号不应通过自动更新校验"
  exit 1
fi
/usr/bin/codesign --verify "${PROJECT_DIR}/.build/release/CC Pets.app"
print "CC Pets 应用包名称、版本命令与元数据测试通过"
print "自动更新版本比较测试通过"

# 总帮助只列面向用户的命令；拼错的双横线参数必须报错退出，而不是悄悄启动桌宠。
HELP_OUTPUT="$("${PROJECT_DIR}/bin/cc-pets" --help)"
[[ "${HELP_OUTPUT}" == *"cc-pets bridge"* && "${HELP_OUTPUT}" == *"cc-pets clean"* ]]
[[ "${HELP_OUTPUT}" != *"--claude-usage"* && "${HELP_OUTPUT}" != *"--hook"* ]]
[[ "$("${PROJECT_DIR}/bin/cc-pets" -h)" == "${HELP_OUTPUT}" ]]
UNKNOWN_FLAG_STATUS=0
UNKNOWN_FLAG_OUTPUT="$(CC_PETS_STATE_DIR="$(mktemp -d /tmp/cc-pets-unknown-flag.XXXXXX)" \
  "${PROJECT_DIR}/.build/release/cc-pets" --no-such-flag 2>&1)" || UNKNOWN_FLAG_STATUS=$?
if (( UNKNOWN_FLAG_STATUS != 2 )) || [[ "${UNKNOWN_FLAG_OUTPUT}" != *"未知参数：--no-such-flag"* ]]; then
  print -u2 "未知参数应以状态 2 报错，实际状态 ${UNKNOWN_FLAG_STATUS}：${UNKNOWN_FLAG_OUTPUT}"
  exit 1
fi
print "命令行帮助与未知参数拒绝测试通过"

APP_INSTALL_TMP="$(mktemp -d /tmp/cc-pets-app-install-test.XXXXXX)"
CC_PETS_APPLICATIONS_DIR="${APP_INSTALL_TMP}/Applications" "${PROJECT_DIR}/scripts/install-app.sh" >/dev/null
INSTALLED_APP="${APP_INSTALL_TMP}/Applications/CC Pets.app"
[[ -x "${INSTALLED_APP}/Contents/MacOS/cc-pets" ]]
[[ -s "${CC_PETS_HOME}/cache/frames/builtin.bin" ]]
installed_hash="$(/usr/bin/codesign -dv --verbose=4 "$INSTALLED_APP" 2>&1 | /usr/bin/sed -n 's/^CDHash=//p')"
installed_pair="${INSTALLED_APP:h}/.cc-pets-remote/$installed_hash"
[[ -x "$installed_pair/current/cc-pets-remote" ]]
env -u SLACK_BOT_TOKEN SLACK_APP_TOKEN=fixture "$INSTALLED_APP/Contents/MacOS/cc-pets" bridge slack --help >/dev/null
[[ -f "${INSTALLED_APP}/Contents/Resources/AppIcon.icns" ]]
if find "${INSTALLED_APP}/Contents/MacOS" -maxdepth 1 -type f \( -name '*.webp' -o -name '*.png' \) | grep -q .; then
  print -u2 "应用可执行目录不应包含精灵图"
  exit 1
fi
BUILTIN_PET_SRC="${PROJECT_DIR}/Sources/CCPets/Resources/ByteMochi"
for resource_root in "${PROJECT_DIR}/.build/release" "${INSTALLED_APP}/Contents/Resources"; do
  [[ ! -e "$resource_root/ByteMochi.webp" ]]
  [[ ! -e "$resource_root/Skills/cc-pets-studio/scripts" ]]
  for rel in VERSION SKILL.md agents/openai.yaml references/{hd-clips,gestures}.md; do
    cmp "$PROJECT_DIR/skills/cc-pets-studio/$rel" "$resource_root/Skills/cc-pets-studio/$rel"
  done
  for pet_file in "$BUILTIN_PET_SRC"/*.(webp|png|json)(.); do
    cmp "$pet_file" "$resource_root/BundledPets/ByteMochi/${pet_file:t}"
  done
done
for studio_client in .agents .codex .claude .gemini/antigravity-cli; do
  [[ ! -e "$HOME/$studio_client/skills/cc-pets-studio" ]]
done
CC_PETS_APPLICATIONS_DIR="${APP_INSTALL_TMP}/Applications" CC_PETS_SKIP_APP_STOP=1 \
  "${PROJECT_DIR}/scripts/uninstall-app.sh" >/dev/null
[[ ! -e "${INSTALLED_APP}" && ! -e "$installed_pair" ]]
print "用户级应用安装与显式卸载测试通过"

test_phase 'Studio 原生素材命令'
STUDIO_CLI_TMP="$(mktemp -d /tmp/cc-pets-studio-cli.XXXXXX)"
cc_pets_compile -fobjc-arc -mmacosx-version-min=13.0 "${PET_INCLUDE_FLAGS[@]}" \
  -framework Foundation -framework CoreGraphics -framework ImageIO \
  "$PROJECT_DIR/tests/studio-cli-harness.m" -o "$STUDIO_CLI_TMP/test"
[[ "$("$PROJECT_DIR/bin/cc-pets" studio --version)" == "cc-pets studio $(<"$PROJECT_DIR/skills/cc-pets-studio/VERSION")" ]]
"$STUDIO_CLI_TMP/test" "$PROJECT_DIR/.build/release/cc-pets" "$BUILTIN_PET_SRC" "$STUDIO_CLI_TMP"

UPDATER_TMP="$(mktemp -d /tmp/cc-pets-updater-test.XXXXXX)"
UPDATE_NODE_PATH="$(command -v node)"
UPDATE_NPM_PATH="${npm_execpath:-$(command -v npm)}"
CC_PETS_APPLICATION_SUPPORT_DIR="${UPDATER_TMP}" \
  CC_PETS_APPLICATIONS_DIR="${UPDATER_TMP}/Applications" \
  npm_node_execpath="${UPDATE_NODE_PATH}" npm_execpath="${UPDATE_NPM_PATH}" \
  "${PROJECT_DIR}/.build/release/cc-pets" --configure-updater
[[ "$(stat -f '%Lp' "${UPDATER_TMP}/updater.json")" == "600" ]]
node -e '
  const fs = require("fs");
  const config = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
  if (config.schemaVersion !== 2) process.exit(1);
  if (!config.nodePath.startsWith("/") || !config.npmCliPath.startsWith("/")) process.exit(1);
  if (config.appPath !== process.argv[2]) process.exit(1);
' "${UPDATER_TMP}/updater.json" "${UPDATER_TMP}/Applications/CC Pets.app"
RECORDED_NODE="$(node -p "require(process.argv[1]).nodePath" "${UPDATER_TMP}/updater.json")"
RECORDED_NPM_CLI="$(node -p "require(process.argv[1]).npmCliPath" "${UPDATER_TMP}/updater.json")"
[[ "$("${RECORDED_NODE}" "${RECORDED_NPM_CLI}" --version)" == <->.* ]]
mkdir -p "${UPDATER_TMP}/bin"
print -r -- '#!/bin/zsh
print -r -- "$@" > "${CC_PETS_RESTART_LOG}"' > "${UPDATER_TMP}/bin/open"
chmod +x "${UPDATER_TMP}/bin/open"
EXITED_PID=0
CC_PETS_OPEN_PATH="${UPDATER_TMP}/bin/open" CC_PETS_RESTART_LOG="${UPDATER_TMP}/restart.log" \
  "${PROJECT_DIR}/.build/release/cc-pets" --restart-after-pid "${EXITED_PID}" \
  "${UPDATER_TMP}/Applications/CC Pets.app" --managed
grep -Fq -- "-g ${UPDATER_TMP}/Applications/CC Pets.app --args --managed" "${UPDATER_TMP}/restart.log"
grep -q 'Check for Updates…' "${PET_SOURCES[@]}"
# 检查更新与关于收在「帮助」子菜单里；有新版本时顶层临时多一项「更新到 x.y.z…」，
# 由 AppDelegate 通过 pendingUpdateVersionRequested 告知（更新进行中返回 nil）。
grep -Fq 'NSMenuItem *helpItem = [menu addItemWithTitle:L(@"Help")' "${PET_SRC[PetView+Menu.m]:?}"
grep -Fq '[helpMenu addItemWithTitle:L(@"Check for Updates…")' "${PET_SRC[PetView+Menu.m]:?}"
grep -Fq '[helpMenu addItemWithTitle:L(@"About CC Pets")' "${PET_SRC[PetView+Menu.m]:?}"
grep -Fq 'L(@"Update to %@…")' "${PET_SRC[PetView+Menu.m]:?}"
grep -Fq 'return weakSelf.updating ? nil : weakSelf.pendingUpdateVersion;' "${PET_SRC[CCPetsAppDelegate.m]:?}"
grep -q 'https://registry.npmjs.org/cc-pets/latest' "${PET_SOURCES[@]}"
grep -Fq 'environment[@"PATH"] = [NSString stringWithFormat:@"%@:%@", nodeDirectory, existingPath]' \
  "${PET_SOURCES[@]}"
grep -Fq 'task.environment = environment' "${PET_SOURCES[@]}"
print "应用内自动更新配置与独立重启测试通过"

grep -q 'spriteVersionNumber' "${PET_SOURCES[@]}"
grep -q 'return version == 2 ? 11 : 9' "${PET_SOURCES[@]}"
grep -q 'self.sheet.size.height / self.spriteRowCount' "${PET_SOURCES[@]}"
if grep -q 'self.sheet.size.height / 9.0' "${PET_SOURCES[@]}"; then
  print -u2 "精灵图仍固定按 9 行切分"
  exit 1
fi
print "Codex spriteVersionNumber v1/v2 布局测试通过"

grep -q 'addGlobalMonitorForEventsMatchingMask:NSEventMaskMouseMoved' "${PET_SOURCES[@]}"
# 十六向是否可用改由能力位表达，行数判断只在这一处。断言跟着挪，守的还是同一件事：
# 十六向跟随按 11 行素材启用。
grep -q 'self.hasLookRows = self.spriteRowCount >= 11' "${PET_SOURCES[@]}"
grep -q '!self.hasLookRows' "${PET_SOURCES[@]}"
grep -q 'direction == self.lookDirection' "${PET_SOURCES[@]}"
grep -q 'self.rowIndex = 9 + direction / 8' "${PET_SOURCES[@]}"
grep -q 'self.frameIndex = direction % 8' "${PET_SOURCES[@]}"
print "Codex v2 十六向鼠标跟随配置测试通过"

grep -q 'NSMenuDelegate' "${PET_SOURCES[@]}"
grep -q 'willHighlightItem' "${PET_SOURCES[@]}"
grep -q 'sheet.size.height - cellHeight' "${PET_SOURCES[@]}"
grep -q 'petMenuPreviewPanel' "${PET_SOURCES[@]}"
grep -q 'NSUnionRect(menuGroupFrame, ancestorFrame)' "${PET_SOURCES[@]}"
if grep -q 'candidate.image = nil' "${PET_SOURCES[@]}"; then
  print -u2 "桌宠缩略图不应再修改菜单项图片，避免名称被挤压"
  exit 1
fi
print "桌宠切换菜单 1-1 帧侧边悬停预览配置测试通过"

# 这里刻意不读本机真实的 ~/.codex：机器上有没有 Codex 会话是环境决定的（CI runner 上
# 一条都没有），跟着环境走的断言只会在别人机器上红。空态和有数据两条路径分别用受控
# 目录钉住——这一段钉空态：没有任何会话时必须干净地报错并以非零退出，而不是打印半截
# 结果让调用方以为拿到了额度。
CODEX_EMPTY_TMP="$(mktemp -d /tmp/cc-pets-codex-empty-test.XXXXXX)"
if EMPTY_OUTPUT="$(CC_PETS_CODEX_HOME="${CODEX_EMPTY_TMP}" \
  "${PROJECT_DIR}/.build/release/cc-pets" --status 2>&1)"; then
  print -u2 "没有 Codex 会话时 --status 应当以非零退出，实际输出: ${EMPTY_OUTPUT}"
  exit 1
fi
[[ "${EMPTY_OUTPUT}" == *"Codex usage unavailable"* ]]
print "无 Codex 数据时的空态测试通过"

CODEX_USAGE_TMP="$(mktemp -d /tmp/cc-pets-codex-usage-test.XXXXXX)"
mkdir -p "${CODEX_USAGE_TMP}/sessions/2026/07/22"
print -r -- '{"type":"event_msg","payload":{"type":"token_count","rate_limits":{"primary":{"window_minutes":300,"used_percent":12.5},"secondary":{"window_minutes":10080,"used_percent":34.5}}}}' \
  > "${CODEX_USAGE_TMP}/sessions/2026/07/22/session.jsonl"
SYNTHETIC_OUTPUT="$(CC_PETS_CODEX_HOME="${CODEX_USAGE_TMP}" "${PROJECT_DIR}/.build/release/cc-pets" --status)"
[[ "${SYNTHETIC_OUTPUT}" == "five_hour=12.5% week=34.5%" ]]
grep -q '@interface CodexUsageReader' "${PET_SOURCES[@]}"
grep -q 'consumeIncrementalData' "${PET_SOURCES[@]}"
print "Codex 会话增量读取与解析测试通过"

test_phase '台词、素材、用量与动画'
PHRASES_TMP="$(mktemp -d /tmp/cc-pets-phrases-test.XXXXXX)"
cc_pets_compile -fobjc-arc -mmacosx-version-min=13.0 \
  "${PET_INCLUDE_FLAGS[@]}" -framework Foundation \
  "${PET_SRC[CCPetsPhrases.m]:?}" \
  "${PET_SRC[CCPetsL10n.m]:?}" \
  "${PROJECT_DIR}/tests/phrases-harness.m" \
  -o "${PHRASES_TMP}/phrases-test"
CC_PETS_PHRASES_FILE="${PHRASES_TMP}/speech.txt" \
  CC_PETS_PHRASES_PET_DIR="${PHRASES_TMP}/speech" \
  CC_PETS_PHRASES_DEFAULT_FILE="${PROJECT_DIR}/Resources/phrases.default.zh-Hans.txt" \
  "${PHRASES_TMP}/phrases-test"
rm -rf "${PHRASES_TMP}"
# 用户词条永远是数据，不是格式串。这条守着别让人图省事改成 stringWithFormat:。
if grep -q 'stringWithFormat:template' "${PET_SOURCES[@]}"; then
  print -u2 "用户词条不能交给 stringWithFormat:，一个 %@ 就会让桌宠崩溃"
  exit 1
fi
# 碎碎念的闸门必须是"agent 在不在干活"，不能退回"状态卡在不在"——状态卡只要客户端
# 活着就常驻，用它当闸门等于开着终端就永远不碎碎念（这个 bug 犯过一次）。
if ! grep -q 'if (\[self agentBusyForSpeech\]) return;' "${PET_SOURCES[@]}"; then
  print -u2 "considerIdleSpeech 必须用 agentBusyForSpeech 当闸门"
  exit 1
fi
if grep -q 'if (self.statusPanel.isVisible) return;' "${PET_SOURCES[@]}"; then
  print -u2 "碎碎念不能再以'状态卡可见'为由整段闭嘴"
  exit 1
fi
# 借走状态卡副行说完闲话必须还回去，否则副行会一直挂着闲话像卡死了。
grep -q 'restoreStatusDetail' "${PET_SOURCES[@]}"
# 频率四档要同时出现在档位表和主窗口设置页里，少一头就是"界面上能选但没效果"。
for freq in low normal high chatty; do
  if ! grep -q "\"${freq}\"" "${PET_SRC[CCPetsSettingsPage.m]:?}"; then
    print -u2 "设置页缺少碎碎念频率档位 ${freq}"
    exit 1
  fi
done
grep -q 'PetSpeechRateChatty' "${PET_SOURCES[@]}"
print "碎碎念闸门与频率档位测试通过"

# 台词文件是纯文本不是 JSON：普通用户写不了 JSON，且少个逗号整个文件静默失效。
grep -q 'speech.txt' "${PET_SOURCES[@]}"
if grep -q 'phrases.json' "${PET_SOURCES[@]}"; then
  print -u2 "台词文件应当是纯文本 speech.txt，不要退回 JSON"
  exit 1
fi
# 默认词库是打包的文本文件，不是代码里的字典。两份词库同时存在于运行期就必然要回答
# "以谁为准"，而那正是 merge/replace 让用户看不懂的根源。
# 源语言（英文）那份是兜底：哪种语言没配默认台词都会退到它。
if [[ ! -f "${PROJECT_DIR}/Resources/phrases.default.en.txt" ]]; then
  print -u2 "缺少默认词库 Resources/phrases.default.en.txt"
  exit 1
fi
if grep -q 'BuiltinPhrases' "${PET_SOURCES[@]}"; then
  print -u2 "代码里不应再有内置词库，默认台词只能来自 Resources/phrases.default.<语言>.txt"
  exit 1
fi
# 默认词库必须随 app 一起打包，否则用户装完一句话都不会说。
grep -q 'phrases.default\*.txt' "${PROJECT_DIR}/scripts/build.sh"
# 台词编辑器必须是 app 内置的：交给系统编辑器就没有任何校验反馈，
# 小节名拼错、句子超长、槽位写错全是静默失效。
if grep -q 'openURL.*PetPhrasesFilePath\|PetPhrasesFilePath.*openURL' \
    "${PET_SOURCES[@]}"; then
  print -u2 "台词不应再交给系统编辑器打开"
  exit 1
fi
grep -q 'PetPhrasesEditorController' "${PET_SOURCES[@]}"
# 保存并关闭必须走同一条保存路径：保存失败/被取消时不能把窗口连同改动一起关掉。
grep -q 'saveAndClose:' "${PET_SRC[CCPetsPhrasesEditor.m]:?}"
# 标签被删时要先补回原位再校验，光报错会让用户在编辑器里找不到该补什么。
grep -q 'PetPhraseTextWithRestoredTags' "${PET_SRC[CCPetsPhrasesEditor.m]:?}"
# ⌘C/⌘V/⌘A/⌘Z 靠主菜单的 keyEquivalent 分发。这个 app 是 LSUIElement，不设主菜单的话
# 台词编辑器里这些快捷键全部落空（犯过一次）。
grep -q 'NSApp.mainMenu = mainMenu' "${PET_SOURCES[@]}"
for selector in undo: redo: cut: copy: paste: selectAll:; do
  if ! grep -q "@selector(${selector})" "${PET_SOURCES[@]}"; then
    print -u2 "编辑菜单缺少 ${selector}，对应快捷键会没反应"
    exit 1
  fi
done
print "编辑菜单快捷键接线测试通过"
if ! grep -q 'if (!\[self performSave\]) return;' \
    "${PET_SRC[CCPetsPhrasesEditor.m]:?}"; then
  print -u2 "保存并关闭必须在保存成功后才关窗"
  exit 1
fi
print "默认词库与内置编辑器接线测试通过"

IMPORT_PETS_TMP="$(mktemp -d /tmp/cc-pets-import-pets-test.XXXXXX)"
cc_pets_compile -fobjc-arc -mmacosx-version-min=13.0 \
  "${PET_INCLUDE_FLAGS[@]}" -framework Foundation \
  "${PET_SRC[CCPetsPaths.m]:?}" \
  "${PROJECT_DIR}/tests/import-codex-pets-harness.m" \
  -o "${IMPORT_PETS_TMP}/import-pets-test"
CC_PETS_CODEX_HOME="${IMPORT_PETS_TMP}/codex" \
  CC_PETS_PETS_DIR="${IMPORT_PETS_TMP}/own" \
  "${IMPORT_PETS_TMP}/import-pets-test"
rm -rf "${IMPORT_PETS_TMP}"

# 桌宠只扫自己的素材目录，不能再去拼 PetDex / Codex 的目录路径。
# 只匹配路径常量（@".petdex/pets"），提示文案里的 ~/.petdex/pets/ 不算。
if grep -qE '@"\.(petdex|codex)/pets' "${PET_SOURCES[@]}"; then
  print -u2 "桌宠端仍在直接拼 ~/.petdex/pets 或 ~/.codex/pets 的路径"
  exit 1
fi
grep -q 'OwnPetsDirectory' "${PET_SOURCES[@]}"
print "桌宠只扫自身素材目录测试通过"

PET_ALIAS_TMP="$(mktemp -d /tmp/cc-pets-alias-test.XXXXXX)"
mkdir -p "${PET_ALIAS_TMP}/波霸"
CC_PETS_PETS_DIR="${PET_ALIAS_TMP}" "${PROJECT_DIR}/bin/cc-pets" pet remove 波霸 >/dev/null
[[ ! -e "${PET_ALIAS_TMP}/波霸" ]]
print "桌宠素材中文别名测试通过"

# cc-pets pet：清单走本地文件（CC_PETS_MANIFEST_URL_PETDEX），不碰网络。
PET_STORE_TMP="$(mktemp -d /tmp/cc-pets-pet-store-test.XXXXXX)"
print -r -- '{"pets":[
  {"slug":"boba","displayName":"Boba Tea","submittedBy":"alice","petJsonUrl":"https://assets.petdex.dev/boba/pet.json","spritesheetUrl":"https://assets.petdex.dev/boba/sheet.webp"},
  {"slug":"otter","displayName":"Otter","petJsonUrl":"https://evil.example.com/pet.json","spritesheetUrl":"https://evil.example.com/sheet.webp"},
  {"slug":"../escape","petJsonUrl":"https://assets.petdex.dev/x.json","spritesheetUrl":"https://assets.petdex.dev/x.webp"}
]}' > "${PET_STORE_TMP}/manifest.json"
pet_store() {
  env CC_PETS_PETS_DIR="${PET_STORE_TMP}/pets" CC_PETS_HOME="${PET_STORE_TMP}/home" \
    CC_PETS_MANIFEST_URL_PETDEX="file://${PET_STORE_TMP}/manifest.json" \
    "${PROJECT_DIR}/.build/release/cc-pets" pet "$@"
}
pet_store search tea | grep -q 'boba'
[[ -f "${PET_STORE_TMP}/home/cache/manifest-petdex.json" ]]
if pet_store search nothing-matches >/dev/null 2>&1; then
  print -u2 "搜不到时应以非零退出"
  exit 1
fi
# 清单指向白名单之外的 host、slug 带路径穿越：都不能落盘。
if pet_store add otter >"${PET_STORE_TMP}/otter.txt" 2>&1; then
  print -u2 "不受信任的素材地址不应安装成功"
  exit 1
fi
grep -q 'evil.example.com' "${PET_STORE_TMP}/otter.txt"
if pet_store add ../escape >/dev/null 2>&1; then
  print -u2 "带路径穿越的 slug 不应安装成功"
  exit 1
fi
[[ ! -e "${PET_STORE_TMP}/pets/otter" && ! -e "${PET_STORE_TMP}/escape" ]]
if pet_store add boba --as 'bad/name' >/dev/null 2>&1; then
  print -u2 "非法的 --as 名字应拒绝"
  exit 1
fi
# 已有同名目录（不是 cc-pets 装的）不能闷声覆盖。
mkdir -p "${PET_STORE_TMP}/pets/boba"
print keep > "${PET_STORE_TMP}/pets/boba/mine.txt"
if pet_store add boba >"${PET_STORE_TMP}/boba.txt" 2>&1; then
  print -u2 "同名目录已存在时不应覆盖"
  exit 1
fi
grep -q -- '--as boba-petdex' "${PET_STORE_TMP}/boba.txt"
[[ -f "${PET_STORE_TMP}/pets/boba/mine.txt" ]]
mkdir -p "${PET_STORE_TMP}/pets/茶茶"
print -r -- '{"source":"petdex","slug":"boba"}' > "${PET_STORE_TMP}/pets/茶茶/.source.json"
pet_store list > "${PET_STORE_TMP}/list.txt"
grep -q 'PetDex' "${PET_STORE_TMP}/list.txt"
grep -q '茶茶.*petdex:boba' "${PET_STORE_TMP}/list.txt"
grep -q '本地素材' "${PET_STORE_TMP}/list.txt"
pet_store source | grep -q 'petdex'
[[ "$(pet_store dir)" == "${PET_STORE_TMP}/pets" ]]
pet_store remove 茶茶 | grep -q '来自 petdex'
[[ ! -e "${PET_STORE_TMP}/pets/茶茶" ]]
if pet_store nope >/dev/null 2>&1; then
  print -u2 "未知子命令应以非零退出"
  exit 1
fi
print "cc-pets pet 素材仓库测试通过"

# 共用真实的认证/展示模式实现；账号注册表使用只读桩，不链接安装栈。
USAGE_MODE_SOURCES=(
  "${PET_SRC[CCPetsPaths.m]:?}"
  "${PET_SRC[CCPetsCLISupport.m]:?}"
  "${PET_SRC[CCPetsJSON.m]:?}"
  "${PET_SRC[CCPetsUsageMode.m]:?}"
  "${PROJECT_DIR}/tests/usage-profile-stubs.m"
)

TOKEN_USAGE_TMP="$(mktemp -d /tmp/cc-pets-token-usage-test.XXXXXX)"
cc_pets_compile -fobjc-arc -mmacosx-version-min=13.0 \
  "${PET_INCLUDE_FLAGS[@]}" \
  -framework Foundation \
  "${USAGE_MODE_SOURCES[@]}" \
  "${PET_SOURCE_DIR}"/**/CCPetsUsage(|+*).m -lsqlite3 \
  "${PROJECT_DIR}/tests/token-usage-harness.m" \
  -o "${TOKEN_USAGE_TMP}/token-usage-test"
# Token 摘要缓存落在 Application Support 下，测试必须用自己的目录，否则会往用户真实的
# 缓存目录里丢文件。
CC_PETS_CODEX_HOME="${TOKEN_USAGE_TMP}/codex" \
CC_PETS_APPLICATION_SUPPORT_DIR="${TOKEN_USAGE_TMP}/Application Support" \
  "${TOKEN_USAGE_TMP}/token-usage-test"

write_session_file() {
  local session_path="$1"
  local five="$2"
  local week="$3"

  mkdir -p "${session_path:h}"
  print -r -- "{\"type\":\"event_msg\",\"payload\":{\"type\":\"token_count\",\"rate_limits\":{\"primary\":{\"window_minutes\":300,\"used_percent\":${five}},\"secondary\":{\"window_minutes\":10080,\"used_percent\":${week}}}}}" \
    > "${session_path}"
}

assert_status_equals() {
  local codex_home="$1"
  local expected="$2"
  local label="$3"

  local actual
  actual="$(CC_PETS_CODEX_HOME="${codex_home}" "${PROJECT_DIR}/.build/release/cc-pets" --status)"
  if [[ "${actual}" != "${expected}" ]]; then
    print -u2 "${label}失败：期望 ${expected}，实际 ${actual}"
    exit 1
  fi
}

# 会话发现按 YYYY/MM/DD 倒序下钻，必须能跨月/跨年溢出。
DESCENT_TMP="$(mktemp -d /tmp/cc-pets-session-descent-test.XXXXXX)"
write_session_file "${DESCENT_TMP}/sessions/2026/07/31/rollout-a.jsonl" 11.5 22.5
write_session_file "${DESCENT_TMP}/sessions/2026/08/01/rollout-b.jsonl" 33.5 44.5
assert_status_equals "${DESCENT_TMP}" "five_hour=33.5% week=44.5%" "跨月下钻测试"

# 只取“最近 N 天”会让闲置数天的用户冷启动一无所获，必须一直回溯到真的找到文件。
IDLE_TMP="$(mktemp -d /tmp/cc-pets-session-idle-test.XXXXXX)"
write_session_file "${IDLE_TMP}/sessions/2026/03/05/rollout-old.jsonl" 55.5 66.5
assert_status_equals "${IDLE_TMP}" "five_hour=55.5% week=66.5%" "长期闲置后仍能发现会话测试"

# 非 YYYY/MM/DD 的杂项目录不参与，即使里面的文件更新。
DECOY_DIR_TMP="$(mktemp -d /tmp/cc-pets-session-decoy-test.XXXXXX)"
write_session_file "${DECOY_DIR_TMP}/sessions/2026/07/22/rollout-real.jsonl" 12.5 34.5
write_session_file "${DECOY_DIR_TMP}/sessions/backup/rollout-decoy.jsonl" 99.5 99.5
assert_status_equals "${DECOY_DIR_TMP}" "five_hour=12.5% week=34.5%" "忽略非日期目录测试"
print "会话目录定向下钻测试通过"

if grep -q 'scheduledTimerWithTimeInterval:0.15' "${PET_SOURCES[@]}"; then
  print -u2 "Agent 事件仍在使用 150ms 定时轮询"
  exit 1
fi
grep -q 'DISPATCH_SOURCE_TYPE_VNODE' "${PET_SOURCES[@]}"
grep -q 'DISPATCH_VNODE_WRITE' "${PET_SOURCES[@]}"
print "Agent 文件事件监听配置测试通过"

# 常驻开销：额度面板不可见时降频、客户端轮询放宽、定时器允许内核合并唤醒。
if grep -qE 'scheduledTimerWithTimeInterval:1 target:self selector:@selector\(refreshClientLifecycle' \
  "${PET_SOURCES[@]}"; then
  print -u2 "客户端存活检查仍在以 1 秒周期轮询"
  exit 1
fi
if grep -qE 'scheduledTimerWithTimeInterval:5 target:self selector:@selector\(refreshUsage' \
  "${PET_SOURCES[@]}"; then
  print -u2 "额度刷新仍是固定 5 秒周期，面板不可见时应降频"
  exit 1
fi
grep -q 'UsageRefreshIntervalHidden = 120.0' "${PET_SOURCES[@]}"
grep -q 'rescheduleUsageTimer' "${PET_SOURCES[@]}"
grep -q '\.tolerance' "${PET_SOURCES[@]}"
print "常驻定时器周期与唤醒合并配置测试通过"

# 额度变化走内核事件；定时器只作 120 秒兜底。
grep -q 'FSEventStreamCreate' "${PET_SOURCES[@]}"
grep -q 'kFSEventStreamCreateFlagFileEvents' "${PET_SOURCES[@]}"
grep -q 'kFSEventStreamEventFlagMustScanSubDirs' "${PET_SOURCES[@]}"
grep -q 'refreshForSessionURL' "${PET_SOURCES[@]}"
# 一批事件里的多个会话文件必须整批交给 reader 判断，不能在回调里"最后一个胜出"。
grep -q 'refreshForSessionURLs' "${PET_SOURCES[@]}"
grep -q 'startClaudeSource' "${PET_SOURCES[@]}"
grep -q 'DISPATCH_VNODE_RENAME' "${PET_SOURCES[@]}"
grep -q 'claudeModifiedAt' "${PET_SOURCES[@]}"
print "Codex/Claude 额度事件监听与缓存配置测试通过"

USAGE_MONITOR_TMP="$(mktemp -d /tmp/cc-pets-usage-monitor-test.XXXXXX)"
cc_pets_compile -fobjc-arc -mmacosx-version-min=13.0 \
  "${PET_INCLUDE_FLAGS[@]}" \
  -framework Foundation -framework CoreServices \
  "${USAGE_MODE_SOURCES[@]}" \
  "${PET_SOURCE_DIR}"/**/CCPetsUsage(|+*).m -lsqlite3 \
  "${PET_SRC[CCPetsCodexRateLimits.m]:?}" \
  "${PET_SRC[CCPetsAntigravityQuota.m]:?}" \
  "${PET_SRC[CCPetsUsageMonitor.m]:?}" \
  "${PET_SRC[CCPetsProviderRegistry.m]:?}" \
  "${PROJECT_DIR}/tests/usage-monitor-harness.m" \
  -o "${USAGE_MONITOR_TMP}/usage-monitor-test"
CC_PETS_CODEX_HOME="${USAGE_MONITOR_TMP}/codex" \
CC_PETS_CLAUDE_CONFIG_DIR="${USAGE_MONITOR_TMP}/claude" \
CC_PETS_CODEX_BIN=/usr/bin/false \
CC_PETS_STATE_DIR="${USAGE_MONITOR_TMP}/state" \
CC_PETS_APPLICATION_SUPPORT_DIR="${USAGE_MONITOR_TMP}/Application Support" \
  "${USAGE_MONITOR_TMP}/usage-monitor-test"

BRIDGE_STATE_TMP="$(mktemp -d /tmp/cc-pets-bridge-state-test.XXXXXX)"
cc_pets_compile -fobjc-arc -mmacosx-version-min=13.0 \
  "${PET_INCLUDE_FLAGS[@]}" \
  -framework Foundation \
  "${PET_SRC[CCPetsPaths.m]:?}" \
  "${PET_SRC[CCPetsBridge.m]:?}" \
  "${PET_SRC[CCPetsBridgeAttachments.m]:?}" \
  "${PET_SRC[CCPetsBridgeStore.m]:?}" \
  "${PET_SRC[CCPetsCLISupport.m]:?}" \
  "${PET_SRC[CCPetsJSON.m]:?}" \
  "${PET_SRC[CCPetsL10n.m]:?}" \
  "${PROJECT_DIR}/tests/bridge-state-harness.m" \
  "${PROJECT_DIR}/tests/usage-profile-stubs.m" \
  -o "${BRIDGE_STATE_TMP}/bridge-state-test"
CC_PETS_STATE_DIR="${BRIDGE_STATE_TMP}/state" \
CC_PETS_HOME="${BRIDGE_STATE_TMP}/home" \
  "${BRIDGE_STATE_TMP}/bridge-state-test"

SESSION_PICK_TMP="$(mktemp -d /tmp/cc-pets-session-pick-test.XXXXXX)"
cc_pets_compile -fobjc-arc -mmacosx-version-min=13.0 \
  "${PET_INCLUDE_FLAGS[@]}" \
  -framework Foundation \
  "${USAGE_MODE_SOURCES[@]}" \
  "${PET_SOURCE_DIR}"/**/CCPetsUsage(|+*).m -lsqlite3 \
  "${PROJECT_DIR}/tests/session-pick-harness.m" \
  -o "${SESSION_PICK_TMP}/session-pick-test"
CC_PETS_CODEX_HOME="${SESSION_PICK_TMP}/codex" \
CC_PETS_STATE_DIR="${SESSION_PICK_TMP}/state" \
CC_PETS_APPLICATION_SUPPORT_DIR="${SESSION_PICK_TMP}/Application Support" \
TMPDIR="${SESSION_PICK_TMP}/" \
  "${SESSION_PICK_TMP}/session-pick-test"

# 超大素材按实际显示尺寸解码；预览缓存必须有明确的数量和成本上限。
grep -q 'CGImageSourceCreateThumbnailAtIndex' "${PET_SOURCES[@]}"
grep -q 'kCGImageSourceThumbnailMaxPixelSize' "${PET_SOURCES[@]}"
grep -Fq 'NSCache<NSString *, NSImage *>' "${PET_SOURCES[@]}"
grep -q 'countLimit = 24' "${PET_SOURCES[@]}"
grep -Fq 'totalCostLimit = 4 * 1024 * 1024' "${PET_SOURCES[@]}"
grep -q 'NSFileModificationDate' "${PET_SOURCES[@]}"
print "精灵图降采样与有限预览缓存配置测试通过"

IMAGE_LOADER_TMP="$(mktemp -d /tmp/cc-pets-image-loader-test.XXXXXX)"
cc_pets_compile -fobjc-arc -mmacosx-version-min=13.0 \
  "${PET_INCLUDE_FLAGS[@]}" \
  -framework Cocoa -framework ImageIO \
  "${PET_SRC[CCPetsImageLoader.m]:?}" \
  "${PROJECT_DIR}/tests/image-loader-harness.m" \
  -o "${IMAGE_LOADER_TMP}/image-loader-test"
"${IMAGE_LOADER_TMP}/image-loader-test" \
  "${BUILTIN_PET_SRC}/spritesheet.webp"

cc_pets_compile -fobjc-arc -mmacosx-version-min=13.0 \
  "${PET_INCLUDE_FLAGS[@]}" -framework Cocoa -framework QuartzCore -framework ImageIO \
  "${PET_SRC[CCPetsImageLoader.m]:?}" "${PET_SRC[CCPetsFrameStore.m]:?}" -lcompression \
  "${PET_SRC[CCPetsPetEnhancement.m]:?}" "${PET_SRC[PetView.m]:?}" \
  "${PET_SRC[CCPetsIdleLayers.m]:?}" \
  "${PET_SRC[PetView+MicroBehavior.m]:?}" "${PROJECT_DIR}/tests/pet-enhancement-harness.m" \
  -o "${IMAGE_LOADER_TMP}/pet-enhancement-test"
"${IMAGE_LOADER_TMP}/pet-enhancement-test" \
  "${PROJECT_DIR}/.build/release/BundledPets/ByteMochi/spritesheet.webp" "${IMAGE_LOADER_TMP}"

# 小信使：抬手前合并、抬手后加派、信的数量上限、窗口按需创建和释放。
cc_pets_compile -fobjc-arc -mmacosx-version-min=13.0 \
  "${PET_INCLUDE_FLAGS[@]}" -framework Cocoa -framework QuartzCore -framework ImageIO \
  "${PET_SRC[CCPetsImageLoader.m]:?}" "${PET_SRC[CCPetsFrameStore.m]:?}" -lcompression \
  "${PET_SRC[CCPetsPetEnhancement.m]:?}" "${PET_SRC[PetView.m]:?}" \
  "${PET_SRC[CCPetsIdleLayers.m]:?}" "${PET_SRC[CCPetsPetSize.m]:?}" \
  "${PET_SRC[CCPetsCourier.m]:?}" \
  "${PET_SRC[PetView+MicroBehavior.m]:?}" "${PROJECT_DIR}/tests/courier-harness.m" \
  -o "${IMAGE_LOADER_TMP}/courier-test"
"${IMAGE_LOADER_TMP}/courier-test" "${BUILTIN_PET_SRC}/spritesheet.webp"
print "小信使测试通过"

# 在线宠物目录：精灵图行数、固定位置的页码、热门榜解析（含缓存读回）与默认排序、安装量文案。
PET_CATALOG_TMP="$(mktemp -d /tmp/cc-pets-pet-catalog-test.XXXXXX)"
cc_pets_compile -fobjc-arc -mmacosx-version-min=13.0 \
  "${PET_INCLUDE_FLAGS[@]}" \
  -framework Foundation \
  "${PET_SRC[CCPetsCatalogModel.m]:?}" \
  "${PROJECT_DIR}/tests/pet-catalog-harness.m" \
  -o "${PET_CATALOG_TMP}/pet-catalog-test"
"${PET_CATALOG_TMP}/pet-catalog-test"
# 目录预览图缓存要放在 pet-store 缓存目录下，cc-pets clean 才清得到。
grep -Fq 'stringByAppendingPathComponent:@"petdex-previews"' "${PET_SRC[CCPetsPetCatalog.m]:?}"
grep -Fq 'CCPetsPetStoreCacheDirectory()' "${PET_SRC[CCPetsPetCatalog.m]:?}"

# 系统低功耗和减少动态效果会降低空闲动画频率。
grep -q 'NSProcessInfoPowerStateDidChangeNotification' "${PET_SOURCES[@]}"
grep -q 'accessibilityDisplayShouldReduceMotion' "${PET_SOURCES[@]}"
grep -Fq 'interval *= 1.5' "${PET_SOURCES[@]}"
grep -Fq 'interval *= 2.0' "${PET_SOURCES[@]}"
print "低功耗与减少动态效果适配测试通过"

# 异常退出在 approval 状态时，记录不能无限常驻。
grep -Fq 'PendingApprovalTTL = 24 * 60 * 60' "${PET_SOURCES[@]}"
grep -q 'PendingApprovalLimit = 100' "${PET_SOURCES[@]}"
grep -q 'prunePendingApprovalRecords' "${PET_SOURCES[@]}"
print "待审批记录 TTL 与容量上限测试通过"

# 精灵动画：显示器睡眠时暂停、十六向跟随期间停表、定时器不再持有 PetView。
# 桌宠置顶，全屏也压不住它，"被遮挡"几乎不会真实发生；且 occlusionState 实测会在
# Space/全屏过渡期间误报十几秒不可见，把可见的桌宠冻住。不要退回去用它。
# 只看真实代码，注释里为了记录这个决策会提到符号名本身。
if cat "${PET_SOURCES[@]}" | grep -v '^[[:space:]]*//' | grep -q 'occlusionState'; then
  print -u2 "不应依赖 occlusionState 判断桌宠可见性：置顶窗口收益近零，且过渡期会误报"
  exit 1
fi
grep -q 'NSWorkspaceScreensDidSleepNotification' "${PET_SOURCES[@]}"
grep -q 'NSWorkspaceScreensDidWakeNotification' "${PET_SOURCES[@]}"
grep -q 'sharedWorkspace.notificationCenter' "${PET_SOURCES[@]}"
grep -q 'setAnimationSuspended' "${PET_SOURCES[@]}"
grep -q 'animationSuspended && self.lookDirection < 0' "${PET_SOURCES[@]}"
if grep -qE 'scheduledTimerWithTimeInterval:[0-9.]+ target:self[[:space:]]*$|target:self\n *selector:@selector\(nextFrame' \
  "${PET_SOURCES[@]}"; then
  print -u2 "动画定时器仍以 target:self 持有 PetView，构成保留环"
  exit 1
fi
grep -q '__weak PetView \*weakSelf' "${PET_SOURCES[@]}"
print "精灵动画休眠暂停与定时器生命周期测试通过"

# 事件文件只被追加，需有上限，否则长期运行会无限增长。
grep -q 'AgentEventLogSizeLimit' "${PET_SOURCES[@]}"
grep -q 'ftruncate' "${PET_SOURCES[@]}"
print "Agent 事件日志上限配置测试通过"

assert_file_contains() {
  local file_path="$1"
  local expected="$2"
  local label="$3"

  if [[ ! -s "${file_path}" ]]; then
    print -u2 "${label}失败：未生成事件文件 ${file_path}"
    exit 1
  fi
  if ! grep -q -- "${expected}" "${file_path}"; then
    print -u2 "${label}失败：事件文件中缺少 ${expected}"
    print -u2 -- "--- ${file_path} ---"
    sed -n '1,20p' "${file_path}" >&2
    exit 1
  fi
}

test_phase 'Hooks、安装卸载与清理'
HOOK_TMP="$(mktemp -d /tmp/cc-pets-hook-test.XXXXXX)"
HOOK_EVENT_FILE="${HOOK_TMP}/cc-pets-$(id -u)-agent-events.ndjson"
print -n '{"hook_event_name":"PreToolUse","tool_name":"Bash"}' | \
  CC_PETS_STATE_DIR="${HOOK_TMP}" "${PROJECT_DIR}/.build/release/cc-pets" --hook
assert_file_contains "${HOOK_EVENT_FILE}" '"event":"PreToolUse"' "Codex Agent Hook 事件测试"
assert_file_contains "${HOOK_EVENT_FILE}" '"tool":"Bash"' "Codex Agent Hook 工具名测试"
print "Codex Agent Hook 事件测试通过"

AUTO_REVIEW_TMP="$(mktemp -d /tmp/cc-pets-auto-review-test.XXXXXX)"
AUTO_REVIEW_HOME="${AUTO_REVIEW_TMP}/codex"
AUTO_REVIEW_STATE="${AUTO_REVIEW_TMP}/state"
mkdir -p "${AUTO_REVIEW_HOME}" "${AUTO_REVIEW_STATE}"
print -r -- 'approvals_reviewer = "auto_review"' > "${AUTO_REVIEW_HOME}/config.toml"
print -n '{"hook_event_name":"PermissionRequest","tool_name":"Bash"}' | \
  CODEX_HOME="${AUTO_REVIEW_HOME}" CC_PETS_CODEX_AGENT_HOOK=1 \
  CC_PETS_STATE_DIR="${AUTO_REVIEW_STATE}" "${PROJECT_DIR}/.build/release/cc-pets" --hook
AUTO_REVIEW_EVENT_FILE="${AUTO_REVIEW_STATE}/cc-pets-$(id -u)-agent-events.ndjson"
assert_file_contains "${AUTO_REVIEW_EVENT_FILE}" '"state":"auto_review"' "Codex 自动审批状态测试"

MANUAL_REVIEW_TMP="$(mktemp -d /tmp/cc-pets-manual-review-test.XXXXXX)"
MANUAL_REVIEW_HOME="${MANUAL_REVIEW_TMP}/codex"
MANUAL_REVIEW_STATE="${MANUAL_REVIEW_TMP}/state"
mkdir -p "${MANUAL_REVIEW_HOME}" "${MANUAL_REVIEW_STATE}"
print -r -- 'approvals_reviewer = "user"' > "${MANUAL_REVIEW_HOME}/config.toml"
print -n '{"hook_event_name":"PermissionRequest","tool_name":"Bash"}' | \
  CODEX_HOME="${MANUAL_REVIEW_HOME}" CC_PETS_CODEX_AGENT_HOOK=1 \
  CC_PETS_STATE_DIR="${MANUAL_REVIEW_STATE}" "${PROJECT_DIR}/.build/release/cc-pets" --hook
MANUAL_REVIEW_EVENT_FILE="${MANUAL_REVIEW_STATE}/cc-pets-$(id -u)-agent-events.ndjson"
assert_file_contains "${MANUAL_REVIEW_EVENT_FILE}" '"state":"approval"' "Codex 人工审批状态测试"
print "Codex 自动审批与人工审批状态区分测试通过"
grep -q 'pendingApprovalRecords' "${PET_SOURCES[@]}"
grep -q 'session.length > 0' "${PET_SOURCES[@]}"
grep -Fq 'record[@"session"]' "${PET_SOURCES[@]}"
grep -Fq 'self.pendingApprovalRecords[approvalKey] = record' "${PET_SOURCES[@]}"
print "跨 Agent 人工审批记录保存测试通过"

# 等审批的会话是停住不动的，时间戳只会越来越旧：状态卡正文跟着最新事件走，会话
# 列表按时间倒序，两边都会把最该处理的那条推到看不见的地方。角标和置顶各补一头。
grep -q 'pendingApprovalSessionRecords' "${PET_SOURCES[@]}"
grep -q 'refreshApprovalBadge' "${PET_SOURCES[@]}"
grep -q 'CCPetsApprovalBadgeView' "${PET_SOURCES[@]}"
if ! grep -q 'leftApproval ? NSOrderedAscending : NSOrderedDescending' "${PET_SOURCES[@]}"; then
  print -u2 "会话列表没有把等审批的排到最前面，最该处理的那条会沉到列表底部"
  exit 1
fi
# 角标不能吃掉圆形状态图标的点击，否则会话列表再也弹不出来。
if ! grep -Fq -e 'hitTest:(NSPoint)point { return nil; }' "${PET_SOURCES[@]}"; then
  print -u2 "待审批角标没有放行点击，会挡住状态图标"
  exit 1
fi
# 60 秒没有新事件就清场的规则不该把未处理的审批一起收走。
if ! grep -q 'if (self.hasAgentStatus && pending.count > 0)' "${PET_SOURCES[@]}"; then
  print -u2 "气泡清场没有为未处理的审批留回落，审批会随沉默一起消失"
  exit 1
fi
print "待审批角标与会话列表置顶测试通过"

grep -q 'AgentApprovalStallInterval' "${PET_SOURCES[@]}"
grep -q 'AgentThinkingStallInterval' "${PET_SOURCES[@]}"
grep -q 'checkStalledAgentSessions' "${PET_SOURCES[@]}"
grep -q 'NotificationStallKey' "${PET_SOURCES[@]}"
# 去重键必须带上会话当时的时间戳：只用会话键的话，卡住提醒一辈子只会响一次。
if ! grep -Fq '[NSString stringWithFormat:@"%@|%.0f", key, timestamp]' "${PET_SOURCES[@]}"; then
  print -u2 "卡住提醒的去重键不含时间戳，会话恢复后再次卡住将不再提醒"
  exit 1
fi
if ! grep -q 'intersectSet:valid' "${PET_SOURCES[@]}"; then
  print -u2 "卡住提醒的去重集合没有回收失效键，会随会话数无限增长"
  exit 1
fi
grep -q 'L(@"Stalled")' "${PET_SOURCES[@]}"
print "Agent 卡住检测与提醒测试通过"

print -n '{"hook_event_name":"PostToolUseFailure","tool_name":"Bash"}' | \
  CC_PETS_STATE_DIR="${HOOK_TMP}" "${PROJECT_DIR}/.build/release/cc-pets" --hook
assert_file_contains "${HOOK_EVENT_FILE}" '"event":"PostToolUseFailure"' "Claude Code 失败事件测试"
assert_file_contains "${HOOK_EVENT_FILE}" '"failed":true' "Claude Code 失败标记测试"
print "Claude Code 失败事件测试通过"

POST_TOOL_TMP="$(mktemp -d /tmp/cc-pets-post-tool-test.XXXXXX)"
POST_TOOL_EVENT_FILE="${POST_TOOL_TMP}/cc-pets-$(id -u)-agent-events.ndjson"
print -n '{"hook_event_name":"PostToolUse","tool_name":"Bash"}' | \
  CC_PETS_CODEX_AGENT_HOOK=1 CC_PETS_STATE_DIR="${POST_TOOL_TMP}" \
  "${PROJECT_DIR}/.build/release/cc-pets" --hook
assert_file_contains "${POST_TOOL_EVENT_FILE}" '"provider":"Codex"' "Codex 工具完成 Provider 测试"
assert_file_contains "${POST_TOOL_EVENT_FILE}" '"state":"thinking"' "Codex 工具完成后恢复思考测试"
print "Codex 工具完成后恢复思考状态测试通过"

# 没走包装脚本的会话（直接跑 codex / claude，或终端窗口早于 shim 安装就已打开）环境里
# 没有 CC_PETS_TERMINAL_*。记录端自己就是 Agent 的子进程，控制终端必须由内核兜底问出来，
# 否则事件没有 terminal，点状态气泡跳不回终端、会话也进不了最近列表。
TTY_FALLBACK_TMP="$(mktemp -d /tmp/cc-pets-tty-fallback-test.XXXXXX)"
TTY_FALLBACK_EVENT_FILE="${TTY_FALLBACK_TMP}/cc-pets-$(id -u)-agent-events.ndjson"
cat > "${TTY_FALLBACK_TMP}/emit.sh" <<'TTY_FALLBACK'
#!/bin/zsh
print -rn -- '{"hook_event_name":"Stop"}' | "${PET_BINARY}" --hook
TTY_FALLBACK
chmod +x "${TTY_FALLBACK_TMP}/emit.sh"
env -u CC_PETS_TERMINAL_TTY -u CC_PETS_TERMINAL_PROGRAM -u CC_PETS_TERMINAL_SESSION \
  -u CC_PETS_TERMINAL_BUNDLE_ID \
  PET_BINARY="${PROJECT_DIR}/.build/release/cc-pets" \
  CC_PETS_CODEX_AGENT_HOOK=1 CC_PETS_STATE_DIR="${TTY_FALLBACK_TMP}" \
  script -q /dev/null "${TTY_FALLBACK_TMP}/emit.sh" </dev/null >/dev/null
if ! grep -q '"tty":"ttys' "${TTY_FALLBACK_EVENT_FILE}"; then
  print -u2 "缺少 CC_PETS_TERMINAL_* 时 Hook 没有回落到控制终端"
  exit 1
fi
rm -rf "${TTY_FALLBACK_TMP}"
print "Hook 在无包装脚本环境下回落到控制终端测试通过"

# 同一个原因的另一半：没有包装脚本就没有 pid 文件，最近会话列表若只认 pid 文件，
# 这类会话会被当场判死，哪怕它的 Hook 正在正常发事件。
grep -q 'isAgentSessionRecordLive' "${PET_SOURCES[@]}"
grep -q 'HostApplicationBundleIdentifier' "${PET_SOURCES[@]}"
print "无 pid 文件的会话按活跃度保留测试通过"

emit_hook_event() {
  local state_dir="$1"
  local payload="$2"

  print -rn -- "${payload}" | CC_PETS_CODEX_AGENT_HOOK=1 CC_PETS_STATE_DIR="${state_dir}" \
    "${PROJECT_DIR}/.build/release/cc-pets" --hook
}

# 失败判定只认显式信号。任意层级出现非空 error 键就判失败会让成功的任务
# 播失败动画并弹“任务失败”通知。
FAILURE_TMP="$(mktemp -d /tmp/cc-pets-failure-detect-test.XXXXXX)"
FAILURE_EVENT_FILE="${FAILURE_TMP}/cc-pets-$(id -u)-agent-events.ndjson"
emit_hook_event "${FAILURE_TMP}" \
  '{"hook_event_name":"PostToolUse","tool_name":"Read","tool_response":{"diagnostics":[{"error":"unused variable"}]}}'
assert_file_contains "${FAILURE_EVENT_FILE}" '"failed":false' "嵌套 error 键不应判定为失败测试"

# 只有 NSNumber / NSString 响应 -boolValue，"is_error": null 曾导致 SIGABRT。
NULL_FLAG_TMP="$(mktemp -d /tmp/cc-pets-null-flag-test.XXXXXX)"
NULL_FLAG_EVENT_FILE="${NULL_FLAG_TMP}/cc-pets-$(id -u)-agent-events.ndjson"
emit_hook_event "${NULL_FLAG_TMP}" \
  '{"hook_event_name":"PostToolUse","tool_name":"Read","tool_response":{"is_error":null}}'
assert_file_contains "${NULL_FLAG_EVENT_FILE}" '"failed":false' "is_error 为 null 时不应崩溃测试"

# 真正的失败信号必须仍然被识别，包括嵌一层的 status。
for failure_payload in \
  '{"hook_event_name":"PostToolUse","tool_name":"Bash","tool_response":{"is_error":true}}' \
  '{"hook_event_name":"PostToolUse","tool_name":"Bash","tool_response":{"success":false}}' \
  '{"hook_event_name":"PostToolUse","tool_name":"Bash","tool_response":{"result":{"status":"failed"}}}'; do
  REAL_FAILURE_TMP="$(mktemp -d /tmp/cc-pets-real-failure-test.XXXXXX)"
  TEST_EXTRA_TEMP_DIRS+=("${REAL_FAILURE_TMP}")
  emit_hook_event "${REAL_FAILURE_TMP}" "${failure_payload}"
  assert_file_contains "${REAL_FAILURE_TMP}/cc-pets-$(id -u)-agent-events.ndjson" \
    '"failed":true' "显式失败信号识别测试"
done
print "工具失败判定收窄与空值健壮性测试通过"

# JSON 与换行必须一次 write 写完，否则并发 hook 会交错出坏行、丢事件。
RACE_TMP="$(mktemp -d /tmp/cc-pets-append-race-test.XXXXXX)"
RACE_EVENT_FILE="${RACE_TMP}/cc-pets-$(id -u)-agent-events.ndjson"
for _ in {1..60}; do
  emit_hook_event "${RACE_TMP}" '{"hook_event_name":"PreToolUse","tool_name":"Bash"}' 2>/dev/null &
done
wait
RACE_REPORT="$(node -e '
  const rows = require("node:fs").readFileSync(process.argv[1], "utf8").split(/\n/).filter(row => row.trim());
  let bad = 0;
  for (const row of rows) { try { JSON.parse(row); } catch { bad++; } }
  console.log(rows.length, bad);
' "$RACE_EVENT_FILE")"
RACE_TOTAL="${RACE_REPORT%% *}"
RACE_BAD="${RACE_REPORT##* }"
if [[ "${RACE_TOTAL}" != "60" || "${RACE_BAD}" != "0" ]]; then
  print -u2 "并发追加原子性测试失败：期望 60 行 0 坏行，实际 ${RACE_TOTAL} 行 ${RACE_BAD} 坏行"
  exit 1
fi
print "并发事件追加原子性测试通过"

PROVIDER_TMP="$(mktemp -d /tmp/cc-pets-provider-test.XXXXXX)"
PROVIDER_EVENT_FILE="${PROVIDER_TMP}/cc-pets-$(id -u)-agent-events.ndjson"
print -n '{"schemaVersion":1,"provider":"MyAgent","state":"tool","tool":"shell"}' | \
  CC_PETS_STATE_DIR="${PROVIDER_TMP}" "${PROJECT_DIR}/.build/release/cc-pets" --provider-event
assert_file_contains "${PROVIDER_EVENT_FILE}" '"provider":"MyAgent"' "Provider 名称测试"
assert_file_contains "${PROVIDER_EVENT_FILE}" '"state":"tool"' "Provider 状态测试"
assert_file_contains "${PROVIDER_EVENT_FILE}" '"event":"PreToolUse"' "Provider 动画映射测试"
if print -n '{"schemaVersion":1,"provider":"MyAgent","state":"unknown"}' | \
  CC_PETS_STATE_DIR="${PROVIDER_TMP}" "${PROJECT_DIR}/.build/release/cc-pets" --provider-event \
  >/dev/null 2>&1; then
  print -u2 "非法 Provider 状态不应写入事件"
  exit 1
fi
print "统一 Provider 事件协议校验与映射测试通过"

# Antigravity Hooks：CLI 与 App 共用同一份 Hook，按祖先进程区分来源。
# CLI 用 argv[0] 为 agy 的 sh 模拟；App 按内核可执行路径识别，用编译出的小宿主放到
# Antigravity.app/Contents/Resources/bin/language_server 下模拟（复制系统 sh 会被签名校验杀掉）。
AGY_HOOK_TMP="$(mktemp -d /tmp/cc-pets-agy-hook-test.XXXXXX)"
AGY_HOOK_EVENTS="${AGY_HOOK_TMP}/state/cc-pets-$(id -u)-agent-events.ndjson"
AGY_APP_HOST="${AGY_HOOK_TMP}/app/Antigravity.app/Contents/Resources/bin/language_server"
mkdir -p "${AGY_HOOK_TMP}/state" "${AGY_HOOK_TMP}/home" "${AGY_HOOK_TMP}/user" "${AGY_APP_HOST:h}"
print -r -- '#include <stdlib.h>
int main(int argc, char **argv) { return argc > 1 ? system(argv[1]) : 2; }' > "${AGY_HOOK_TMP}/host.c"
cc -o "${AGY_APP_HOST}" "${AGY_HOOK_TMP}/host.c"
agy_hook_env() {
  env HOME="${AGY_HOOK_TMP}/user" CC_PETS_HOME="${AGY_HOOK_TMP}/home" \
    CC_PETS_STATE_DIR="${AGY_HOOK_TMP}/state" "$@"
}
agy_cli_hook() {
  print -rn -- "$2" | agy_hook_env /bin/zsh -c \
    "exec -a '${AGY_HOOK_TMP}/agy' /bin/sh -c '\"${PROJECT_DIR}/.build/release/cc-pets\" --agy-hook $1; :'"
}
agy_app_hook() {
  print -rn -- "$2" | agy_hook_env "${AGY_APP_HOST}" "'${PROJECT_DIR}/.build/release/cc-pets' --agy-hook $1"
}
[[ "$(agy_cli_hook SessionStart '{"conversationId":"agy-cli-1","cwd":"/tmp"}')" == "{}" ]]
[[ "$(agy_cli_hook PreInvocation '{"conversationId":"agy-cli-1","cwd":"/tmp"}')" == "{}" ]]
# 还有后续步骤的 Stop 不算回合结束，不写事件，但仍要回 decision。
[[ "$(agy_cli_hook Stop '{"conversationId":"agy-cli-1","fullyIdle":false}')" == '{"decision":"stop"}' ]]
agy_cli_hook Stop '{"conversationId":"agy-cli-1","terminationReason":"error"}' >/dev/null
agy_app_hook PreInvocation '{"conversationId":"agy-app-1","workspacePaths":["/tmp"]}' >/dev/null
node -e '
  const lines = require("fs").readFileSync(process.argv[1], "utf8").trim().split("\n").map(JSON.parse);
  const cli = lines.filter((line) => line.session === "agy-cli-1");
  const app = lines.filter((line) => line.session === "agy-app-1");
  const events = cli.map((line) => line.event).join(",");
  if (events !== "SessionStart,UserPromptSubmit,StopFailure") throw new Error(`CLI 事件序列错误：${events}`);
  if (!cli.every((line) => line.provider === "Antigravity")) throw new Error("CLI 事件 Provider 错误");
  if (cli[2].state !== "failed" || cli[2].failed !== true) throw new Error("terminationReason=error 应记为失败");
  if (app.length !== 1 || app[0].provider !== "Antigravity App") throw new Error("App 事件应单独记为 Antigravity App");
  if (app[0].event !== "UserPromptSubmit" || app[0].cwd !== "/tmp") throw new Error("App 事件映射或工作目录错误");
  if (JSON.stringify(app[0].terminal) !== JSON.stringify({ bundleID: "com.google.antigravity" })) {
    throw new Error("App 事件的回跳目标应为 Antigravity App 本身");
  }
' "${AGY_HOOK_EVENTS}"
print "Antigravity CLI / App Hook 事件上报测试通过"

CLAUDE_TMP="$(mktemp -d /tmp/cc-pets-claude-config-test.XXXXXX)"
CLAUDE_STATUS_SCRIPT="${CLAUDE_TMP}/statusline-command.sh"
print -r -- '#!/bin/zsh
/bin/cat >/dev/null
print -n original-status' > "${CLAUDE_STATUS_SCRIPT}"
chmod +x "${CLAUDE_STATUS_SCRIPT}"
node -e '
  const fs = require("fs");
  const script = process.argv[2];
  const encoded = Buffer.from(script).toString("base64");
  const quote = String.fromCharCode(39);
  const config = {
    model: "opus",
    env: { HTTP_PROXY: "http://127.0.0.1:1082" },
    statusLine: {
      type: "command",
      command: `CLAUDE_PET_STATUS_LINE=1 ${quote}/old/package/bin/claude-statusline-with-pet${quote} ${quote}${encoded}${quote}`,
      refreshInterval: 60
    },
    hooks: { PreToolUse: [{ matcher: "Bash", hooks: [
      { type: "command", command: "existing-hook" },
      { type: "command", command: `CLAUDE_PET_AGENT_HOOK=1 ${quote}/old/.build/release/codex-pet${quote} --hook` },
      { type: "command", command: "CLAUDE_PET_AGENT_HOOK=1 /other/tool --hook" }
    ] }], Stop: [
      // 从 App 里修复时写下的条目指向包内程序，重装必须一并替换，不能越积越多。
      { hooks: [{ type: "command", command: `CC_PETS_CLAUDE_AGENT_HOOK=1 CC_PETS_PROFILE_ID=${quote}claude:old${quote} ${quote}/Users/x/Applications/CC Pets.app/Contents/MacOS/cc-pets${quote} --hook` }] },
      { hooks: [{ type: "command", command: `CC_PETS_CLAUDE_AGENT_HOOK=1 CC_PETS_PROFILE_ID=${quote}claude:old${quote} ${quote}/Users/x/Applications/CC Pets.app/Contents/MacOS/cc-pets${quote} --hook` }] }
    ] }
  };
  fs.writeFileSync(process.argv[1], JSON.stringify(config));
' "${CLAUDE_TMP}/settings.json" "${CLAUDE_STATUS_SCRIPT}"
CLAUDE_CONFIG_DIR="${CLAUDE_TMP}" "${PROJECT_DIR}/.build/release/cc-pets" --install-claude-hooks "${PROJECT_DIR}/.build/release/cc-pets" >/dev/null
CLAUDE_CONFIG_DIR="${CLAUDE_TMP}" "${PROJECT_DIR}/.build/release/cc-pets" --install-claude-hooks "${PROJECT_DIR}/.build/release/cc-pets" >/dev/null
node -e '
  const fs = require("fs");
  const config = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
  const script = fs.readFileSync(process.argv[2], "utf8");
  if (config.model !== "opus" || config.env.HTTP_PROXY !== "http://127.0.0.1:1082") process.exit(1);
  const handlers = Object.values(config.hooks).flat().flatMap(group => group.hooks || []);
  if (!handlers.some(handler => handler.command === "existing-hook")) process.exit(1);
  const petHandlers = handlers.filter(handler => handler.command?.includes("CC_PETS_CLAUDE_AGENT_HOOK=1"));
  if (petHandlers.length !== 14) process.exit(1);
  if (handlers.some(handler => handler.command?.includes("/.build/release/codex-pet"))) process.exit(1);
  if (handlers.some(handler => handler.command?.includes("/Contents/MacOS/cc-pets"))) process.exit(1);
  if (!handlers.some(handler => handler.command === "CLAUDE_PET_AGENT_HOOK=1 /other/tool --hook")) process.exit(1);
  if (config.statusLine.refreshInterval !== 60 || config.statusLine.command !== process.argv[2]) process.exit(1);
  if ((script.match(/# >>> cc-pets-statusline >>>/g) || []).length !== 1) process.exit(1);
  if (!script.includes("print -n original-status")) process.exit(1);
' "${CLAUDE_TMP}/settings.json" "${CLAUDE_STATUS_SCRIPT}"
CLAUDE_INJECTED_USAGE_TMP="$(mktemp -d /tmp/cc-pets-claude-injected-usage-test.XXXXXX)"
CLAUDE_INJECTED_OUTPUT="$(print -rn -- "{\"rate_limits\":{\"five_hour\":{\"used_percentage\":23.5,\"resets_at\":${QUOTA_FUTURE_FIVE}}}}" | \
  CC_PETS_STATE_DIR="${CLAUDE_INJECTED_USAGE_TMP}" "${CLAUDE_STATUS_SCRIPT}")"
[[ "${CLAUDE_INJECTED_OUTPUT}" == "original-status" ]]
node -e '
  const fs = require("fs");
  const file = fs.readdirSync(process.argv[1]).find(name => name.endsWith("claude-usage.json"));
  const cache = JSON.parse(fs.readFileSync(`${process.argv[1]}/${file}`, "utf8"));
  if (cache.five_hour.used_percentage !== 23.5) process.exit(1);
' "${CLAUDE_INJECTED_USAGE_TMP}"
print "Claude Code Hooks 合并与幂等测试通过"

# 原生安装器回写用户配置时必须保留键顺序和 JSON.stringify(…, null, 2) 的格式；
# 数字保留原文字面量，大整数不会像 JSON.parse 那样丢精度。
CODEX_ORDER_TMP="$(mktemp -d /tmp/cc-pets-codex-order-test.XXXXXX)"
print -r -- '{"zeta":{"中文":"a/b \u0001","n":[1.5,12345678901234567890],"e":[],"o":{}},"alpha":true,"hooks":{"Stop":[{"hooks":[{"type":"command","command":"existing"}]}]},"omega":null}' \
  > "${CODEX_ORDER_TMP}/hooks.json"
CODEX_HOME="${CODEX_ORDER_TMP}" "${PROJECT_DIR}/.build/release/cc-pets" --install-codex-hooks "${PROJECT_DIR}/.build/release/cc-pets" >/dev/null
node -e '
  const fs = require("fs");
  const text = fs.readFileSync(process.argv[1], "utf8");
  const config = JSON.parse(text);
  if (Object.keys(config).join(",") !== "zeta,alpha,hooks,omega") process.exit(1);
  if (!text.includes("12345678901234567890")) process.exit(2);
  if (text.replace("12345678901234567890", "12345678901234567000") !== `${JSON.stringify(config, null, 2)}\n`) process.exit(3);
  if (config.zeta["中文"] !== "a/b \u0001") process.exit(4);
  if (config.hooks.Stop[0].hooks[0].command !== "existing") process.exit(5);
  // 9 个受管事件（含 SessionEnd），加上原有的 Stop hook 分组。
  if (Object.values(config.hooks).flat().length !== 10) process.exit(6);
  if ((fs.statSync(process.argv[1]).mode & 0o777) !== 0o600) process.exit(7);
' "${CODEX_ORDER_TMP}/hooks.json"
print "原生 Hooks 安装器保序回写测试通过"

# 第三方状态栏（`bun x ccstatusline` 之类带参数的命令行）没法就地插 prelude。statusline 是
# Claude 额度的唯一来源，改不了就等于这些用户永远拿不到额度，因此要回退到包装器：
# command 换成 claude-statusline-with-pet + base64 原命令，采集完再把原命令照常执行。
CLAUDE_WRAPPED_TMP="$(mktemp -d /tmp/cc-pets-claude-wrapped-status-test.XXXXXX)"
print -r -- '{"statusLine":{"type":"command","command":"print -n third-party-status","refreshInterval":30}}' \
  > "${CLAUDE_WRAPPED_TMP}/settings.json"
CLAUDE_CONFIG_DIR="${CLAUDE_WRAPPED_TMP}" "${PROJECT_DIR}/.build/release/cc-pets" --install-claude-hooks "${PROJECT_DIR}/.build/release/cc-pets" >/dev/null
CLAUDE_CONFIG_DIR="${CLAUDE_WRAPPED_TMP}" "${PROJECT_DIR}/.build/release/cc-pets" --install-claude-hooks "${PROJECT_DIR}/.build/release/cc-pets" >/dev/null
node -e '
  const fs = require("fs");
  const config = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
  const command = config.statusLine.command;
  // 其余字段不能被包装动作顺手改掉。
  if (config.statusLine.refreshInterval !== 30 || config.statusLine.type !== "command") process.exit(1);
  if (!command.startsWith("CC_PETS_CLAUDE_STATUS_LINE=1 ")) process.exit(1);
  if (!command.includes("/bin/claude-statusline-with-pet")) process.exit(1);
  const match = command.match(/'\''([A-Za-z0-9+/=]*)'\''\s*$/);
  if (!match || Buffer.from(match[1], "base64").toString("utf8") !== "print -n third-party-status") process.exit(1);
' "${CLAUDE_WRAPPED_TMP}/settings.json"
# 包装后的 command 必须真的能跑：额度写进缓存，原命令的输出原样透传给 Claude Code。
CLAUDE_WRAPPED_USAGE_TMP="$(mktemp -d /tmp/cc-pets-claude-wrapped-usage-test.XXXXXX)"
CLAUDE_WRAPPED_COMMAND="$(node -e '
  const fs = require("fs");
  process.stdout.write(JSON.parse(fs.readFileSync(process.argv[1], "utf8")).statusLine.command);
' "${CLAUDE_WRAPPED_TMP}/settings.json")"
CLAUDE_WRAPPED_OUTPUT="$(print -rn -- "{\"rate_limits\":{\"five_hour\":{\"used_percentage\":31.5,\"resets_at\":${QUOTA_FUTURE_FIVE}}}}" | \
  CC_PETS_STATE_DIR="${CLAUDE_WRAPPED_USAGE_TMP}" /bin/zsh -c "${CLAUDE_WRAPPED_COMMAND}")"
[[ "${CLAUDE_WRAPPED_OUTPUT}" == "third-party-status" ]]
node -e '
  const fs = require("fs");
  const file = fs.readdirSync(process.argv[1]).find(name => name.endsWith("claude-usage.json"));
  if (!file) process.exit(1);
  const cache = JSON.parse(fs.readFileSync(`${process.argv[1]}/${file}`, "utf8"));
  if (cache.five_hour.used_percentage !== 31.5) process.exit(1);
' "${CLAUDE_WRAPPED_USAGE_TMP}"
HOME="$(agent_home_for "${CLAUDE_WRAPPED_TMP}" "${CLAUDE_WRAPPED_TMP}/codex")" \
  "${PROJECT_DIR}/.build/release/cc-pets" --uninstall-integrations >/dev/null
node -e '
  const fs = require("fs");
  const config = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
  if (config.statusLine.command !== "print -n third-party-status") process.exit(1);
  if (config.statusLine.refreshInterval !== 30) process.exit(1);
' "${CLAUDE_WRAPPED_TMP}/settings.json"
print "Claude Code 第三方 status line 包装接入与卸载还原测试通过"

CLAUDE_EMPTY_TMP="$(mktemp -d /tmp/cc-pets-claude-empty-status-test.XXXXXX)"
print -r -- '{}' > "${CLAUDE_EMPTY_TMP}/settings.json"
CLAUDE_CONFIG_DIR="${CLAUDE_EMPTY_TMP}" "${PROJECT_DIR}/.build/release/cc-pets" --install-claude-hooks "${PROJECT_DIR}/.build/release/cc-pets" >/dev/null
node -e '
  const fs = require("fs");
  const config = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
  if (config.statusLine.command !== process.argv[2]) process.exit(1);
  if (!fs.readFileSync(process.argv[2], "utf8").includes("# CC Pets created this status line script")) process.exit(1);
' "${CLAUDE_EMPTY_TMP}/settings.json" "${CLAUDE_EMPTY_TMP}/statusline-command.sh"
HOME="$(agent_home_for "${CLAUDE_EMPTY_TMP}" "${CLAUDE_EMPTY_TMP}/codex")" \
  "${PROJECT_DIR}/.build/release/cc-pets" --uninstall-integrations >/dev/null
node -e '
  const fs = require("fs");
  const config = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
  if (config.statusLine || fs.existsSync(process.argv[2])) process.exit(1);
' "${CLAUDE_EMPTY_TMP}/settings.json" "${CLAUDE_EMPTY_TMP}/statusline-command.sh"
print "Claude Code 空 status line 创建与卸载恢复测试通过"

UNINSTALL_TMP="$(mktemp -d /tmp/cc-pets-uninstall-test.XXXXXX)"
mkdir -p "${UNINSTALL_TMP}/bin" "${UNINSTALL_TMP}/codex" "${UNINSTALL_TMP}/claude" "${UNINSTALL_TMP}/zdot"
print -r -- '{"hooks":{"PreToolUse":[{"hooks":[{"type":"command","command":"existing-codex-hook"},{"type":"command","command":"CODEX_PET_AGENT_HOOK=1 '\''/old/.build/release/codex-pet'\'' --hook"},{"type":"command","command":"CODEX_PET_AGENT_HOOK=1 /other/tool --hook"}]}]}}' > "${UNINSTALL_TMP}/codex/hooks.json"
UNINSTALL_STATUS_SCRIPT="${UNINSTALL_TMP}/claude/statusline-command.sh"
print -r -- '#!/bin/zsh
/bin/cat >/dev/null
print -n original-status' > "${UNINSTALL_STATUS_SCRIPT}"
chmod +x "${UNINSTALL_STATUS_SCRIPT}"
node -e '
  const fs = require("fs");
  const script = process.argv[2];
  const encoded = Buffer.from(script).toString("base64");
  const quote = String.fromCharCode(39);
  const config = {
    statusLine: { type: "command", command: `CLAUDE_PET_STATUS_LINE=1 ${quote}/old/package/bin/claude-statusline-with-pet${quote} ${quote}${encoded}${quote}`, refreshInterval: 60 },
    hooks: { PreToolUse: [{ hooks: [
      { type: "command", command: "existing-claude-hook" },
      { type: "command", command: `CLAUDE_PET_AGENT_HOOK=1 ${quote}/old/.build/release/codex-pet${quote} --hook` },
      { type: "command", command: "CLAUDE_PET_AGENT_HOOK=1 /other/tool --hook" }
    ] }] }
  };
  fs.writeFileSync(process.argv[1], JSON.stringify(config));
' "${UNINSTALL_TMP}/claude/settings.json" "${UNINSTALL_STATUS_SCRIPT}"
print -r -- 'export KEEP_ME=1
# >>> codex-pet >>>
alias codex=/tmp/old-codex-with-pet
# <<< codex-pet <<<
# >>> claude-pet >>>
alias claude=/tmp/old-claude-with-pet
# <<< claude-pet <<<
# >>> cc-pets-codex >>>
alias codex=/tmp/codex-with-pet
# <<< cc-pets-codex <<<
# >>> cc-pets-claude >>>
alias claude=/tmp/claude-with-pet
# <<< cc-pets-claude <<<' > "${UNINSTALL_TMP}/zdot/.zshrc"
print -r -- '#!/bin/zsh
exit 1' > "${UNINSTALL_TMP}/bin/pgrep"
chmod +x "${UNINSTALL_TMP}/bin/pgrep"
UNINSTALL_HOME="$(agent_home_for "${UNINSTALL_TMP}/claude" "${UNINSTALL_TMP}/codex")"
HOME="${UNINSTALL_HOME}" CODEX_HOME="${UNINSTALL_TMP}/codex" CLAUDE_CONFIG_DIR="${UNINSTALL_TMP}/claude" \
  ZDOTDIR="${UNINSTALL_TMP}/zdot" CC_PETS_APPLICATIONS_DIR="${UNINSTALL_TMP}/Applications" \
  CC_PETS_APPLICATION_SUPPORT_DIR="${UNINSTALL_TMP}/Application Support" \
  CC_PETS_SHIM_DIR="${UNINSTALL_TMP}/shims" \
  PATH="${UNINSTALL_TMP}/bin:${PATH}" \
  "${PROJECT_DIR}/scripts/install-shell-integration.sh" >/dev/null
[[ -x "${UNINSTALL_TMP}/Applications/CC Pets.app/Contents/MacOS/cc-pets" ]]
UNINSTALL_CODEX_SHIM="${UNINSTALL_TMP}/shims/codex"
UNINSTALL_CLAUDE_SHIM="${UNINSTALL_TMP}/shims/claude"
[[ -L "${UNINSTALL_CODEX_SHIM}" && "${UNINSTALL_CODEX_SHIM:A}" == "${PROJECT_DIR}/bin/codex-with-pet" ]]
[[ -L "${UNINSTALL_CLAUDE_SHIM}" && "${UNINSTALL_CLAUDE_SHIM:A}" == "${PROJECT_DIR}/bin/claude-with-pet" ]]
node -e '
  const fs = require("fs");
  const codex = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
  const claude = JSON.parse(fs.readFileSync(process.argv[2], "utf8"));
  const rc = fs.readFileSync(process.argv[3], "utf8");
  const statusScript = fs.readFileSync(process.argv[4], "utf8");
  const codexCommands = Object.values(codex.hooks || {}).flat().flatMap(group => group.hooks || []).map(hook => hook.command);
  const claudeCommands = Object.values(claude.hooks || {}).flat().flatMap(group => group.hooks || []).map(hook => hook.command);
  if (codexCommands.filter(command => command?.includes("CC_PETS_CODEX_AGENT_HOOK=1")).length !== 9) process.exit(1);
  if (codexCommands.some(command => command?.includes("/.build/release/codex-pet"))) process.exit(1);
  if (!codexCommands.includes("CODEX_PET_AGENT_HOOK=1 /other/tool --hook")) process.exit(1);
  if (claudeCommands.filter(command => command?.includes("CC_PETS_CLAUDE_AGENT_HOOK=1")).length !== 14) process.exit(1);
  if (claudeCommands.some(command => command?.includes("/.build/release/codex-pet"))) process.exit(1);
  if (!claudeCommands.includes("CLAUDE_PET_AGENT_HOOK=1 /other/tool --hook")) process.exit(1);
  if (claude.statusLine.command !== process.argv[4]) process.exit(1);
  if ((statusScript.match(/# >>> cc-pets-statusline >>>/g) || []).length !== 1) process.exit(1);
  if (!rc.includes("# >>> cc-pets-shims >>>")) process.exit(1);
  if (!rc.includes("typeset -U path") || !/path=\(.*shims .*\$path\)/.test(rc)) process.exit(1);
  // alias 区分大小写，挡不住 Claude / CODEX 这些写法；升级时老段落必须被迁移掉，
  // 否则 alias 仍会抢在 shim 前面命中小写调用，两套机制并存难以排查。
  if (/cc-pets-codex|cc-pets-claude|codex-pet|claude-pet/.test(rc)) process.exit(1);
  if (/^alias (codex|claude)=/m.test(rc)) process.exit(1);
' "${UNINSTALL_TMP}/codex/hooks.json" "${UNINSTALL_TMP}/claude/settings.json" "${UNINSTALL_TMP}/zdot/.zshrc" "${UNINSTALL_STATUS_SCRIPT}"
# 父进程里已有一个排在后面的 shim 是 macOS 终端恢复会话时的常见情况。
# 重新加载 .zshrc 必须把它移到首位，且不留下重复项。
PATH="/usr/bin:${UNINSTALL_TMP}/shims:/bin" \
  ZDOTDIR="${UNINSTALL_TMP}/zdot" CC_PETS_SHIM_DIR="${UNINSTALL_TMP}/shims" \
  /bin/zsh -c '
    source "${ZDOTDIR}/.zshrc"
    [[ "${path[1]}" == "${CC_PETS_SHIM_DIR}" ]]
    matches=("${(@M)path:#${CC_PETS_SHIM_DIR}}")
    (( ${#matches} == 1 ))
  '
HOME="${UNINSTALL_HOME}" CODEX_HOME="${UNINSTALL_TMP}/codex" CLAUDE_CONFIG_DIR="${UNINSTALL_TMP}/claude" \
  ZDOTDIR="${UNINSTALL_TMP}/zdot" CC_PETS_SKIP_APP_STOP=1 \
  CC_PETS_SHIM_DIR="${UNINSTALL_TMP}/shims" \
  "${PROJECT_DIR}/scripts/uninstall-shell-integration.sh" >/dev/null
HOME="${UNINSTALL_HOME}" CODEX_HOME="${UNINSTALL_TMP}/codex" CLAUDE_CONFIG_DIR="${UNINSTALL_TMP}/claude" \
  ZDOTDIR="${UNINSTALL_TMP}/zdot" CC_PETS_SKIP_APP_STOP=1 \
  CC_PETS_SHIM_DIR="${UNINSTALL_TMP}/shims" \
  "${PROJECT_DIR}/scripts/uninstall-shell-integration.sh" >/dev/null
node -e '
  const fs = require("fs");
  const codex = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
  const claude = JSON.parse(fs.readFileSync(process.argv[2], "utf8"));
  const rc = fs.readFileSync(process.argv[3], "utf8");
  const statusScript = fs.readFileSync(process.argv[4], "utf8");
  const codexCommands = Object.values(codex.hooks || {}).flat().flatMap(group => group.hooks || []).map(hook => hook.command);
  const claudeCommands = Object.values(claude.hooks || {}).flat().flatMap(group => group.hooks || []).map(hook => hook.command);
  if (!codexCommands.includes("existing-codex-hook") || !codexCommands.includes("CODEX_PET_AGENT_HOOK=1 /other/tool --hook")) process.exit(1);
  if (codexCommands.some(command => command?.includes("CC_PETS_CODEX_AGENT_HOOK=1"))) process.exit(1);
  if (!claudeCommands.includes("existing-claude-hook") || !claudeCommands.includes("CLAUDE_PET_AGENT_HOOK=1 /other/tool --hook")) process.exit(1);
  if (claudeCommands.some(command => command?.includes("CC_PETS_CLAUDE_AGENT_HOOK=1"))) process.exit(1);
  if (claude.statusLine.command !== process.argv[4] || claude.statusLine.refreshInterval !== 60) process.exit(1);
  if (statusScript.includes("cc-pets-statusline") || !statusScript.includes("print -n original-status")) process.exit(1);
  if (!rc.includes("export KEEP_ME=1") || /cc-pets-shims|cc-pets-codex|cc-pets-claude|codex-pet|claude-pet/.test(rc)) process.exit(1);
' "${UNINSTALL_TMP}/codex/hooks.json" "${UNINSTALL_TMP}/claude/settings.json" "${UNINSTALL_TMP}/zdot/.zshrc" "${UNINSTALL_STATUS_SCRIPT}"
# shim 留在 PATH 里而包已被卸载，敲 claude 会得到"命令存在但跑不起来"，比没装还糟。
[[ ! -L "${UNINSTALL_TMP}/shims/codex" && ! -L "${UNINSTALL_TMP}/shims/claude" ]]
[[ ! -d "${UNINSTALL_TMP}/shims" ]]
print "新旧安装集成迁移、可逆卸载与幂等测试通过"

# ---- 缓存清理与完整卸载 ----
CLEAN_TMP="$(mktemp -d /tmp/cc-pets-clean-test.XXXXXX)"
mkdir -p "${CLEAN_TMP}/state/cc-pets-$(id -u)-clients" \
  "${CLEAN_TMP}/Application Support/CC Pets" "${CLEAN_TMP}/.build/clang-cache"
print old-event > "${CLEAN_TMP}/state/cc-pets-$(id -u)-agent-events.ndjson"
print old-usage > "${CLEAN_TMP}/state/cc-pets-$(id -u)-claude-usage.json"
print old-live > "${CLEAN_TMP}/state/cc-pets-$(id -u)-codex-live-usage.json"
print usage-lock > "${CLEAN_TMP}/state/cc-pets-$(id -u)-claude-usage.json.lock"
print lock > "${CLEAN_TMP}/state/cc-pets-$(id -u).lock"
print Codex > "${CLEAN_TMP}/state/cc-pets-$(id -u)-clients/999999"
print history > "${CLEAN_TMP}/Application Support/CC Pets/quota-history.json"
print updater > "${CLEAN_TMP}/Application Support/CC Pets/updater.json"
print log > "${CLEAN_TMP}/Application Support/CC Pets/update.log"
print cache > "${CLEAN_TMP}/.build/clang-cache/module"
# ~/.cc-pets 里只有素材清单缓存可清；素材和台词是用户数据，必须保留。
mkdir -p "${CLEAN_TMP}/home/cache" "${CLEAN_TMP}/home/pets/boba"
print manifest > "${CLEAN_TMP}/home/cache/manifest-petdex.json"
print legacy > "${CLEAN_TMP}/home/cache/petdex-manifest.json"
print sprite > "${CLEAN_TMP}/home/pets/boba/spritesheet.webp"
print phrases > "${CLEAN_TMP}/home/speech.txt"
CC_PETS_STATE_DIR="${CLEAN_TMP}/state" \
CC_PETS_APPLICATION_SUPPORT_DIR="${CLEAN_TMP}/Application Support/CC Pets" \
CC_PETS_BUILD_CACHE_DIR="${CLEAN_TMP}/.build/clang-cache" \
CC_PETS_HOME="${CLEAN_TMP}/home" \
  "${PROJECT_DIR}/.build/release/cc-pets" --clean >/dev/null
[[ ! -e "${CLEAN_TMP}/home/cache" ]]
[[ -e "${CLEAN_TMP}/home/pets/boba/spritesheet.webp" ]]
[[ -e "${CLEAN_TMP}/home/speech.txt" ]]
[[ ! -e "${CLEAN_TMP}/state/cc-pets-$(id -u)-agent-events.ndjson" ]]
[[ ! -e "${CLEAN_TMP}/state/cc-pets-$(id -u)-claude-usage.json" ]]
[[ ! -e "${CLEAN_TMP}/state/cc-pets-$(id -u)-codex-live-usage.json" ]]
# 锁文件必须长期保留；即使桌宠没运行，Claude statusline 仍可能持有它。
[[ -e "${CLEAN_TMP}/state/cc-pets-$(id -u)-claude-usage.json.lock" ]]
[[ ! -e "${CLEAN_TMP}/state/cc-pets-$(id -u).lock" ]]
[[ ! -e "${CLEAN_TMP}/state/cc-pets-$(id -u)-clients" ]]
[[ ! -e "${CLEAN_TMP}/Application Support/CC Pets/update.log" ]]
[[ ! -e "${CLEAN_TMP}/.build/clang-cache" ]]
[[ -e "${CLEAN_TMP}/Application Support/CC Pets/quota-history.json" ]]
[[ -e "${CLEAN_TMP}/Application Support/CC Pets/updater.json" ]]
print "安全缓存清理边界测试通过"

# 桌宠未运行不代表 Claude statusline 没在写额度。清理拿不到额度锁时必须保留缓存，
# 更不能 unlink 正被持有的锁，否则后来者会创建新 inode、两批写者同时进入临界区。
LOCK_HELPER="$SHIM_GUARD_TMP/lock-helper"
cc_pets_compile -mmacosx-version-min=13.0 "$PROJECT_DIR/tests/lock-helper.c" -o "$LOCK_HELPER"
CLEAN_LOCK_TMP="$(mktemp -d /tmp/cc-pets-clean-lock-test.XXXXXX)"
mkdir -p "${CLEAN_LOCK_TMP}/state" "${CLEAN_LOCK_TMP}/Application Support/CC Pets" \
  "${CLEAN_LOCK_TMP}/.build/clang-cache"
CLEAN_LOCK_USAGE="${CLEAN_LOCK_TMP}/state/cc-pets-$(id -u)-claude-usage.json"
CLEAN_LOCK_FILE="${CLEAN_LOCK_USAGE}.lock"
print usage > "${CLEAN_LOCK_USAGE}"
"$LOCK_HELPER" "${CLEAN_LOCK_FILE}" "${CLEAN_LOCK_TMP}/ready" &
CLEAN_QUOTA_LOCK_PID=$!
for _ in {1..100}; do
  [[ -e "${CLEAN_LOCK_TMP}/ready" ]] && break
  sleep 0.01
done
CC_PETS_STATE_DIR="${CLEAN_LOCK_TMP}/state" \
CC_PETS_APPLICATION_SUPPORT_DIR="${CLEAN_LOCK_TMP}/Application Support/CC Pets" \
CC_PETS_BUILD_CACHE_DIR="${CLEAN_LOCK_TMP}/.build/clang-cache" \
  "${PROJECT_DIR}/.build/release/cc-pets" --clean >/dev/null
[[ -e "${CLEAN_LOCK_USAGE}" && -e "${CLEAN_LOCK_FILE}" ]]
kill "${CLEAN_QUOTA_LOCK_PID}" 2>/dev/null || true
wait "${CLEAN_QUOTA_LOCK_PID}" 2>/dev/null || true
CC_PETS_STATE_DIR="${CLEAN_LOCK_TMP}/state" \
CC_PETS_APPLICATION_SUPPORT_DIR="${CLEAN_LOCK_TMP}/Application Support/CC Pets" \
CC_PETS_BUILD_CACHE_DIR="${CLEAN_LOCK_TMP}/.build/clang-cache" \
  "${PROJECT_DIR}/.build/release/cc-pets" --clean >/dev/null
[[ ! -e "${CLEAN_LOCK_USAGE}" && -e "${CLEAN_LOCK_FILE}" ]]
# 没有额度缓存时不该为了加锁凭空造出一个锁文件——它此后永不删除，等于清理留下了残留。
rm -f "${CLEAN_LOCK_FILE}"
CC_PETS_STATE_DIR="${CLEAN_LOCK_TMP}/state" \
CC_PETS_APPLICATION_SUPPORT_DIR="${CLEAN_LOCK_TMP}/Application Support/CC Pets" \
CC_PETS_BUILD_CACHE_DIR="${CLEAN_LOCK_TMP}/.build/clang-cache" \
  "${PROJECT_DIR}/.build/release/cc-pets" --clean >/dev/null
if [[ -e "${CLEAN_LOCK_FILE}" ]]; then
  print -u2 "没有额度缓存时 --clean 凭空创建了额度写锁"
  exit 1
fi
print "额度缓存清理写锁并发保护测试通过"

UNSAFE_CLEAN_TMP="$(mktemp -d /tmp/cc-pets-unsafe-clean-test.XXXXXX)"
mkdir -p "${UNSAFE_CLEAN_TMP}/state" "${UNSAFE_CLEAN_TMP}/unrelated" \
  "${UNSAFE_CLEAN_TMP}/.build/clang-cache"
print keep > "${UNSAFE_CLEAN_TMP}/unrelated/keep"
print event > "${UNSAFE_CLEAN_TMP}/state/cc-pets-$(id -u)-agent-events.ndjson"
if CC_PETS_STATE_DIR="${UNSAFE_CLEAN_TMP}/state" \
    CC_PETS_APPLICATION_SUPPORT_DIR="${UNSAFE_CLEAN_TMP}/unrelated" \
    CC_PETS_BUILD_CACHE_DIR="${UNSAFE_CLEAN_TMP}/.build/clang-cache" \
    "${PROJECT_DIR}/.build/release/cc-pets" --clean >/dev/null 2>&1; then
  print -u2 "clean 不应接受非 CC Pets 应用数据目录"
  exit 1
fi
[[ -e "${UNSAFE_CLEAN_TMP}/unrelated/keep" ]]
[[ -e "${UNSAFE_CLEAN_TMP}/state/cc-pets-$(id -u)-agent-events.ndjson" ]]

if CC_PETS_STATE_DIR="${UNSAFE_CLEAN_TMP}/state" \
    CC_PETS_APPLICATION_SUPPORT_DIR="${UNSAFE_CLEAN_TMP}/Application Support/CC Pets" \
    CC_PETS_BUILD_CACHE_DIR="${UNSAFE_CLEAN_TMP}/unrelated" \
    "${PROJECT_DIR}/.build/release/cc-pets" --clean >/dev/null 2>&1; then
  print -u2 "clean 不应接受非 .build/clang-cache 构建缓存目录"
  exit 1
fi
[[ -e "${UNSAFE_CLEAN_TMP}/unrelated/keep" ]]
print "清理路径越界保护测试通过"

ACTIVE_CLEAN_TMP="$(mktemp -d /tmp/cc-pets-active-clean-test.XXXXXX)"
ACTIVE_LOCK="${ACTIVE_CLEAN_TMP}/cc-pets-$(id -u).lock"
"$LOCK_HELPER" "${ACTIVE_LOCK}" "${ACTIVE_CLEAN_TMP}/ready" &
ACTIVE_LOCK_PID=$!
for _ in {1..100}; do
  [[ -e "${ACTIVE_CLEAN_TMP}/ready" ]] && break
  sleep 0.01
done
if CC_PETS_STATE_DIR="${ACTIVE_CLEAN_TMP}" \
    CC_PETS_APPLICATION_SUPPORT_DIR="${ACTIVE_CLEAN_TMP}/support" \
    CC_PETS_BUILD_CACHE_DIR="${ACTIVE_CLEAN_TMP}/cache" \
    "${PROJECT_DIR}/.build/release/cc-pets" --clean >/dev/null 2>&1; then
  print -u2 "桌宠运行时 clean 不应删除正在使用的状态文件"
  kill "${ACTIVE_LOCK_PID}" 2>/dev/null || true
  exit 1
fi
kill "${ACTIVE_LOCK_PID}" 2>/dev/null || true
wait "${ACTIVE_LOCK_PID}" 2>/dev/null || true
[[ -e "${ACTIVE_LOCK}" ]]
print "运行中清理保护测试通过"

STALE_TMP="$(mktemp -d /tmp/cc-pets-stale-state-test.XXXXXX)"
print stale-event > "${STALE_TMP}/cc-pets-$(id -u)-agent-events.ndjson"
print stale-usage > "${STALE_TMP}/cc-pets-$(id -u)-claude-usage.json"
# 写锁创建后 mtime 不再更新，按 7 天判据它总是"过期"的。删掉一个正被持有的锁会让
# 后来者 open 出新 inode，互斥直接失效，所以启动清理必须放过它。
print stale-lock > "${STALE_TMP}/cc-pets-$(id -u)-claude-usage.json.lock"
touch -t 202001010000 "${STALE_TMP}/cc-pets-$(id -u)-agent-events.ndjson" \
  "${STALE_TMP}/cc-pets-$(id -u)-claude-usage.json" \
  "${STALE_TMP}/cc-pets-$(id -u)-claude-usage.json.lock"
cc_pets_compile -fobjc-arc -mmacosx-version-min=13.0 \
  "${PET_INCLUDE_FLAGS[@]}" -framework Foundation \
  "${PET_SRC[CCPetsPaths.m]:?}" \
  "${PET_SRC[CCPetsCleanup.m]:?}" \
  "${PET_SRC[CCPetsL10n.m]:?}" \
  "${PROJECT_DIR}/tests/cleanup-harness.m" \
  -o "${STALE_TMP}/cleanup-test"
CC_PETS_STATE_DIR="${STALE_TMP}" \
  "${STALE_TMP}/cleanup-test"
if rg -q 'stale-(event|usage)' "${STALE_TMP}" 2>/dev/null; then
  print -u2 "启动时没有清理超过 7 天的运行状态"
  exit 1
fi
if [[ ! -e "${STALE_TMP}/cc-pets-$(id -u)-claude-usage.json.lock" ]]; then
  print -u2 "启动清理删掉了额度写锁：持锁期间被删会让互斥失效，锁只能在 --clean 时删"
  exit 1
fi
print "过期运行状态启动清理测试通过"

PURGE_TMP="$(mktemp -d /tmp/cc-pets-purge-test.XXXXXX)"
mkdir -p "${PURGE_TMP}/state" "${PURGE_TMP}/Application Support/CC Pets" \
  "${PURGE_TMP}/Applications/CC Pets.app/Contents" "${PURGE_TMP}/zdot" \
  "${PURGE_TMP}/.build/clang-cache"
print -r -- '<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>CFBundleIdentifier</key><string>com.universewang.cc-pets</string></dict></plist>' \
  > "${PURGE_TMP}/Applications/CC Pets.app/Contents/Info.plist"
print data > "${PURGE_TMP}/Application Support/CC Pets/quota-history.json"
print event > "${PURGE_TMP}/state/cc-pets-$(id -u)-agent-events.ndjson"
print keep > "${PURGE_TMP}/keep"
mkdir -p "${PURGE_TMP}/home/pets/boba"
print sprite > "${PURGE_TMP}/home/pets/boba/spritesheet.webp"
print phrases > "${PURGE_TMP}/home/speech.txt"
print 'export KEEP_ME=1' > "${PURGE_TMP}/zdot/.zshrc"
PURGE_HOME="$(agent_home_for "${PURGE_TMP}/claude" "${PURGE_TMP}/codex")"
if HOME="${PURGE_HOME}" CODEX_HOME="${PURGE_TMP}/codex" CLAUDE_CONFIG_DIR="${PURGE_TMP}/claude" \
    ZDOTDIR="${PURGE_TMP}/zdot" CC_PETS_SKIP_APP_STOP=1 \
    "${PROJECT_DIR}/scripts/uninstall-shell-integration.sh" --purge </dev/null >/dev/null 2>&1; then
  print -u2 "非交互完整卸载缺少 --yes 时不应继续"
  exit 1
fi
[[ -e "${PURGE_TMP}/Application Support/CC Pets/quota-history.json" ]]
HOME="${PURGE_HOME}" CODEX_HOME="${PURGE_TMP}/codex" CLAUDE_CONFIG_DIR="${PURGE_TMP}/claude" \
ZDOTDIR="${PURGE_TMP}/zdot" CC_PETS_SKIP_APP_STOP=1 \
CC_PETS_STATE_DIR="${PURGE_TMP}/state" \
CC_PETS_APPLICATIONS_DIR="${PURGE_TMP}/Applications" \
CC_PETS_APPLICATION_SUPPORT_DIR="${PURGE_TMP}/Application Support/CC Pets" \
CC_PETS_BUILD_CACHE_DIR="${PURGE_TMP}/.build/clang-cache" \
CC_PETS_HOME="${PURGE_TMP}/home" \
  "${PROJECT_DIR}/scripts/uninstall-shell-integration.sh" --purge --yes >/dev/null
[[ ! -e "${PURGE_TMP}/Application Support/CC Pets" ]]
[[ ! -e "${PURGE_TMP}/Applications/CC Pets.app" ]]
[[ ! -e "${PURGE_TMP}/state/cc-pets-$(id -u)-agent-events.ndjson" ]]
[[ -e "${PURGE_TMP}/keep" ]]
# 帮助与确认文案承诺保留 ~/.cc-pets 的素材与台词。
[[ -e "${PURGE_TMP}/home/pets/boba/spritesheet.webp" ]]
[[ -e "${PURGE_TMP}/home/speech.txt" ]]
print "带确认的完整卸载边界测试通过"

# ---- cc-pets doctor / paths：只读诊断 ----
test_phase '诊断、账号与额度历史'
DOCTOR_TMP="$(mktemp -d /tmp/cc-pets-doctor-test.XXXXXX)"
mkdir -p "${DOCTOR_TMP}/claude" "${DOCTOR_TMP}/codex" "${DOCTOR_TMP}/zdot" "${DOCTOR_TMP}/bin" \
  "${DOCTOR_TMP}/state" "${DOCTOR_TMP}/support" "${DOCTOR_TMP}/home" "${DOCTOR_TMP}/Applications"
print -r -- '#!/bin/sh
exit 0' > "${DOCTOR_TMP}/bin/codex"
cp "${DOCTOR_TMP}/bin/codex" "${DOCTOR_TMP}/bin/claude"
chmod +x "${DOCTOR_TMP}/bin/codex" "${DOCTOR_TMP}/bin/claude"
DOCTOR_HOME="$(agent_home_for "${DOCTOR_TMP}/claude" "${DOCTOR_TMP}/codex")"
doctor_env() {
  env HOME="${DOCTOR_HOME}" CC_PETS_STATE_DIR="${DOCTOR_TMP}/state" \
    CC_PETS_APPLICATION_SUPPORT_DIR="${DOCTOR_TMP}/support" \
    CC_PETS_HOME="${DOCTOR_TMP}/home" \
    CC_PETS_PETS_DIR="${DOCTOR_TMP}/home/pets" \
    CC_PETS_SHIM_DIR="${DOCTOR_TMP}/shims" \
    CC_PETS_APPLICATIONS_DIR="${DOCTOR_TMP}/Applications" \
    CLAUDE_CONFIG_DIR="${DOCTOR_TMP}/claude" CODEX_HOME="${DOCTOR_TMP}/codex" \
    ZDOTDIR="${DOCTOR_TMP}/zdot" PATH="${DOCTOR_PATH}" \
    CODEX_REAL_BIN="${DOCTOR_TMP}/bin/codex" CLAUDE_REAL_BIN="${DOCTOR_TMP}/bin/claude" \
    "$@"
}

# 本机装了 agy 时 doctor 会把它算作已安装的 CLI。这一段只验证 Claude / Codex，
# 所以从 PATH 里去掉含 agy 的目录，结果不随开发机环境变化。
typeset -a doctor_path_entries=()
for doctor_path_entry in ${(s.:.)PATH}; do
  [[ -x "${doctor_path_entry}/agy" ]] || doctor_path_entries+=("${doctor_path_entry}")
done
DOCTOR_PATH="${(j.:.)doctor_path_entries}"

# paths --json：环境变量覆盖生效，不存在的条目 bytes 为 null。
doctor_env "${PROJECT_DIR}/.build/release/cc-pets" paths --json > "${DOCTOR_TMP}/paths.json"
node -e '
  const document = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8"));
  const items = Object.fromEntries(document.groups.flatMap((group) => group.items).map((item) => [item.label, item]));
  const root = process.argv[2];
  if (items["应用数据目录"].path !== `${root}/support`) process.exit(1);
  if (items["桌宠素材"].path !== `${root}/home/pets`) process.exit(2);
  if (items["素材清单缓存"].path !== `${root}/home/cache`) process.exit(3);
  // 配置路径固定为官方 Home（这里挂到 DOCTOR_TMP/claude），以 ~ 开头显示。
  if (items["Claude Code 配置"].path !== "~/.claude/settings.json") process.exit(4);
  if (items["额度历史"].bytes !== null) process.exit(5);
  if (items["应用数据目录"].bytes !== 0) process.exit(6);
' "${DOCTOR_TMP}/paths.json" "${DOCTOR_TMP}"
doctor_env "${PROJECT_DIR}/.build/release/cc-pets" paths | grep -q "用户内容（clean 与 --purge 都保留）"

# 什么都没装：Hooks 缺失算错误，退出码 1，并给出修复命令。doctor 只检查已登记的 Home，
# 先像 cc-pets install 那样登记官方默认 Home（这里挂到 DOCTOR_TMP 下）。
doctor_env "${PROJECT_DIR}/.build/release/cc-pets" profile ensure-defaults >/dev/null
if doctor_env "${PROJECT_DIR}/.build/release/cc-pets" doctor > "${DOCTOR_TMP}/empty.txt"; then
  print -u2 "未安装集成时 doctor 应以非零退出"
  exit 1
fi
grep -q "❌ claude Hooks 未安装" "${DOCTOR_TMP}/empty.txt"
grep -q "❌ codex Hooks 未安装" "${DOCTOR_TMP}/empty.txt"
grep -q "→ cc-pets install" "${DOCTOR_TMP}/empty.txt"

# 装好 Hooks、status line 与 shim 后全部通过；doctor 不得修改任何配置。
doctor_env "${PROJECT_DIR}/.build/release/cc-pets" --install-claude-hooks "${PROJECT_DIR}/.build/release/cc-pets" >/dev/null
doctor_env "${PROJECT_DIR}/.build/release/cc-pets" --install-codex-hooks "${PROJECT_DIR}/.build/release/cc-pets" >/dev/null
mkdir -p "${DOCTOR_TMP}/shims"
ln -s "${PROJECT_DIR}/bin/codex-with-pet" "${DOCTOR_TMP}/shims/codex"
ln -s "${PROJECT_DIR}/bin/claude-with-pet" "${DOCTOR_TMP}/shims/claude"
ln -s "${PROJECT_DIR}/bin/agy-with-pet" "${DOCTOR_TMP}/shims/agy"
print -r -- '# >>> cc-pets-shims >>>
# <<< cc-pets-shims <<<' > "${DOCTOR_TMP}/zdot/.zshrc"
DOCTOR_SNAPSHOT="$(cat "${DOCTOR_TMP}/claude/settings.json" "${DOCTOR_TMP}/codex/hooks.json" | shasum)"
doctor_env PATH="${DOCTOR_TMP}/shims:${DOCTOR_PATH}" \
  "${PROJECT_DIR}/.build/release/cc-pets" doctor > "${DOCTOR_TMP}/installed.txt"
grep -q "✅ claude Hooks 已安装（14 个事件）" "${DOCTOR_TMP}/installed.txt"
grep -q "✅ codex Hooks 已安装（9 个事件）" "${DOCTOR_TMP}/installed.txt"
grep -q "✅ Claude status line 已接入额度采集" "${DOCTOR_TMP}/installed.txt"
grep -q "✅ shim 完整" "${DOCTOR_TMP}/installed.txt"
grep -q "✅ PATH 中 shim 目录排在最前" "${DOCTOR_TMP}/installed.txt"
! grep -q "❌" "${DOCTOR_TMP}/installed.txt"
[[ "$(cat "${DOCTOR_TMP}/claude/settings.json" "${DOCTOR_TMP}/codex/hooks.json" | shasum)" == "${DOCTOR_SNAPSHOT}" ]]

# 包被挪走后 Hooks 指向旧位置：报警告而不是"已安装"。
node -e '
  const fs = require("fs");
  const file = process.argv[1];
  const config = JSON.parse(fs.readFileSync(file, "utf8"));
  config.hooks.Stop[0].hooks[0].command = "CC_PETS_CODEX_AGENT_HOOK=1 '"'"'/moved/away/.build/release/cc-pets'"'"' --hook";
  fs.writeFileSync(file, JSON.stringify(config));
' "${DOCTOR_TMP}/codex/hooks.json"
doctor_env PATH="${DOCTOR_TMP}/shims:${DOCTOR_PATH}" \
  "${PROJECT_DIR}/.build/release/cc-pets" doctor > "${DOCTOR_TMP}/stale.txt"
grep -q "⚠️  codex Hooks 中有 1 条指向其他位置的 cc-pets" "${DOCTOR_TMP}/stale.txt"

# 当前终端还没加载 shim：提示 source 而不是报错。
doctor_env PATH="/usr/bin:/bin" \
  "${PROJECT_DIR}/.build/release/cc-pets" doctor > "${DOCTOR_TMP}/no-path.txt"
grep -q "当前终端的 PATH 里没有 shim 目录" "${DOCTOR_TMP}/no-path.txt"

# 走 bin/cc-pets 入口，并出现在帮助里。
doctor_env "${PROJECT_DIR}/bin/cc-pets" paths --json | node -e 'JSON.parse(require("fs").readFileSync(0, "utf8"))'
"${PROJECT_DIR}/bin/cc-pets" --help | grep -q "cc-pets doctor"

# ---- cc-pets open：从终端打开主窗口 ----
# 帮助里有；页面参数在发通知 / 拉起 App 之前就校验，拼错的页面不该启动任何东西。
"${PROJECT_DIR}/bin/cc-pets" --help | grep -q "cc-pets open"
for page in overview sessions bridge usage pet alerts general diagnostics; do
  doctor_env "${PROJECT_DIR}/.build/release/cc-pets" open --help | grep -q "${page}"
done
if doctor_env "${PROJECT_DIR}/.build/release/cc-pets" open no-such-page >/dev/null 2>&1; then
  print -u2 "未知页面应以非零退出"
  exit 1
fi
# 设置拆成三页之前只有一个 settings 页；旧名字还认，换成「宠物」页再往下传，不在帮助里列出。
grep -q '\[page isEqualToString:@"settings"\]) return CCPetsMainWindowPagePet' \
  "${PET_SRC[CCPetsMainWindow.m]:?}"
grep -q 'CCPetsMainWindowResolvePage(page)' "${PET_SRC[CCPetsOpenCommand.m]:?}"
# 桌宠没在运行且找不到 App：报错退出，不乱启动。复制一份二进制到 .build/release 之外，
# 免得它按相对位置找到真正的开发版 App 并把它拉起来。
cp "${PROJECT_DIR}/.build/release/cc-pets" "${DOCTOR_TMP}/bin/cc-pets-copy"
if doctor_env "${DOCTOR_TMP}/bin/cc-pets-copy" open settings >/dev/null 2>&1; then
  print -u2 "桌宠未运行且没有 App 时 cc-pets open 应以非零退出"
  exit 1
fi
# 桌宠在运行（锁被占用）：只发通知，直接成功退出，不去找 App。
CC_PETS_STATE_DIR="$DOCTOR_TMP/state" CC_PETS_APPLICATIONS_DIR=/nonexistent \
  "$LOCK_HELPER" "$DOCTOR_TMP/state/cc-pets-$(id -u).lock" -- "$DOCTOR_TMP/bin/cc-pets-copy" open diagnostics
# 点 Dock 图标恢复最小化的主窗口，但 `open -g` 发来的 reopen（每开一个终端一次）不能把窗口弹出来：
# 只有 App 被激活（点 Dock 会激活，open -g 不会）时才恢复。
grep -A8 'applicationShouldHandleReopen' "${PET_SRC[CCPetsAppDelegate.m]:?}" \
  | grep -q 'if (NSApp.isActive) \[CCPetsMainWindowController restoreFromDock\]'
# AppDelegate 侧：用带 uid 的分布式通知，而不是 reopen 事件。
grep -q "CCPetsOpenWindowNotificationName" "${PET_SRC[CCPetsAppDelegate.m]:?}"
# 结构化结果：主窗口诊断页直接用 CCPetsDoctorSections()，不经过 CLI 文本。
# doctor 牵涉的模块太多，按全部源码（去掉 main.m）编进 harness。
DOCTOR_SECTIONS_SOURCES=("${PET_SOURCE_DIR}"/**/*.(m|c)(N))
DOCTOR_SECTIONS_SOURCES=("${(@)DOCTOR_SECTIONS_SOURCES:#*/main.m}")
IDLE_UI_TMP="$(mktemp -d /tmp/cc-pets-idle-test.XXXXXX)"
mkdir -p "${IDLE_UI_TMP}/home/.codex"
for mode in idle sheet; do
  "${PROJECT_DIR}/.build/release/cc-pets" --decode-pet-preview 9 144 "$mode" \
    < "${BUILTIN_PET_SRC}/spritesheet.webp" > "${IDLE_UI_TMP}/$mode.rgba"
done
node - "${IDLE_UI_TMP}" <<'NODE'
const fs = require("node:fs")
const assert = require("node:assert/strict")
const row = fs.readFileSync(process.argv[2] + "/idle.rgba")
const sheet = fs.readFileSync(process.argv[2] + "/sheet.rgba")
assert.equal(row.length, 133 * 8 * 144 * 4)
assert.equal(sheet.length, row.length * 9)
assert.ok(row.some(value => value !== 0))
assert.deepEqual(row, sheet.subarray(0, row.length))
NODE
cc_pets_compile -fobjc-arc -mmacosx-version-min=13.0 \
  "${PET_INCLUDE_FLAGS[@]}" -DCC_PETS_VERSION="\"0.0.0-test\"" \
  -framework Cocoa -framework CoreServices -framework ImageIO -framework CoreText -framework Security -framework IOKit \
  -framework QuartzCore -framework UserNotifications -lsqlite3 -lcompression \
  "${DOCTOR_SECTIONS_SOURCES[@]}" "${PROJECT_DIR}/tests/idle-lifecycle-harness.m" \
  -o "${IDLE_UI_TMP}/idle-test"
HOME="${IDLE_UI_TMP}/home" CC_PETS_STATE_DIR="${IDLE_UI_TMP}" CC_PETS_HOME="${IDLE_UI_TMP}/bridge" \
  PATH=/usr/bin:/bin "${IDLE_UI_TMP}/idle-test" "${BUILTIN_PET_SRC}/spritesheet.webp"
cc_pets_compile -fobjc-arc -mmacosx-version-min=13.0 \
  "${PET_INCLUDE_FLAGS[@]}" \
  -DCC_PETS_VERSION="\"0.0.0-test\"" \
  -framework Cocoa -framework CoreServices -framework ImageIO -framework CoreText -framework Security -framework IOKit \
  -framework QuartzCore -framework UserNotifications -lsqlite3 -lcompression \
  "${DOCTOR_SECTIONS_SOURCES[@]}" \
  "${PROJECT_DIR}/tests/doctor-sections-harness.m" \
  -o "${DOCTOR_TMP}/doctor-sections-test"
doctor_env PATH="${DOCTOR_TMP}/shims:${DOCTOR_PATH}" "${DOCTOR_TMP}/doctor-sections-test"
cc_pets_compile -fobjc-arc -mmacosx-version-min=13.0 \
  "${PET_INCLUDE_FLAGS[@]}" -DCC_PETS_VERSION="\"0.0.0-test\"" \
  -framework Cocoa -framework CoreServices -framework ImageIO -framework CoreText -framework Security -framework IOKit \
  -framework QuartzCore -framework UserNotifications -lsqlite3 -lcompression \
  "${DOCTOR_SECTIONS_SOURCES[@]}" "${PROJECT_DIR}/tests/slack-configuration-harness.m" \
  -o "${DOCTOR_TMP}/slack-configuration-test"
CC_PETS_HOME="${DOCTOR_TMP}/slack-home" CC_PETS_STATE_DIR="${DOCTOR_TMP}/slack-state" "${DOCTOR_TMP}/slack-configuration-test"
# 主窗口里的诊断跑在桌宠进程中，PATH 是桌宠启动时继承的（被 npm 拉起时 node 目录会插在最前），
# 和终端无关。PATH 顺序那一项在那里只能给提示，不能照着报警告。
DOCTOR_SHADOW="${DOCTOR_TMP}/shadow-node-bin"
mkdir -p "${DOCTOR_SHADOW}"
print -r -- '#!/bin/sh' > "${DOCTOR_SHADOW}/codex"
chmod +x "${DOCTOR_SHADOW}/codex"
doctor_env PATH="${DOCTOR_SHADOW}:${DOCTOR_TMP}/shims:${DOCTOR_PATH}" "${DOCTOR_TMP}/doctor-sections-test" shadow "${DOCTOR_SHADOW}"
# 本地版本来源：普通 checkout、worktree、npm 安装、npm link 和未知目录。
DOCTOR_PACKAGE_ROOT="${DOCTOR_TMP}/packages"
mkdir -p "${DOCTOR_PACKAGE_ROOT}/checkout/.git" "${DOCTOR_PACKAGE_ROOT}/worktree" \
  "${DOCTOR_PACKAGE_ROOT}/node_modules/cc-pets" "${DOCTOR_PACKAGE_ROOT}/archive" \
  "${DOCTOR_PACKAGE_ROOT}/linked/node_modules" "${DOCTOR_TMP}/Applications/CC Pets.app/Contents"
print 'gitdir: /unused/test-worktree' > "${DOCTOR_PACKAGE_ROOT}/worktree/.git"
ln -s "${DOCTOR_PACKAGE_ROOT}/worktree" "${DOCTOR_PACKAGE_ROOT}/linked/node_modules/cc-pets"
cat > "${DOCTOR_TMP}/Applications/CC Pets.app/Contents/Info.plist" <<'DOCTOR_PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>CFBundleShortVersionString</key><string>0.0.0-test</string></dict></plist>
DOCTOR_PLIST
for package_case in checkout worktree node_modules/cc-pets linked/node_modules/cc-pets archive; do
  case "${package_case}" in
    checkout|worktree|linked/*) package_en='local source package'; package_zh='本地源码包' ;;
    node_modules/*) package_en='local npm package'; package_zh='本地 npm 包' ;;
    *) package_en='local package'; package_zh='本地包' ;;
  esac
  print -r -- "${DOCTOR_PACKAGE_ROOT}/${package_case}" > "${DOCTOR_TMP}/support/package-dir"
  for package_match in mismatch match; do
    package_version='9.9.9'
    [[ "${package_match}" == match ]] && package_version='0.0.0-test'
    print -r -- "{\"version\":\"${package_version}\"}" > "${DOCTOR_PACKAGE_ROOT}/${package_case}/package.json"
    for package_language in en zh-Hans; do
      package_label="${package_en}"
      [[ "${package_language}" == zh-Hans ]] && package_label="${package_zh}"
      doctor_env CC_PETS_LANGUAGE="${package_language}" "${DOCTOR_TMP}/doctor-sections-test" \
        package "${package_label}" "${package_match}"
      doctor_env CC_PETS_LANGUAGE="${package_language}" "${DOCTOR_TMP}/doctor-sections-test" paths \
        > "${DOCTOR_TMP}/package-paths.json"
      node -e '
        const doc = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8"));
        if (!doc.groups.flatMap(g => g.items).some(i => i.label === process.argv[2])) process.exit(1);
      ' "${DOCTOR_TMP}/package-paths.json" "${package_label}"
    done
  done
done
rm "${DOCTOR_TMP}/support/package-dir" "${DOCTOR_TMP}/Applications/CC Pets.app/Contents/Info.plist"
print "doctor 本地包来源与版本提示双语测试通过"
print "doctor 与 paths 只读诊断测试通过"

# 添加 / 重新定位账号时的 Home 判定：带 sessions/ 的 Claude Home 不能被当成 Codex 登记。
# CCPetsProfiles 牵涉集成和 Bridge，沿用上面的全量源码。
PROFILE_HOME_TMP="$(mktemp -d /tmp/cc-pets-profile-home-test.XXXXXX)"
cc_pets_compile -fobjc-arc -mmacosx-version-min=13.0 \
  "${PET_INCLUDE_FLAGS[@]}" \
  -DCC_PETS_VERSION="\"0.0.0-test\"" \
  -framework Cocoa -framework CoreServices -framework ImageIO -framework CoreText -framework Security -framework IOKit \
  -framework QuartzCore -framework UserNotifications -lsqlite3 -lcompression \
  "${DOCTOR_SECTIONS_SOURCES[@]}" \
  "${PROJECT_DIR}/tests/profile-home-harness.m" \
  -o "${PROFILE_HOME_TMP}/profile-home-test"
"${PROFILE_HOME_TMP}/profile-home-test" "${PROFILE_HOME_TMP}/homes"
rm -rf "${PROFILE_HOME_TMP}"

FOREIGN_APP_TMP="$(mktemp -d /tmp/cc-pets-foreign-app-test.XXXXXX)"
mkdir -p "${FOREIGN_APP_TMP}/Applications/CC Pets.app/Contents"
print -r -- '<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>CFBundleIdentifier</key><string>com.example.foreign</string></dict></plist>' \
  > "${FOREIGN_APP_TMP}/Applications/CC Pets.app/Contents/Info.plist"
print keep > "${FOREIGN_APP_TMP}/Applications/CC Pets.app/keep"
if CC_PETS_APPLICATIONS_DIR="${FOREIGN_APP_TMP}/Applications" CC_PETS_SKIP_APP_STOP=1 \
    "${PROJECT_DIR}/scripts/uninstall-app.sh" >/dev/null 2>&1; then
  print -u2 "uninstall-app 不应删除同名但 Bundle ID 不匹配的应用"
  exit 1
fi
[[ -e "${FOREIGN_APP_TMP}/Applications/CC Pets.app/keep" ]]
print "同名非本项目应用删除保护测试通过"

DECOY_TMP="$(mktemp -d /tmp/cc-pets-decoy-config-test.XXXXXX)"
mkdir -p "${DECOY_TMP}/codex" "${DECOY_TMP}/claude"
print -r -- '{"hooks":{"PreToolUse":[{"hooks":[{"type":"command","command":"CODEX_PET_AGENT_HOOK=1 /other/tool --hook"}]}]}}' > "${DECOY_TMP}/codex/hooks.json"
print -r -- '{"statusLine":{"type":"command","command":"CLAUDE_PET_STATUS_LINE=1 /other/status-tool"},"hooks":{"PreToolUse":[{"hooks":[{"type":"command","command":"CLAUDE_PET_AGENT_HOOK=1 /other/tool --hook"}]}]}}' > "${DECOY_TMP}/claude/settings.json"
HOME="$(agent_home_for "${DECOY_TMP}/claude" "${DECOY_TMP}/codex")" \
  "${PROJECT_DIR}/.build/release/cc-pets" --uninstall-integrations >/dev/null
node -e '
  const fs = require("fs");
  const codex = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
  const claude = JSON.parse(fs.readFileSync(process.argv[2], "utf8"));
  const codexCommand = codex.hooks.PreToolUse[0].hooks[0].command;
  const claudeCommand = claude.hooks.PreToolUse[0].hooks[0].command;
  if (codexCommand !== "CODEX_PET_AGENT_HOOK=1 /other/tool --hook") process.exit(1);
  if (claudeCommand !== "CLAUDE_PET_AGENT_HOOK=1 /other/tool --hook") process.exit(1);
  if (claude.statusLine.command !== "CLAUDE_PET_STATUS_LINE=1 /other/status-tool") process.exit(1);
' "${DECOY_TMP}/codex/hooks.json" "${DECOY_TMP}/claude/settings.json"
print "同名标记的非 CC Pets 配置保留测试通过"

CLAUDE_USAGE_TMP="$(mktemp -d /tmp/cc-pets-claude-usage-test.XXXXXX)"
ORIGINAL_STATUS="$(print -rn -- 'printf original-status' | /usr/bin/base64)"
STATUS_OUTPUT="$(print -rn -- "{\"model\":{\"display_name\":\"Opus\"},\"rate_limits\":{\"five_hour\":{\"used_percentage\":23.5,\"resets_at\":${QUOTA_FUTURE_FIVE}},\"seven_day\":{\"used_percentage\":41.2,\"resets_at\":${QUOTA_FUTURE_WEEK}}}}" | CC_PETS_STATE_DIR="${CLAUDE_USAGE_TMP}" "${PROJECT_DIR}/bin/claude-statusline-with-pet" "${ORIGINAL_STATUS}")"
[[ "${STATUS_OUTPUT}" == "original-status" ]]
node -e '
  const fs = require("fs");
  const files = fs.readdirSync(process.argv[1]);
  const cache = JSON.parse(fs.readFileSync(`${process.argv[1]}/${files.find(name => name.endsWith("claude-usage.json"))}`, "utf8"));
  if (cache.five_hour.used_percentage !== 23.5 || cache.seven_day.used_percentage !== 41.2) process.exit(1);
' "${CLAUDE_USAGE_TMP}"
print "Claude 额度采集与原状态栏转发测试通过"

# statusline 配了 refreshInterval 时，每个开着的空闲会话每分钟都会重报自己最后一次响应里的
# 旧额度。活跃会话关掉之后，这些重报不能把面板顶回偏高的剩余；同一个会话的值变了才说明
# 拿到了新响应，那时用量下降（官方下调）必须收下。
QUOTA_STALE_TMP="$(mktemp -d /tmp/cc-pets-quota-stale-test.XXXXXX)"
QUOTA_STALE_FILE="${QUOTA_STALE_TMP}/cc-pets-$(id -u)-claude-usage.json"
record_quota() {  # $1=session_id $2=used_percentage
  print -rn -- "{\"session_id\":\"$1\",\"rate_limits\":{\"five_hour\":{\"used_percentage\":$2,\"resets_at\":${QUOTA_FUTURE_FIVE}}}}" | \
    CC_PETS_STATE_DIR="${QUOTA_STALE_TMP}" \
    "${PROJECT_DIR}/bin/claude-statusline-with-pet" "${ORIGINAL_STATUS}" >/dev/null
}
assert_quota() {  # $1=期望的 used_percentage $2=失败时的说明
  node -e '
    const fs = require("fs");
    const cache = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
    if (cache.five_hour.used_percentage !== Number(process.argv[2])) {
      console.error(`${process.argv[3]}：${cache.five_hour.used_percentage}`);
      process.exit(1);
    }
  ' "${QUOTA_STALE_FILE}" "$1" "$2"
}
record_quota idle 30
record_quota active 30
record_quota active 82
assert_quota 82 "活跃会话的新响应没有被收下"
# 空闲会话反复重报旧值：无论报多少次、隔多久，都不能顶掉更新的快照。
record_quota idle 30
record_quota idle 30
assert_quota 82 "空闲会话重报的旧快照顶掉了新快照"
# 上一版的逃生阀（上次接受超过 10 分钟就放行）必须不再生效。
node -e '
  const fs = require("fs");
  const cache = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
  cache.accepted_at = {five_hour: Date.now() / 1000 - 3600};
  cache.written_at = Date.now() / 1000 - 3600;
  fs.writeFileSync(process.argv[1], JSON.stringify(cache));
' "${QUOTA_STALE_FILE}"
record_quota idle 30
assert_quota 82 "上次接受很久以前时，空闲会话的旧快照被放行了"
# 第一次见到的会话来历不明，也只能按单调性判。
record_quota newcomer 10
assert_quota 82 "来历不明的会话把用量拉低了"
# 同一个会话的值变了，说明拿到了新响应：用量真的下降时必须收下。
record_quota active 60
assert_quota 60 "活跃会话新响应里的下调没有被收下"
print "配额快照空闲会话重报拒绝与下调放行测试通过"

# 7 天窗口是滚动的，resets_at 随旧用量滑出窗口不断前移，同一个窗口内前后两次上报差出
# 十几个小时都算正常。旧版判据把"resets_at 变了"一律当成窗口滚动、无条件接受归零，于是
# 一份 used 更低的旧快照就能把面板顶回高剩余（2026-08-19 实测 7 天窗口 93% → 98%，
# 下一次真实响应又改回 93%）。前移不等于滚动：旧窗口没到期就仍按用量单调性判。
QUOTA_ROLL_TMP="$(mktemp -d /tmp/cc-pets-quota-roll-test.XXXXXX)"
QUOTA_ROLL_FILE="${QUOTA_ROLL_TMP}/cc-pets-$(id -u)-claude-usage.json"
record_roll_quota() {  # $1=used_percentage $2=resets_at
  print -rn -- "{\"rate_limits\":{\"five_hour\":{\"used_percentage\":$1,\"resets_at\":$2}}}" | \
    CC_PETS_STATE_DIR="${QUOTA_ROLL_TMP}" \
    "${PROJECT_DIR}/bin/claude-statusline-with-pet" "${ORIGINAL_STATUS}" >/dev/null
}
assert_roll_quota() {  # $1=期望的 used_percentage $2=失败时的说明
  node -e '
    const fs = require("fs");
    const cache = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
    if (cache.five_hour.used_percentage !== Number(process.argv[2])) {
      console.error(`${process.argv[3]}：${cache.five_hour.used_percentage}`);
      process.exit(1);
    }
  ' "${QUOTA_ROLL_FILE}" "$1" "$2"
}
QUOTA_ROLL_NOW="$(date +%s)"
record_roll_quota 40 $(( QUOTA_ROLL_NOW + 3000 ))
record_roll_quota 5 $(( QUOTA_ROLL_NOW + 3600 ))
assert_roll_quota 40 "resets_at 前移的旧快照被当成窗口滚动收下了"

# resets_at 落在一个窗长之外的快照不可能属于当前 5 小时窗口。这种坏值哪怕来自更新的响应也
# 不能放行：一旦落盘，面板上的剩余额度和重置时间会一起错，要等到下一次真实响应才纠得回来。
record_roll_quota 5 $(( QUOTA_ROLL_NOW + 72000 ))
assert_roll_quota 40 "resets_at 超出窗长的快照被收下了"
record_roll_quota 5 $(( QUOTA_ROLL_NOW - 60 ))
assert_roll_quota 40 "resets_at 已经过期的快照被收下了"

# 反过来，旧窗口真的到期时归零是真的，必须收下。
node -e '
  const fs = require("fs");
  const cache = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
  cache.five_hour.resets_at = Math.floor(Date.now() / 1000) - 60;
  fs.writeFileSync(process.argv[1], JSON.stringify(cache));
' "${QUOTA_ROLL_FILE}"
record_roll_quota 5 $(( QUOTA_ROLL_NOW + 3000 ))
assert_roll_quota 5 "旧窗口到期后的归零快照被拒绝了"
print "配额快照窗口滚动误判与坏 resets_at 拒绝测试通过"

# 阻塞版 flock 没有超时：一个被 SIGSTOP 或卡在慢速卷上的写者会把之后每一次
# statusline 渲染永久挂住。拿不到锁必须放弃这次写入，并且状态栏照常输出。
#
# 判据是"有没有等满持锁时间"，不是"跑得够不够快"：重试上限只有 1 秒（50 × 20ms），
# 但 CI runner 负载高时进程启动本身就能吃掉好几秒，卡着秒级阈值会周期性误报。
# 所以把持锁拉到 30 秒、阈值放到 10 秒——真退化成阻塞版的话会等满 30 秒，
# 3 倍余量既容得下慢机器，又不会把真正的故障放过去。
QUOTA_LOCK_TMP="$(mktemp -d /tmp/cc-pets-quota-lock-test.XXXXXX)"
QUOTA_LOCK_FILE="${QUOTA_LOCK_TMP}/cc-pets-$(id -u)-claude-usage.json.lock"
"$LOCK_HELPER" "${QUOTA_LOCK_FILE}" "${QUOTA_LOCK_TMP}/ready" &
QUOTA_LOCK_PID=$!
for _ in {1..100}; do
  [[ -e "${QUOTA_LOCK_TMP}/ready" ]] && break
  sleep 0.01
done
QUOTA_LOCK_START="$(date +%s)"
LOCKED_OUTPUT="$(print -rn -- "{\"rate_limits\":{\"five_hour\":{\"used_percentage\":23.5,\"resets_at\":${QUOTA_FUTURE_FIVE}}}}" | \
  CC_PETS_STATE_DIR="${QUOTA_LOCK_TMP}" \
  "${PROJECT_DIR}/bin/claude-statusline-with-pet" "${ORIGINAL_STATUS}")"
QUOTA_LOCK_ELAPSED=$(( $(date +%s) - QUOTA_LOCK_START ))
kill "${QUOTA_LOCK_PID}" 2>/dev/null || true
wait "${QUOTA_LOCK_PID}" 2>/dev/null || true
if (( QUOTA_LOCK_ELAPSED >= 10 )); then
  print -u2 "锁被别人持有时 statusline 挂了 ${QUOTA_LOCK_ELAPSED}s：flock 必须是非阻塞加有限重试"
  exit 1
fi
[[ "${LOCKED_OUTPUT}" == "original-status" ]]
if [[ -e "${QUOTA_LOCK_TMP}/cc-pets-$(id -u)-claude-usage.json" ]]; then
  print -u2 "拿不到锁时不应无锁写入额度文件"
  exit 1
fi
print "额度写锁非阻塞与放弃写入测试通过"

HISTORY_TMP="$(mktemp -d /tmp/cc-pets-history-test.XXXXXX)"
HISTORY_OUTPUT="$(CC_PETS_APPLICATION_SUPPORT_DIR="${HISTORY_TMP}" \
  "${PROJECT_DIR}/.build/release/cc-pets" --history)"
print -r -- "${HISTORY_OUTPUT}" | node -e '
  let input = "";
  process.stdin.on("data", chunk => input += chunk);
  process.stdin.on("end", () => {
    const history = JSON.parse(input);
    if (history.schemaVersion !== 1 || !Array.isArray(history.samples)) process.exit(1);
  });
'
grep -Fq '15 * 60' "${PET_SOURCES[@]}"
grep -Fq '7 * 24 * 60 * 60' "${PET_SOURCES[@]}"
print "本地额度历史格式与采样间隔测试通过"

# 受限期间官方 rate_limits 仍会返回窗口百分比。一律丢掉的话，长期受限的 provider
# 在 7 天里攒不下一个历史点，趋势曲线只剩"当前"这一个点、画不出线。两个用例各用
# 一个独立的支持目录：RecordQuotaHistory 有 15 分钟采样闸门，同目录跑第二次必被拒。
QUOTA_HISTORY_TMP="$(mktemp -d /tmp/cc-pets-quota-history-test.XXXXXX)"
cc_pets_compile -fobjc-arc -mmacosx-version-min=13.0 \
  "${PET_INCLUDE_FLAGS[@]}" \
  -framework Foundation \
  "${PET_SRC[CCPetsQuotaHistory.m]:?}" \
  "${PET_SRC[CCPetsProviderRegistry.m]:?}" \
  "${PET_SRC[CCPetsPaths.m]:?}" \
  "${PROJECT_DIR}/tests/usage-profile-stubs.m" \
  "${PROJECT_DIR}/tests/quota-history-harness.m" \
  -o "${QUOTA_HISTORY_TMP}/quota-history-test"
CC_PETS_APPLICATION_SUPPORT_DIR="${QUOTA_HISTORY_TMP}/fresh" \
  "${QUOTA_HISTORY_TMP}/quota-history-test" fresh-snapshot
CC_PETS_APPLICATION_SUPPORT_DIR="${QUOTA_HISTORY_TMP}/stale" \
  "${QUOTA_HISTORY_TMP}/quota-history-test" stale-snapshot
rm -rf "${QUOTA_HISTORY_TMP}"

# 趋势列算的是 7 天窗口。exhaustedAt 没有窗口归属（撞墙的通常是 5 小时窗口），拿它
# 一票否决整列，会出现左边 7 天还剩 45%、右边却说"等待官方额度刷新"的自相矛盾。
grep -q 'weekUnknown' "${PET_SOURCES[@]}"
grep -Fq 'exhausted && currentUsed == nil' "${PET_SOURCES[@]}"
print "受限时 7 天趋势仍按官方余量判档测试通过"

# 关掉终端窗口只销毁 pty，claude / codex 是 Node 进程，不一定跟着 SIGHUP 退出，会变成
# 脱离控制终端的孤儿继续活着。只问 kill(pid, 0) 的话 pid 一直在，会话就永久挂在"在线"。
grep -q 'ClientProcessAlive' "${PET_SOURCES[@]}"
grep -q 'e_tdev' "${PET_SOURCES[@]}"
grep -q 'NODEV' "${PET_SOURCES[@]}"
print "客户端存活判定要求控制终端仍匹配测试通过"

DASHBOARD_PREVIEW="${CLAUDE_USAGE_TMP}/dashboard.png"
"${PROJECT_DIR}/.build/release/cc-pets" --render-dashboard "${DASHBOARD_PREVIEW}"
[[ -s "${DASHBOARD_PREVIEW}" ]]
file "${DASHBOARD_PREVIEW}" | grep -q 'PNG image data, 441 x 343'
print "额度面板离屏渲染测试通过"

# "数据刷新" 是相对时间，必须由面板自己的定时器走字，不能依赖别处顺手设的 needsDisplay。
grep -q 'quotaClockTimer' "${PET_SOURCES[@]}"
grep -q 'QuotaClockInterval' "${PET_SOURCES[@]}"
grep -q 'agentStatusColor' "${PET_SOURCES[@]}"
print "额度面板相对时间自刷新与状态配色测试通过"

QUOTA_ONLINE_TMP="$(mktemp -d /tmp/cc-pets-quota-online-test.XXXXXX)"
cc_pets_compile -fobjc-arc -mmacosx-version-min=13.0 \
  "${PET_INCLUDE_FLAGS[@]}" \
  -framework Cocoa -framework QuartzCore \
  "${USAGE_MODE_SOURCES[@]}" \
  "${PET_SOURCE_DIR}"/**/QuotaDashboardView(|+*).m \
  "${PET_SRC[CCPetsNormalizedUsage.m]:?}" \
  "${PET_SRC[CCPetsProviderRegistry.m]:?}" \
  "${PET_SRC[CCPetsPreferences.m]:?}" \
  "${PET_SRC[CCPetsPetSize.m]:?}" \
  "${PET_SRC[CCPetsL10n.m]:?}" \
  "${PROJECT_DIR}/tests/quota-online-harness.m" \
  -o "${QUOTA_ONLINE_TMP}/quota-online-test"
"${QUOTA_ONLINE_TMP}/quota-online-test"
cc_pets_compile -fobjc-arc -mmacosx-version-min=13.0 \
  "${PET_INCLUDE_FLAGS[@]}" \
  -framework Cocoa -framework QuartzCore \
  "${USAGE_MODE_SOURCES[@]}" \
  "${PET_SOURCE_DIR}"/**/QuotaDashboardView(|+*).m \
  "${PET_SRC[CCPetsNormalizedUsage.m]:?}" \
  "${PET_SRC[CCPetsProviderRegistry.m]:?}" \
  "${PET_SRC[CCPetsPreferences.m]:?}" \
  "${PET_SRC[CCPetsPetSize.m]:?}" \
  "${PET_SRC[CCPetsL10n.m]:?}" \
  "${PROJECT_DIR}/tests/quota-compact-row-harness.m" \
  -o "${QUOTA_ONLINE_TMP}/quota-compact-row-test"
"${QUOTA_ONLINE_TMP}/quota-compact-row-test"
# 直接跑 claude / codex 的客户端没有 pid 文件，必须靠事件活跃度补上，否则会误判离线。
grep -q 'providerActivityAt' "${PET_SOURCES[@]}"
rm -rf "${QUOTA_ONLINE_TMP}"

STATUS_PREVIEW="${CLAUDE_USAGE_TMP}/status-card.png"
"${PROJECT_DIR}/.build/release/cc-pets" --render-status "${STATUS_PREVIEW}"
[[ -s "${STATUS_PREVIEW}" ]]
file "${STATUS_PREVIEW}" | grep -q 'PNG image data, 352 x 70'
print "玻璃 Agent 状态卡片离屏渲染测试通过"

SWITCH_PREVIEW="${CLAUDE_USAGE_TMP}/menu-switches.png"
"${PROJECT_DIR}/.build/release/cc-pets" --render-switches "${SWITCH_PREVIEW}"
[[ -s "${SWITCH_PREVIEW}" ]]
file "${SWITCH_PREVIEW}" | grep -q 'PNG image data, 220 x 72'
print "高对比度菜单开关离屏渲染测试通过"

otool -L "${PROJECT_DIR}/.build/release/cc-pets" | grep -q 'UserNotifications.framework'
grep -q 'CCPetsNotifyCompletion' "${PET_SOURCES[@]}"
grep -q 'CCPetsNotifyFailure' "${PET_SOURCES[@]}"
grep -q 'CCPetsNotifyApproval' "${PET_SOURCES[@]}"
grep -q 'statusTextForState' "${PET_SOURCES[@]}"
grep -Fq 'UpdateLogSizeLimit = 1024 * 1024' "${PET_SOURCES[@]}"
grep -q 'TrimUpdateLog' "${PET_SOURCES[@]}"
grep -q 'addPersistentSwitchToMenu' "${PET_SOURCES[@]}"
grep -q '@interface MenuToggleSwitch' "${PET_SOURCES[@]}"
grep -Fq 'NSColor.controlAccentColor' "${PET_SOURCES[@]}"
grep -Fq 'NSColor.whiteColor' "${PET_SOURCES[@]}"
grep -q 'item.view = row' "${PET_SOURCES[@]}"
if grep -q 'checkboxWithTitle' "${PET_SOURCES[@]}"; then
  print -u2 "设置菜单不应继续使用左侧复选框"
  exit 1
fi
grep -q 'NSVisualEffectMaterialPopover' "${PET_SOURCES[@]}"
grep -Fq 'self.statusPanel.hasShadow = NO' "${PET_SOURCES[@]}"
grep -q 'statusShadow.layer.shadowPath' "${PET_SOURCES[@]}"
grep -Fq 'statusGlassSize.width + 12' "${PET_SOURCES[@]}"
grep -q 'CCPetsStatusBubbleExpanded' "${PET_SOURCES[@]}"
grep -q 'CCPetsStatusBubblePreferenceV2' "${PET_SOURCES[@]}"
# 断言"气泡默认展开"这件事本身，不锁死 registerDefaults 里同时注册了哪几个键。
grep -Fq 'StatusBubbleExpandedKey: @YES' "${PET_SOURCES[@]}"
grep -Fq '[defaults setBool:YES forKey:StatusBubbleExpandedKey]' "${PET_SOURCES[@]}"
grep -q 'liveClientCount' "${PET_SOURCES[@]}"
if grep -q 'unreadStatusCount' "${PET_SOURCES[@]}"; then
  print -u2 "折叠徽标不应再显示含义不清的未读事件数"
  exit 1
fi
# 折叠开关不能再是盖在宠物身上的独立窗口：任何可点击视图都会抢走拖动手势。
if grep -q 'statusTogglePanel' "${PET_SOURCES[@]}"; then
  print -u2 "折叠开关不应再使用独立窗口，它会遮挡宠物的拖动区域"
  exit 1
fi
# 气泡只由菜单开关控制：点击宠物不再切换气泡，避免无提示的隐式交互。
if grep -Fq 'statusToggleRequested' "${PET_SOURCES[@]}"; then
  print -u2 "点击宠物不应再切换消息气泡，气泡只由菜单开关控制"
  exit 1
fi
grep -Fq 'toggleStatusBubbleFromMenu' "${PET_SOURCES[@]}"
# 附属面板通过窗口移动通知同时跟随背景拖动和宠物本体拖动。
grep -Fq 'NSWindowDidMoveNotification' "${PET_SOURCES[@]}"
grep -Fq 'petWindowDidMove' "${PET_SOURCES[@]}"
# 两条命中区：透明背景由 AppKit 拖，宠物本体由 performWindowDragWithEvent: 拖，
# 底层同为窗口服务器拖动；mouseDownCanMoveWindow=NO 保证两者不处理同一次按下。
grep -Fq 'self.panel.movableByWindowBackground = YES' "${PET_SOURCES[@]}"
grep -Fq 'mouseDownCanMoveWindow { return NO; }' "${PET_SOURCES[@]}"
grep -Fq 'performWindowDragWithEvent:' "${PET_SOURCES[@]}"
# 拖动期间主 runloop 处于事件跟踪模式，精灵动画定时器必须注册到 common modes，
# 否则宠物会定格在起手那一帧。
grep -Fq 'addTimer:self.frameTimer forMode:NSRunLoopCommonModes' "${PET_SOURCES[@]}"
# performWindowDragWithEvent: 会立即返回且不保证发送 mouseUp，调用之后不能同步结束
# running 动画；由 mouseUp 快速结束，并用物理按键状态兜底。
grep -Fq 'CGEventSourceButtonState(kCGEventSourceStateCombinedSessionState, kCGMouseButtonLeft)' \
  "${PET_SOURCES[@]}"
grep -Fq '[self endPetDrag]' "${PET_SOURCES[@]}"
if sed -n '/performWindowDragWithEvent:event/,/^- (void)endPetDrag/p' \
  "${PET_SRC[PetView+Interaction.m]:?}" | grep -Fq 'self.draggingPet = NO'; then
  print -u2 "performWindowDragWithEvent: 返回后不应立即结束奔跑动画"
  exit 1
fi
# PetView 仍需接受非激活窗口的第一次点击。
grep -Fq 'acceptsFirstMouse:' "${PET_SRC[PetView+Interaction.m]:?}"
# 拖动一旦退回主线程手工搬窗口，就会重新依赖“事件流完整送达”这个不成立的前提：
# 首次点击被吞、mouseUp 丢失卡死、被其他面板截走事件、与 AppKit 抢 frame。
# 下面这些是那套实现的残留特征，出现即视为回归。
for pattern in 'dragStartWindowOrigin' 'dragOccurred' 'dragReleaseGlobalMonitor' \
  'NSEventMaskLeftMouseUp'; do
  if grep -Fq "${pattern}" "${PET_SOURCES[@]}"; then
    print -u2 "拖动不应回退到手工事件流实现（发现 ${pattern}）"
    exit 1
  fi
done
# 额度面板不覆盖宠物本体。
grep -Fq 'NSMinX(petFrame) - size.width - gap' "${PET_SOURCES[@]}"
grep -Fq 'AgentStatusInactivityInterval = 60.0' "${PET_SOURCES[@]}"
grep -Fq 'afterDelay:AgentStatusInactivityInterval' "${PET_SOURCES[@]}"
grep -q 'cancelPreviousPerformRequestsWithTarget:self' "${PET_SOURCES[@]}"
print "状态气泡与可选系统通知配置测试通过"

zsh -n "${PROJECT_DIR}/bin/codex-with-pet"
zsh -n "${PROJECT_DIR}/bin/claude-with-pet"
zsh -n "${PROJECT_DIR}/bin/claude-statusline-with-pet"
zsh -n "${PROJECT_DIR}/bin/cc-pets"
grep -Fq '"provider":"Codex","state":"starting"' "${PROJECT_DIR}/bin/codex-with-pet"
grep -Fq '"provider":"Claude","state":"starting"' "${PROJECT_DIR}/bin/claude-with-pet"
zsh -n "${PROJECT_DIR}/scripts/install-shell-integration.sh"
zsh -n "${PROJECT_DIR}/scripts/uninstall-shell-integration.sh"
zsh -n "${PROJECT_DIR}/scripts/install-app.sh"
zsh -n "${PROJECT_DIR}/scripts/uninstall-app.sh"
grep -Fq 'NODE_EXECUTABLE="${npm_node_execpath:-}"' \
  "${PROJECT_DIR}/scripts/install-shell-integration.sh"
grep -Fq 'export PATH="${NODE_EXECUTABLE:h}:${PATH:-/usr/bin:/bin:/usr/sbin:/sbin}"' \
  "${PROJECT_DIR}/scripts/install-shell-integration.sh"
grep -Fq '"${PET_BINARY}" --configure-updater' \
  "${PROJECT_DIR}/scripts/install-shell-integration.sh"
# 安装、卸载、构建都不再依赖 Node：脚本里不能再出现对 node 可执行文件的调用。
if grep -nE '(^|[^_A-Za-z])node[[:space:]]+"|NODE_EXECUTABLE}" "' "${PROJECT_DIR}"/scripts/*.sh "${PROJECT_DIR}"/scripts/*.zsh "${PROJECT_DIR}"/bin/*; then
  print -u2 "安装 / 卸载 / 构建脚本不应再调用 node"
  exit 1
fi
[[ "$(node -p "require('${PROJECT_DIR}/package.json').scripts.postinstall")" == "./scripts/install-shell-integration.sh" ]]
[[ "$(node -p "require('${PROJECT_DIR}/package.json').scripts.version")" == "npm test" ]]
print "npm 安装后自动初始化测试通过"
print "npm version 自动验证配置测试通过"
print "CLI 包装器语法测试通过"

test_phase '包装器、状态、设置与多语言'
WRAPPER_TMP="$(mktemp -d /tmp/cc-pets-wrapper-env-test.XXXXXX)"
mkdir -p "${WRAPPER_TMP}/bin" "${WRAPPER_TMP}/codex-home"
print -r -- '#!/bin/zsh
[[ -z "${HTTP_PROXY:-}" ]]
[[ -z "${HTTPS_PROXY:-}" ]]
[[ -z "${ALL_PROXY:-}" ]]' > "${WRAPPER_TMP}/bin/real-codex"
print -r -- '#!/bin/zsh
exit 0' > "${WRAPPER_TMP}/bin/open"
chmod +x "${WRAPPER_TMP}/bin/real-codex" "${WRAPPER_TMP}/bin/open"
print -r -- 'HTTP_PROXY=http://127.0.0.1:18080
HTTPS_PROXY=http://127.0.0.1:18080
ALL_PROXY=socks5://127.0.0.1:18081' > "${WRAPPER_TMP}/codex-home/.env"
# 包装脚本会发一条 starting 事件。TMPDIR 只能隔离 pid 目录（那是 zsh 里拼的路径），
# 事件文件走 NSTemporaryDirectory()，不认 TMPDIR，必须显式给 CC_PETS_STATE_DIR，
# 否则每跑一次测试都会往用户真实的事件流里灌 SessionStart，把桌宠打回"正在启动"。
env -u HTTP_PROXY -u HTTPS_PROXY -u ALL_PROXY \
  PATH="${WRAPPER_TMP}/bin:${PATH}" CODEX_HOME="${WRAPPER_TMP}/codex-home" \
  CODEX_REAL_BIN="${WRAPPER_TMP}/bin/real-codex" TMPDIR="${WRAPPER_TMP}/" \
  CC_PETS_STATE_DIR="${WRAPPER_TMP}/state" \
  "${PROJECT_DIR}/bin/codex-with-pet"
print "Codex 包装器不重复加载 .env 测试通过"

mkdir -p "${WRAPPER_TMP}/Applications/CC Pets.app"
print -r -- '#!/bin/zsh
print -r -- "$@" > "${OPEN_LOG}"' > "${WRAPPER_TMP}/bin/open"
chmod +x "${WRAPPER_TMP}/bin/open"
OPEN_LOG="${WRAPPER_TMP}/open.log" PATH="${WRAPPER_TMP}/bin:${PATH}" \
  CC_PETS_APPLICATIONS_DIR="${WRAPPER_TMP}/Applications" "${PROJECT_DIR}/bin/cc-pets"
grep -Fq "${WRAPPER_TMP}/Applications/CC Pets.app" "${WRAPPER_TMP}/open.log"
print "CLI 优先启动已安装应用测试通过"

if grep -Eq '(liveClients|self\.liveClientCount) > 0.*managedByCLI = YES' "${PET_SOURCES[@]}"; then
  print -u2 "手动启动的桌宠仍可能被客户端切换为 CLI 托管模式"
  exit 1
fi
grep -Fq 'self.liveClientCount == 0 && self.managedByCLI' "${PET_SOURCES[@]}"
print "桌宠启动模式不会被后续客户端改变测试通过"

# ---- 客户端退出后状态气泡清场 ----
# 包装脚本最后一行是 exec，装不上 EXIT trap，客户端退出时不会补发结束事件。
# 唯一的退出信号是 pid 文件被回收，所以 pid 文件必须带上 provider 名，
# 否则 Codex 全部关闭后桌宠分不清剩下的客户端是谁，会一直显示 "Codex 正在启动"。
LIFECYCLE_TMP="$(mktemp -d /tmp/cc-pets-client-lifecycle-test.XXXXXX)"
mkdir -p "${LIFECYCLE_TMP}/bin" "${LIFECYCLE_TMP}/Applications/CC Pets.app"
print -r -- '#!/bin/zsh
exit 0' > "${LIFECYCLE_TMP}/bin/real-agent"
print -r -- '#!/bin/zsh
exit 0' > "${LIFECYCLE_TMP}/bin/open"
chmod +x "${LIFECYCLE_TMP}/bin/real-agent" "${LIFECYCLE_TMP}/bin/open"

for wrapper provider in codex-with-pet Codex claude-with-pet Claude; do
  run_tmp="${LIFECYCLE_TMP}/${provider}"
  mkdir -p "${run_tmp}"
  env PATH="${LIFECYCLE_TMP}/bin:${PATH}" TMPDIR="${run_tmp}/" \
    CODEX_REAL_BIN="${LIFECYCLE_TMP}/bin/real-agent" \
    CLAUDE_REAL_BIN="${LIFECYCLE_TMP}/bin/real-agent" \
    CODEX_HOME="${run_tmp}/codex-home" \
    CC_PETS_STATE_DIR="${run_tmp}/state" \
    CC_PETS_APPLICATIONS_DIR="${LIFECYCLE_TMP}/Applications" \
    "${PROJECT_DIR}/bin/${wrapper}"
  client_files=("${run_tmp}"/cc-pets-$(id -u)-clients/*(N))
  if (( ${#client_files[@]} != 1 )); then
    print -u2 "${wrapper} 应该恰好写出 1 个客户端 pid 文件，实际 ${#client_files[@]} 个"
    exit 1
  fi
  # pid 文件是三行：provider、TTY、profileId（后两行可能为空）。只比第一行，不要拿整个文件去比——
  # 交互终端下 $TTY 非空，第二行有内容，整文件比较必然失败；CI 里 $TTY 为空，
  # $(<file) 吃掉结尾换行后又恰好等于 provider，于是同一条断言在两种环境下结论相反。
  if [[ "$(head -n 1 "${client_files[1]}")" != "${provider}" ]]; then
    print -u2 "${wrapper} 的客户端 pid 文件第一行应是 provider 名 ${provider}，实际是 '$(head -n 1 "${client_files[1]}")'"
    exit 1
  fi
  # 行数与 TTY、profileId 是否为空无关（printf 三个 \n 恒定写出 3 行），钉住格式防止退化。
  if (( $(wc -l < "${client_files[1]}") != 3 )); then
    print -u2 "${wrapper} 的客户端 pid 文件应为三行（provider + tty + profileId），实际 $(wc -l < "${client_files[1]}") 行"
    exit 1
  fi
done
print "包装脚本写入客户端 provider 标记测试通过"

# ---- 大小写写法与 shim 防递归 ----
# 1.2.0 之前用 alias 接管 codex / claude。alias 名区分大小写，而 macOS 文件系统默认
# 不区分：敲 Claude 时 zsh 找不到 alias，直接从 PATH 命中真二进制，桌宠不会被拉起。
# 换成 PATH 前置的 shim 后，任意大小写都落到同一个文件上；代价是包装脚本不能再用
# whence -p 找真二进制——第一个命中的就是 shim 自己，exec 下去会无限递归。
SHIM_TMP="$(mktemp -d /tmp/cc-pets-shim-case-test.XXXXXX)"
mkdir -p "${SHIM_TMP}/bin" "${SHIM_TMP}/shims" "${SHIM_TMP}/Applications/CC Pets.app"
print -r -- '#!/bin/zsh
print -r -- "real-claude $*"' > "${SHIM_TMP}/bin/claude"
print -r -- '#!/bin/zsh
print -r -- "real-codex $*"' > "${SHIM_TMP}/bin/codex"
print -r -- '#!/bin/zsh
exit 0' > "${SHIM_TMP}/bin/open"
chmod +x "${SHIM_TMP}/bin/claude" "${SHIM_TMP}/bin/codex" "${SHIM_TMP}/bin/open"
ln -sfn "${PROJECT_DIR}/bin/claude-with-pet" "${SHIM_TMP}/shims/claude"
ln -sfn "${PROJECT_DIR}/bin/codex-with-pet" "${SHIM_TMP}/shims/codex"

shim_case_index=0
for invocation expected in Claude real-claude CLAUDE real-claude claude real-claude \
                           Codex real-codex CODEX real-codex codex real-codex; do
  # 目录名不能用 invocation：文件系统不区分大小写，Claude 和 claude 会共用一个目录，
  # pid 文件跨轮次累积，断言就失真了。
  (( shim_case_index += 1 ))
  run_tmp="${SHIM_TMP}/run-${shim_case_index}"
  mkdir -p "${run_tmp}"
  # 逻辑写反时表现是无限 exec 自己（不是 fork bomb，但会永久挂住），必须限时。
  # 全局独立偏好域让启动保护保持关闭；此处的 10 秒只防 shim 递归，不承担网络等待。
  # 只捕获 stdout 来校验真实 CLI 输出，stderr 保留诊断信息。
  env PATH="${SHIM_TMP}/shims:${SHIM_TMP}/bin:${PATH}" \
    CC_PETS_SHIM_DIR="${SHIM_TMP}/shims" TMPDIR="${run_tmp}/" \
    CC_PETS_STATE_DIR="${run_tmp}/state" CODEX_HOME="${run_tmp}/codex-home" \
    CC_PETS_APPLICATIONS_DIR="${SHIM_TMP}/Applications" \
    zsh -c "${invocation} --version" > "${run_tmp}/out.txt" &
  shim_pid=$!
  for _ in {1..100}; do
    kill -0 "${shim_pid}" 2>/dev/null || break
    sleep 0.1
  done
  if kill -0 "${shim_pid}" 2>/dev/null; then
    kill -9 "${shim_pid}" 2>/dev/null || true
    print -u2 "${invocation} 卡住了：shim 很可能在 exec 自己，未跳过 PATH 里的 shim"
    exit 1
  fi
  wait "${shim_pid}"
  if [[ "$(<"${run_tmp}/out.txt")" != "${expected} --version" ]]; then
    print -u2 "${invocation} 应该经 shim 转到真二进制并输出 '${expected} --version'，实际是 '$(<"${run_tmp}/out.txt")'"
    exit 1
  fi
  client_files=("${run_tmp}"/cc-pets-$(id -u)-clients/*(N))
  if (( ${#client_files[@]} != 1 )); then
    print -u2 "${invocation} 没有走包装脚本：应写出 1 个客户端 pid 文件，实际 ${#client_files[@]} 个"
    exit 1
  fi
done
# CLAUDE_REAL_BIN / CODEX_REAL_BIN 指定的路径优先，不受 shim 过滤影响。
grep -Fq 'REAL_CLAUDE="${CLAUDE_REAL_BIN:-}"' "${PROJECT_DIR}/bin/claude-with-pet"
grep -Fq 'REAL_CODEX="${CODEX_REAL_BIN:-}"' "${PROJECT_DIR}/bin/codex-with-pet"
if grep -q 'whence -p claude' "${PROJECT_DIR}/bin/claude-with-pet" || \
   grep -q 'whence -p codex' "${PROJECT_DIR}/bin/codex-with-pet"; then
  print -u2 "包装脚本仍在用 whence -p，会先命中 PATH 里的 shim 自己"
  exit 1
fi
print "任意大小写调用经 shim 启动桌宠测试通过"

grep -q 'hideAgentStatusIfClientGone' "${PET_SOURCES[@]}"
grep -q 'liveClientProviders' "${PET_SOURCES[@]}"
# 空 pid 文件是 1.0.2 及更早版本留下的，身份不明；只要还有一个就不许清场，
# 否则升级后仍在运行的老客户端会被误判成已退出。
grep -q 'hasUnlabeledClient' "${PET_SOURCES[@]}"
# 不经包装脚本启动的客户端（直接跑 claude / codex）没有 pid 文件，
# 只能靠“最近还在发事件”证明自己活着，所以必须留静默宽限。
grep -q 'AgentStatusOrphanInterval' "${PET_SOURCES[@]}"
if ! grep -q 'lastStatusTimestamp < AgentStatusOrphanInterval' "${PET_SOURCES[@]}"; then
  print -u2 "清场缺少静默宽限，会误清掉未经包装脚本启动的活跃会话"
  exit 1
fi
grep -q 'self.lastStatusProvider = provider' "${PET_SOURCES[@]}"
print "客户端退出后状态气泡清场测试通过"

AGENT_STATUS_TMP="$(mktemp -d /tmp/cc-pets-agent-status-test.XXXXXX)"
cc_pets_compile -fobjc-arc -mmacosx-version-min=13.0 \
  "${PET_INCLUDE_FLAGS[@]}" \
  -framework Foundation -framework AppKit \
  "${PET_SRC[CCPetsPaths.m]:?}" \
  "${PET_SRC[CCPetsEvents.m]:?}" \
  "${PET_SRC[CCPetsTerminalFocus.m]:?}" \
  "${PET_SRC[CCPetsIDEIntegration.m]:?}" -lsqlite3 \
  "${PET_SRC[CCPetsVSCodeIntegration.m]:?}" \
  "${PET_SRC[CCPetsRexIntegration.m]:?}" \
  "${PET_SRC[CCPetsCLISupport.m]:?}" \
  "${PET_SRC[CCPetsJSON.m]:?}" \
  "${PET_SRC[CCPetsL10n.m]:?}" \
  "${PROJECT_DIR}/tests/agent-status-harness.m" \
  -o "${AGENT_STATUS_TMP}/agent-status-test"
"${AGENT_STATUS_TMP}/agent-status-test"
# 终态只能被新一轮真实动作解除，尾巴事件不许改写气泡。
grep -q 'isTrailingRecord' "${PET_SOURCES[@]}"
# "正在启动"超过宽限没有后续事件就落到"待机中"，否则启动态和空闲态长得一模一样。
grep -q 'AgentStartingGraceInterval' "${PET_SOURCES[@]}"
grep -q 'enterIdleStatus' "${PET_SOURCES[@]}"
# 同一终端新起会话时，清掉该终端上其他账号残留的记录（客户端退出不补发结束事件）。
grep -q 'terminalSlotKeyForRecord' "${PET_SOURCES[@]}"
print "Agent 状态气泡终态保持与待机降级测试通过"

# Antigravity 与 Claude / Codex 走同一套状态卡、审批卡和卡住提醒，不能按 Provider 跳过。
AGENT_STATUS_SOURCE="${PET_SRC[CCPetsAppDelegate+AgentStatus.m]:?}"
if grep -q 'isEqual:CCBridgeAntigravityProvider\]) continue' "${AGENT_STATUS_SOURCE}" || \
  grep -q '!\[provider isEqual:CCBridgeAntigravityProvider\]' "${AGENT_STATUS_SOURCE}"; then
  print -u2 "Antigravity 会话不应被排除在状态卡、审批卡或卡住提醒之外"
  exit 1
fi
grep -A12 '^- (void)displayAgentRecord:' "${AGENT_STATUS_SOURCE}" \
  | grep -q '^    \[self showAgentStatusForRecord:record notify:shouldNotify\];'
# App 没有 pid 文件：App 退出即下线；CLI 与 App 都可以由 Bridge 会话证明在线。
grep -q 'CCBridgeAntigravityAppProvider\] && !AntigravityDesktopApplicationIsRunning()) return NO' "${AGENT_STATUS_SOURCE}"
grep -q 'IsAntigravitySessionRecord(record) && CCBridgeEnabled()' "${AGENT_STATUS_SOURCE}"
grep -q 'IsAntigravitySessionRecord(record) &&' "${PET_SRC[CCPetsAppDelegate+AgentEvents.m]:?}"
print "Antigravity 状态卡、审批卡与在线判定接入测试通过"

# 启动保护：agy 只检查 Shadowrocket 连接，包装脚本在交互启动前调用；未知 Provider 直接报错。
if "${PROJECT_DIR}/.build/release/cc-pets" --launch-preflight gemini >/dev/null 2>&1; then
  print -u2 "未知 Provider 的启动检查应以非零退出"
  exit 1
fi
grep -q '"${PET_BIN}" --launch-preflight agy "${agy_arguments\[@\]}" || exit \$?' "${PROJECT_DIR}/bin/agy-with-pet"
grep -q '"provider":"Antigravity","state":"starting"' "${PROJECT_DIR}/bin/agy-with-pet"
grep -q '\[@"claude", @"codex", @"agy"\]' "${PET_SRC[CCPetsLaunchPreflight.m]:?}"
print "Antigravity 启动保护与启动事件接入测试通过"

# 用量展示模式：Provider 层默认值三家一致，写入白名单来自 Provider 注册表。
grep -q 'AntigravityUsageDisplayModeKey: @"subscription"' "${PET_SRC[CCPetsAppDelegate.m]:?}"
grep -q 'sender.tag == 3 ? AntigravityUsageDisplayModeKey' "${PET_SRC[CCPetsAppDelegate+Settings.m]:?}"
grep -q 'provider.usageDisplayModeDefaultsKey\]' "${PET_SRC[CCPetsAppDelegate+Settings.m]:?}"
print "Antigravity 用量展示模式 Provider 层设置测试通过"

TERMINAL_FOCUS_TMP="$(mktemp -d /tmp/cc-pets-terminal-focus-test.XXXXXX)"
cc_pets_compile -fobjc-arc -mmacosx-version-min=13.0 \
  "${PET_INCLUDE_FLAGS[@]}" \
  -framework Foundation -framework AppKit \
  "${PET_SRC[CCPetsPaths.m]:?}" \
  "${PET_SRC[CCPetsEvents.m]:?}" \
  "${PET_SRC[CCPetsTerminalFocus.m]:?}" \
  "${PET_SRC[CCPetsIDEIntegration.m]:?}" -lsqlite3 \
  "${PET_SRC[CCPetsVSCodeIntegration.m]:?}" \
  "${PET_SRC[CCPetsRexIntegration.m]:?}" \
  "${PET_SRC[CCPetsCLISupport.m]:?}" \
  "${PET_SRC[CCPetsJSON.m]:?}" \
  "${PET_SRC[CCPetsL10n.m]:?}" \
  "${PROJECT_DIR}/tests/terminal-focus-harness.m" \
  -o "${TERMINAL_FOCUS_TMP}/terminal-focus-test"
"${TERMINAL_FOCUS_TMP}/terminal-focus-test"
# 候选必须逐个试。只认第一个候选时，分支编辑器和映射值没在运行的宿主都会点了没反应。
grep -q 'for (NSString \*bundleID in TerminalFocusBundleCandidates(target))' \
  "${PET_SRC[CCPetsTerminalFocus.m]:?}"

# 设置写入口：右键菜单和主窗口设置页共用的钳制、默认值与变更广播。
PREFERENCES_TMP="$(mktemp -d /tmp/cc-pets-preferences-test.XXXXXX)"
cc_pets_compile -fobjc-arc -mmacosx-version-min=13.0 \
  "${PET_INCLUDE_FLAGS[@]}" \
  -framework Cocoa \
  "${PET_SRC[CCPetsPreferences.m]:?}" \
  "${PET_SRC[CCPetsPetSize.m]:?}" \
  "${PROJECT_DIR}/tests/preferences-harness.m" \
  -o "${PREFERENCES_TMP}/preferences-test"
"${PREFERENCES_TMP}/preferences-test"
# 菜单栏标题：取哪个账号的额度、阈值变色、低额度强制显示，以及显示位置偏好的规整。
MENU_BAR_TMP="$(mktemp -d /tmp/cc-pets-menu-bar-test.XXXXXX)"
cc_pets_compile -fobjc-arc -mmacosx-version-min=13.0 \
  "${PET_INCLUDE_FLAGS[@]}" \
  -framework Cocoa \
  "${PET_SRC[CCPetsMenuBarSummary.m]:?}" \
  "${PET_SRC[CCPetsPreferences.m]:?}" \
  "${PET_SRC[CCPetsPetSize.m]:?}" \
  "${PROJECT_DIR}/tests/menu-bar-summary-harness.m" \
  -o "${MENU_BAR_TMP}/menu-bar-test"
"${MENU_BAR_TMP}/menu-bar-test"
# 菜单栏图标：五个色调同尺寸，待机是 template，有状态的保留对应彩色。
cc_pets_compile -fobjc-arc -mmacosx-version-min=13.0 \
  "${PET_INCLUDE_FLAGS[@]}" \
  -framework Cocoa \
  "${PET_SRC[CCPetsMenuBarIcon.m]:?}" \
  "${PET_SRC[CCPetsMenuBarSummary.m]:?}" \
  "${PROJECT_DIR}/tests/menu-bar-icon-harness.m" \
  -o "${MENU_BAR_TMP}/menu-bar-icon-test"
"${MENU_BAR_TMP}/menu-bar-icon-test"
# 设置页按 CCPetsSettingsActions 调 AppDelegate，但 AppDelegate 没在声明上采纳这个协议
# （方法分散在多个 category，采纳会触发编译告警）。逐条核对协议里的方法确实在私有头里声明过，
# 否则改了签名只会在用户点开关时以 unrecognized selector 崩掉。
while IFS= read -r declaration; do
  if ! grep -Fq -- "${declaration}" "${PET_SRC[CCPetsAppDelegate+Private.h]:?}"; then
    print -u2 "CCPetsSettingsActions 的方法未在 AppDelegate 中声明：${declaration}"
    exit 1
  fi
done < <(sed -n '/^@protocol CCPetsSettingsActions/,/^@end/p' \
  "${PET_SRC[CCPetsSettingsPage.h]:?}" | grep '^- (')
# 工作台几页的数据协议同理。
while IFS= read -r declaration; do
  if ! grep -Fq -- "${declaration}" "${PET_SRC[CCPetsAppDelegate+Private.h]:?}"; then
    print -u2 "CCPetsWorkbenchSource 的方法未在 AppDelegate 中声明：${declaration}"
    exit 1
  fi
done < <(sed -n '/^@protocol CCPetsWorkbenchSource/,/^@end/p' \
  "${PET_SRC[CCPetsWorkbench.h]:?}" | grep '^- (')
# 菜单 action 不许再绕过写入口直接写 defaults，否则设置页收不到变更广播。
if grep -nE 'standardUserDefaults (setBool|setObject|setInteger|setDouble)' \
    "${PET_SRC[CCPetsAppDelegate+Settings.m]:?}"; then
  print -u2 "CCPetsAppDelegate+Settings.m 绕过了 CCPetsPreferences 直接写 defaults"
  exit 1
fi

UPDATE_RETRY_TMP="$(mktemp -d /tmp/cc-pets-update-retry-test.XXXXXX)"
STUDIO_TMP="$(mktemp -d /tmp/cc-pets-studio-test.XXXXXX)"
cc_pets_compile -fobjc-arc -mmacosx-version-min=13.0 \
  "${PET_INCLUDE_FLAGS[@]}" -framework Foundation \
  "${PET_SRC[CCPetsStudioSkill.m]:?}" "${PET_SRC[CCPetsVersion.m]:?}" "${PET_SRC[CCPetsL10n.m]:?}" \
  "${PROJECT_DIR}/tests/studio-skill-harness.m" -o "${STUDIO_TMP}/studio-test"
"${STUDIO_TMP}/studio-test" "${PROJECT_DIR}/.build/release/Skills/cc-pets-studio" "${STUDIO_TMP}"
cc_pets_compile -fobjc-arc -mmacosx-version-min=13.0 \
  "${PET_INCLUDE_FLAGS[@]}" \
  -framework Foundation \
  "${PET_SRC[CCPetsVersion.m]:?}" \
  "${PET_SRC[CCPetsL10n.m]:?}" \
  "${PROJECT_DIR}/tests/update-retry-harness.m" \
  -o "${UPDATE_RETRY_TMP}/update-retry-test"
"${UPDATE_RETRY_TMP}/update-retry-test"
# 暂时性故障要自动重试一次，且重试必须换缓存目录——ETARGET 的成因就是本机缓存里的
# 包元数据还没有这个版本，--prefer-online 命中 304 时依然拿到旧元数据。
grep -q 'UpdateFailureIsTransient' "${PET_SOURCES[@]}"
grep -q 'UpdateRetryDelay' "${PET_SOURCES[@]}"
grep -q 'update-retry-cache' "${PET_SOURCES[@]}"
print "自动更新暂时性故障重试测试通过"

VERSION_COMPARE_TMP="$(mktemp -d /tmp/cc-pets-version-compare-test.XXXXXX)"
cc_pets_compile -fobjc-arc -mmacosx-version-min=13.0 \
  "${PET_INCLUDE_FLAGS[@]}" \
  -framework Foundation \
  "${PET_SRC[CCPetsVersion.m]:?}" \
  "${PET_SRC[CCPetsL10n.m]:?}" \
  "${PROJECT_DIR}/tests/version-compare-harness.m" \
  -o "${VERSION_COMPARE_TMP}/version-compare-test"
"${VERSION_COMPARE_TMP}/version-compare-test"
# 应用内更新的三处比较都要用允许本机预发布号的版本，不能退回严格比较。
if grep -q 'CompareStableVersions(@CC_PETS_VERSION' "${PET_SRC[CCPetsAppDelegate+Update.m]:?}"; then
  print -u2 "应用内更新仍在用严格比较，预览版用户会一直报版本信息无效"
  exit 1
fi

RELEASE_NOTES_TMP="$(mktemp -d /tmp/cc-pets-release-notes-test.XXXXXX)"
cc_pets_compile -fobjc-arc -mmacosx-version-min=13.0 \
  "${PET_INCLUDE_FLAGS[@]}" \
  -framework Foundation \
  "${PET_SRC[CCPetsVersion.m]:?}" \
  "${PET_SRC[CCPetsL10n.m]:?}" \
  "${PROJECT_DIR}/tests/release-notes-harness.m" \
  -o "${RELEASE_NOTES_TMP}/release-notes-test"
"${RELEASE_NOTES_TMP}/release-notes-test"
print "更新说明解析测试通过"

# 多语言。源码里的英文原文就是各语言表的 key，改了原文忘了改表，那种语言就会漏出英文。
node "${PROJECT_DIR}/tests/check-l10n.mjs"
# 带下划线的占位符（{MCP_NAME}、{MAX_TTL_MINUTES}）曾因正则不认 _ 而原样漏到输出里。
for language in en zh-Hans; do
  LOCALIZED="$(CC_PETS_LANGUAGE="${language}" "${PROJECT_DIR}/.build/release/cc-pets" --localize \
    "Codex MCP registered: {MCP_NAME}" MCP_NAME=cc-bridge)"
  [[ "${LOCALIZED}" == *cc-bridge && "${LOCALIZED}" != *"{"* ]]
done
print "CLI 多语言占位符替换测试通过"
L10N_TMP="$(mktemp -d /tmp/cc-pets-l10n-test.XXXXXX)"
cc_pets_compile -fobjc-arc -mmacosx-version-min=13.0 \
  "${PET_INCLUDE_FLAGS[@]}" \
  -framework Foundation \
  "${PET_SRC[CCPetsL10n.m]:?}" \
  "${PET_SRC[CCPetsPhrases.m]:?}" \
  "${PET_SRC[CCPetsVersion.m]:?}" \
  "${PROJECT_DIR}/tests/l10n-harness.m" \
  -o "${L10N_TMP}/l10n-test"
CC_PETS_LANGUAGE=zh-Hans "${L10N_TMP}/l10n-test" "${PROJECT_DIR}/Resources" zh-Hans
CC_PETS_LANGUAGE=en "${L10N_TMP}/l10n-test" "${PROJECT_DIR}/Resources" en
# 新增语言只加文件：放一张假的 ja 表进去，不改任何代码，App 就要能发现、能查、能显示名字。
mkdir -p "${L10N_TMP}/res/ja.lproj"
cp -R "${PROJECT_DIR}/Resources/zh-Hans.lproj" "${L10N_TMP}/res/"
print -r -- '"Language Name" = "日本語";
"Release Notes Section" = "日本語";
"Quit CC Pets" = "終了";' > "${L10N_TMP}/res/ja.lproj/Localizable.strings"
CC_PETS_LANGUAGE=ja_JP.UTF-8 CC_PETS_LOCALIZATION_DIR="${L10N_TMP}/res" \
  "${L10N_TMP}/l10n-test" "${PROJECT_DIR}/Resources" added-language
# 命令行输出：环境变量优先，其次是桌宠写下的 ~/.cc-pets/language，再其次是 locale 环境变量。
mkdir -p "${L10N_TMP}/home"
print zh-Hans > "${L10N_TMP}/home/language"
[[ "$(CC_PETS_LANGUAGE= CC_PETS_HOME="${L10N_TMP}/home" LANG=en_US.UTF-8 \
  "${PROJECT_DIR}/.build/release/cc-pets" --localize "No sessions online.")" == "没有在线会话。" ]]
print en > "${L10N_TMP}/home/language"
[[ "$(CC_PETS_LANGUAGE= CC_PETS_HOME="${L10N_TMP}/home" LANG=zh_CN.UTF-8 \
  "${PROJECT_DIR}/.build/release/cc-pets" --localize "{name} hooks not installed" name=Codex)" == "Codex hooks not installed" ]]
rm -f "${L10N_TMP}/home/language"
for locale in zh_CN.UTF-8 zh-Hans-CN zh-Hant-TW; do
  [[ "$(CC_PETS_LANGUAGE= LC_ALL= LC_MESSAGES= CC_PETS_HOME="${L10N_TMP}/home" LANG="${locale}" \
    "${PROJECT_DIR}/.build/release/cc-pets" --localize "No sessions online.")" == "没有在线会话。" ]]
done
[[ "$(CC_PETS_LANGUAGE=en_US "${PROJECT_DIR}/.build/release/cc-pets" --localize "No sessions online.")" == "No sessions online." ]]
CC_PETS_LANGUAGE=en "${PROJECT_DIR}/bin/cc-pets" --help | grep -q '^Usage: cc-pets'
CC_PETS_LANGUAGE=zh-Hans "${PROJECT_DIR}/bin/cc-pets" --help | grep -q '^用法：cc-pets'
# zsh 脚本走同一张表，查表交给原生程序；原生程序还没构建时退回英文。
[[ "$(CC_PETS_LANGUAGE=en zsh -c "source '${PROJECT_DIR}/scripts/i18n.zsh'; cc_pets_t 'App removed: {targetApp}' targetApp=/x")" == "App removed: /x" ]]
[[ "$(CC_PETS_LANGUAGE=zh_CN.UTF-8 zsh -c "source '${PROJECT_DIR}/scripts/i18n.zsh'; cc_pets_t 'App removed: {targetApp}' targetApp=/x")" == "已删除应用: /x" ]]
CC_PETS_LANGUAGE=en "${PROJECT_DIR}/bin/cc-pets" bridge --help 2>&1 | grep -q 'Usage: cc-pets bridge'
# 语言选项是"跟随系统"加上自动发现的语言，不能退回写死的列表；选项还得真的接到设置上。
grep -q 'CCPetsLanguageSystem' "${PET_SRC[CCPetsSettingsPage.m]:?}"
grep -q 'for (NSString \*language in CCPetsSupportedLanguages())' "${PET_SRC[CCPetsSettingsPage.m]:?}"
grep -q 'CCPetsSetLanguagePreference(value)' "${PET_SRC[CCPetsSettingsPage.m]:?}"
[[ -f "${PROJECT_DIR}/.build/release/CC Pets.app/Contents/Resources/zh-Hans.lproj/Localizable.strings" ]]
[[ -f "${PROJECT_DIR}/.build/release/CC Pets.app/Contents/Resources/phrases.default.en.txt" ]]
[[ -f "${PROJECT_DIR}/.build/release/CC Pets.app/Contents/Resources/phrases.default.zh-Hans.txt" ]]
# Info.plist 的 CFBundleLocalizations 由 build.sh 按 .lproj 生成。
/usr/libexec/PlistBuddy -c 'Print :CFBundleLocalizations' \
  "${PROJECT_DIR}/.build/release/CC Pets.app/Contents/Info.plist" | grep -q 'zh-Hans'
rm -rf "${L10N_TMP}"
print "多语言测试通过"

# CC Bridge 自带隔离（临时状态目录、假 claude / codex 进程、假 codex queue），
# 不碰真实的 ~/.claude、~/.codex 和 $TMPDIR。
test_phase 'CC Bridge 与环境污染检查'
BRIDGE_UNITS_TMP="$(mktemp -d /tmp/cc-pets-bridge-units-test.XXXXXX)"
cc_pets_compile -fobjc-arc -mmacosx-version-min=13.0 \
  "${PET_INCLUDE_FLAGS[@]}" \
  -framework Foundation \
  "${PET_SRC[CCPetsBridge.m]:?}" \
  "${PET_SRC[CCPetsBridgeAttachments.m]:?}" \
  "${PET_SRC[CCPetsBridgeCore.m]:?}" \
  "${PET_SRC[CCPetsBridgeSetup.m]:?}" "${PET_SRC[CCPetsHookMerge.m]:?}" "${PET_SRC[CCPetsCodexConfig.m]:?}" "${PET_SRC[tomlc17.c]:?}" \
  "${PET_SRC[CCPetsAntigravityConfig.m]:?}" \
  "${PET_SRC[CCPetsBridgeStore.m]:?}" \
  "${PET_SRC[CCPetsCLISupport.m]:?}" \
  "${PET_SRC[CCPetsJSON.m]:?}" \
  "${PET_SRC[CCPetsL10n.m]:?}" \
  "${PET_SRC[CCPetsPaths.m]:?}" \
  "${PROJECT_DIR}/tests/bridge-units-harness.m" \
  "${PROJECT_DIR}/tests/usage-profile-stubs.m" \
  -o "${BRIDGE_UNITS_TMP}/bridge-units-test"
"${BRIDGE_UNITS_TMP}/bridge-units-test" "${BRIDGE_UNITS_TMP}"
node "${PROJECT_DIR}/tests/bridge-harness.mjs"
node "${PROJECT_DIR}/tests/config-reconcile-harness.mjs"
print "CC Bridge 测试通过"

# 这条断言本身失灵是最坏的情况：它会一路绿灯，直到某天真的把用户桌宠打回“正在启动”。
# 先用一个隔离目录验证“写入端确实打了标记、检测确实数得出来”，再去看真实事件流。
LEAK_SELFTEST_TMP="$(mktemp -d /tmp/cc-pets-leak-selftest.XXXXXX)"
LEAK_SELFTEST_LOG="${LEAK_SELFTEST_TMP}/cc-pets-$(id -u)-agent-events.ndjson"
print -n '{"schemaVersion":1,"provider":"Claude","state":"tool","tool":"shell"}' | \
  CC_PETS_STATE_DIR="${LEAK_SELFTEST_TMP}" "${PROJECT_DIR}/.build/release/cc-pets" --provider-event
LEAK_SELFTEST_SIZE="$(wc -c < "${LEAK_SELFTEST_LOG}")"
if [[ "$(marked_event_count "${LEAK_SELFTEST_LOG}" 0)" != "1" ]]; then
  print -u2 "污染检测失灵：测试写出的事件没有带上 ${CC_PETS_TEST_MARK} 标记"
  exit 1
fi
if [[ "$(marked_event_count "${LEAK_SELFTEST_LOG}" "${LEAK_SELFTEST_SIZE}")" != "0" ]]; then
  print -u2 "污染检测失灵：基线偏移之前的记录不应计入"
  exit 1
fi
print "事件流污染检测自检测试通过"

LIVE_EVENT_LEAK="$(marked_event_count "${LIVE_EVENT_LOG}" "${LIVE_EVENT_BASELINE}")"
if (( LIVE_EVENT_LEAK > 0 )); then
  print -u2 "测试污染了用户真实的事件流 ${LIVE_EVENT_LOG}（新增 ${LIVE_EVENT_LEAK} 条带 ${CC_PETS_TEST_MARK} 标记的记录）"
  print -u2 "跑包装脚本或 hook 的用例必须显式设置 CC_PETS_STATE_DIR；TMPDIR 隔离不了事件文件。"
  exit 1
fi
print "测试不污染真实事件流测试通过"

if [[ "$(live_shim_snapshot)" != "${LIVE_SHIM_BASELINE}" ]]; then
  print -u2 "测试动了用户真实的 shim 目录 ${LIVE_SHIM_DIR}："
  print -u2 "跑卸载逻辑的用例必须显式设置 CC_PETS_SHIM_DIR；未设时会回退到真实目录并删除软链。"
  exit 1
fi
print "测试不污染真实 shim 目录测试通过"
print -u2 -- "[test] ${TEST_PHASE}: $(( SECONDS - TEST_PHASE_STARTED ))s"
print -u2 -- "[test] 完整测试通过，总耗时 $(( SECONDS - TEST_STARTED ))s"
