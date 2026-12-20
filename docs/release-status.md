# v2.6.0 发布状态

2026-12-20 已从 `main` 正式发布 v2.6.0，发布结果见下方记录。发布范围包含 v2.5.0 之后合并的 PR #34、#35、#37、#38，以及发布准备 PR #39 和发布前的双语 README 隐私章节补充。

## 正式发布与最终验证（2026-12-20）

- PR #39 已合并，本地 `main` 快进至 `20f1eb93efea51eee3997a2ca24035894448c27e`。在该提交运行 `CC_PETS_STRICT=1 npm test`，全套通过，退出码 0，耗时 196.0 秒。同一提交的 [main CI](https://github.com/Sunnyshinnny776/cc-pets/actions/runs/50645610879) 通过。
- 发版前补检发现双语 README 的隐私章节未说明 Antigravity 额度读取、Slack Token 的钥匙串存储和 PetDex 联网请求。对照源码补充后直接提交并推送到 `main`，提交为 `62f30a5cd361a8ce61af220fb3d0efc3f962894f`，未修改产品源码。
- 在最终发布提交 `62f30a5` 重新运行严格回归，全套通过，退出码 0，耗时 127.2 秒。独立 runner 的 PPID=1，使用 Node 22.23.3 和 npm 11.12.1，真实事件流与 shim 污染检查通过。对应的 [main CI](https://github.com/Sunnyshinnny776/cc-pets/actions/runs/50646300302) 通过。
- package、裸二进制、App 内二进制和两个 plist 版本字段均为 `2.6.0`，本地构建的裸二进制与 App 严格签名验证通过。封面右上角为 `v2.6.0`。已核对 116 个本地链接和 4 个 tag 链接的目标路径。
- 已推送 annotated tag `v2.6.0`，指向上述发布提交。已发布 [CC Pets 2.6.0](https://github.com/Sunnyshinnny776/cc-pets/releases/tag/v2.6.0)，发布时间为 `2026-12-20T15:56:35Z`，为 Latest 正式版本，非 draft、非 prerelease。
- GitHub Release 正文、raw.githubusercontent.com 与 jsDelivr 上的 tag 文件均和本地 `docs/release-notes-v2.6.0.md` 逐字节一致。用更新器解析函数读取线上正文，得到中英各三条要点，无截断或跨语言内容。
- 未执行 npm 发布或本机安装，未构建正式签名的 npm 发布包。未人工验收真实 Slack 跨机收发与附件、Antigravity Sidecar、Rex 标签跳转、真实会话终端跳转或实际宠物制作。

## 发布准备快照

以下保留发布准备阶段的记录，其中「尚未发布」「未执行」等状态以当时为准。

2026-12-20 在 `publish` 完成发布准备，版本材料及代码提交为 `a24cd0b`，尚未正式发布。准备前从 `94802fd` 快进 31 个提交至 `c0982495883d18d8ae9b2cea0732541a576cf7aa`，与当时的远端 `publish` 一致。以上一正式版 `v2.5.0` 为基线，核对 PR #34、#35、#37、#38 和预发布记录，版本从 `2.6.0-beta.19` 调整为 `2.6.0`。

[上一版发布状态](release-status-v2.5.0.md)按原文归档。更早记录见 [v2.4.0](release-status-v2.4.0.md)、[v2.3.0](release-status-v2.3.0.md)、[v2.2.1](release-status-v2.2.1.md) 和 [v2.2.0](release-status-v2.2.0.md)。

## 发布材料

[双语 Release Note](release-notes-v2.6.0.md)、[中文更新记录](../CHANGELOG.zh-CN.md)、[英文更新记录](../CHANGELOG.md)及双语 README 的版本摘要按「新功能」和「bug 修复」组织。Release Note 逐项介绍 10 项功能并列出 22 条修复，包含测试版期间修正的问题。App 读取的三条要点覆盖宠物发现与制作、Antigravity、Slack 跨机协作。升级提示随对应功能列出。

保留原有 beta 和正式版本记录。`Unreleased` 已清空。CHANGELOG 日期暂用准备日，若实际发布日不同，发布负责人需在打 tag 前调整。Release Note 链接指向待创建的 `v2.6.0` tag。双语 CONTRIBUTING 仍记录已发布的 v2.5.0，待正式发布后更新。

## 本地验证

| 检查 | 本轮结果 |
| --- | --- |
| 严格回归 | `CC_PETS_STRICT=1 npm test` 使用独立版 Node 22.23.3 和 npm 11.12.1 全套通过，退出码 0，最终回归耗时 118.7 秒，覆盖包含 Agy 和 Agy App 简称的版本。除本状态记录外，21 个待交付文件在测试前后的 SHA-256 均一致。独立 runner 的 PPID 为 1，Bridge、配置保留、真实事件流及 shim 隔离检查通过。 |
| 环境差异 | 首次使用 Homebrew Node 25.9.0 运行时，Bridge 测试将 Node 复制为模拟 Antigravity 后端，副本找不到相对路径下的 `libnode.141.dylib`，在 `tests/bridge-harness.mjs` 退出。只为重跑切换 Node，未修改测试或产品源码。该 Homebrew 环境仍有此限制。 |
| Slack 辅助程序 | `zsh tests/remote-helper-upgrade.zsh` 通过。使用临时钥匙串和模拟 Slack 响应，验证两个宿主复用授权、替换辅助程序时拒绝访问及凭据清理。 |
| 版本及签名 | package、裸二进制、App 内二进制、两个 plist 版本字段均为 2.6.0。裸二进制与本地 App 严格签名验证通过。Studio 命令与随包 Skill 均为 1.0.0。 |
| 版本说明与本地化 | `ReleaseNoteHighlightsForLanguage` 实际解析英文 42、39、46 字符，中文 28、28、27 字符，均无截断。精确标题检查和 `node tests/check-l10n.mjs` 通过。 |
| 桌宠工作室 | 在隔离目录中渲染实际 AppKit 页面，核对 720、520 和 519 pt 内容区。中英文三个标签始终同排，指引单行完整显示。520 pt 窗口内容区扣除边距和常驻滚动条后可用 447 pt，英文指引占 429 pt，中文占 395 pt。 |
| 会话列表 | 在隔离环境中用模拟会话渲染中英文 AppKit 页面。520、639、640、720、1120 pt 下核对五个表头、会话昵称、长目录名提示、动作下方的时间和终端跳转目标。另测空列表与常驻滚动条，验证长目录名按可用宽度显示为 `…payroll-preparation`、`…preparation` 或完整名称，副行不重复显示客户端名。工作目录取上报路径的最后一段，不推断 Git 分支或仓库根目录。 |
| 封面 | [封面](images/cover.png)已目视确认 v2.6.0，尺寸 2560×1280，仅版本数字区域 247 个像素变化。 |
| 文档与历史 | 已核对 75 个本地链接、4 个待创建 tag 的目标路径、双语章节、修复清单和历史文件。旧版状态及 beta.19 起的既有 CHANGELOG 历史逐字节不变。 |

未在运行中的 App 内人工验收完整双语交互、真实 Slack 跨机收发与附件、Antigravity Sidecar、Rex 标签跳转、真实会话终端跳转或实际宠物制作。未安装到用户环境，未构建正式签名的 npm 发布包。本轮日志及辅助校验文件位于本地忽略目录 `.build/release-prep-v2.6.0/`。

## 界面截图

[会话列表](images/main-menu-sessions.png)和[桌宠工作室](images/main-menu-pet-studio.png)使用隔离环境中的 AppKit 页面和示例数据。

## 交接（发布准备快照）

以下记录截至推送前。推送和 PR 创建已获授权，实际结果以远端分支及 PR 记录为准。

| 阶段 | 本轮状态 |
| --- | --- |
| 本地提交 | `a24cd0b` 已包含版本专用 Release Note 和全部 22 个已验证文件 |
| push 到 publish | 未执行 |
| PR 创建 | 未执行 |
| PR 合并 | 未执行 |
| main 集成与复验 | 未执行，由 main 负责人按授权完成 |
| 正式 tag | 未创建 |
| GitHub Release | 未发布，须使用 tag 中的双语 Release Note 原文 |
| npm 发布 | 未执行，由 npm 发布负责人另行协调 |
