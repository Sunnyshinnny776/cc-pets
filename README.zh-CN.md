<p align="center">
  <img src="docs/images/cover.png" alt="CC Pets v2.6.0：高清 ByteMochi、桌宠工作室、Antigravity 和 Slack 跨机协作">
</p>

# CC Pets

[English](./README.md) | 简体中文

一个支持 Codex、Claude Code 和 Antigravity（CLI 和 App）的 macOS 原生桌宠。可以独立启动，也会随已接入的 CLI 启动，
显示会话状态、额度和本地 Token 用量。

## v2.6.0

### 新功能

- **挑一只宠物，或自己做一只**。高清 ByteMochi 会眨眼、四处张望，闲久了还会打盹。
  在「宠物」页预览 PetDex 社区宠物，或用「桌宠工作室」给自己的桌宠补动作。
- **接入 Antigravity**。查看 CLI 和 App 的会话状态，分别统计 Token 用量，按账号查看 Gemini 订阅额度。
- **跨 Mac 协作**。在「桥接 → 远程连接」配置 Slack 后，可以发现其他 Mac 上的在线会话，
  互发消息和附件，在原线程里继续讨论。
- **跳回 Rex**。点击状态卡回到本机会话，开启 Rex 的 Remote Control 后还可选中对应标签页。

### bug 修复

- 修复切换动画时偶发的闪退。
- 修复处理低额度提醒时的闪退。
- 修复 Codex 恢复会话后状态卡跳错终端的问题。

详见[版本说明与升级提示](./docs/release-notes-v2.6.0.md)和[完整更新记录](./CHANGELOG.zh-CN.md)。

## 界面预览

<p align="center">
  <img src="docs/images/liquid-glass-panel.png" width="48%" alt="Liquid Glass 主题下的中文额度面板"> <img src="docs/images/liquid-glass-menu.png" width="48%" alt="中文右键菜单与面板主题子菜单">
</p>

## 功能

- App 与 CLI 支持英语和简体中文，界面语言可即时切换
- macOS 26 及以上可在经典与原生 Liquid Glass 两种面板主题之间切换
- 随 Codex、Claude Code 或 Antigravity CLI 自动启动，无需打开对应桌面版
- 多个支持的 CLI 会话共用一个桌宠。最后一个经 CC Pets 启动的 CLI 退出后，Codex 和 Antigravity 桌面端都未运行时，桌宠自动关闭
- 鼠标悬停口袋时展开额度详情面板，显示 Codex、Claude 和 Antigravity 的 5 小时额度、周额度与重置时间
- reset 时间自动转换为 Mac 当前系统时区，例如 `Jul 22 3pm America/Los_Angeles` 在上海时区显示为 `7/23 06:00:00`
- 支持待机、左右拖动、身体两侧感应、头部/脚部悬停和点击反馈动画
- 待机呼吸、随机小动作（11 行素材会转头看鼠标）、拖动时的水平滞后与落脚回弹
- 桌宠以自己的口吻播报 Agent 状态，闲着时还会自己碎碎念，台词和频率都可自定义
- 支持拖动桌宠位置，右键「帮助」中检查更新或查看关于；用量定时自动刷新
- 发现新版本时桌宠用气泡提醒并附上更新要点，点击即可打开更新对话框
- 响应 Codex 与 Claude Code Agent 的思考、工具调用、审批、子 Agent、完成和失败状态
- 在桌宠旁显示脱敏后的玻璃 Agent 状态卡片，可展开、折叠并显示活跃 CLI 会话数
- 点击任意 Hook 状态卡，可返回触发该事件的终端；直接启动、没走包装脚本的会话同样可以回跳
- 点击状态卡右侧圆形图标，可从最近 8 个在线 Agent 终端会话中选择并回跳
- 圆形图标右上角以角标显示正在等待审批的会话数，这些会话在会话列表中置顶
- Agent 停在等待审批或思考态超过阈值时主动提醒，并把状态卡重新推到眼前
- 支持第三方 CLI Agent 通过统一 Provider 事件协议接入动画和状态
- 可选记录最近 7 天的本地额度历史，并在额度卡片中显示趋势
- 可分别启用任务完成、失败、等待审批和响应超时的 macOS 系统通知
- 内置一个原创素材，更多桌宠可从兼容 PetDex 的素材源按需下载到本机
- 提供普通的主菜单：概览、会话与 CC Bridge 消息、按模型的 Token 用量、全部设置和内置诊断（见[主菜单](#主菜单)）
- 可以常驻菜单栏：一键查看会话、各账号额度和今日用量，也可以完全隐藏桌宠（见[菜单栏](#菜单栏)）
- 使用原生 AppKit，运行时不依赖 Electron

## 主菜单

除了右键菜单和悬停额度面板，CC Pets 还有一个普通的 App 窗口，集中看会话、用量和设置。
从右键菜单（**主菜单**）、应用菜单或终端都能打开：

```bash
cc-pets open               # 上次看的页面
cc-pets open overview
cc-pets open sessions
cc-pets open bridge
cc-pets open usage
cc-pets open accounts
cc-pets open general       # 还有 pet、accounts、alerts、diagnostics
```

<p align="center">
  <img src="docs/images/main-menu-overview.png" width="48%" alt="主菜单概览页：宠物、今日 Token 用量和各账号额度卡片">
<img src="docs/images/main-menu-usage.png" width="48%" alt="主菜单用量页：按模型堆叠的近 30 天每日用量图和模型明细表">
</p>

- **侧边栏**：顶部是会动的当前宠物和它的状态，下面分两组：**工作台**（概览、会话、桥接、用量、宠物、多账号）
  和**通用**（提醒、设置）。诊断放在最底下，有问题要处理时带角标。
- **概览**：宠物和它此刻在做什么，今日总用量和输入、输出、缓存输入、请求数，诊断发现问题时的提醒，
  以及 Claude / Codex 的简洁账号卡片：订阅模式展示 5 小时和本周的剩余额度环、重置时间与本周节奏；API 模式展示本月调用、Token 总量，并补充日均调用及输入/输出 Token。数据与悬停面板同源。每个已登记账号独立显示一张卡片，两列排列；「查看诊断」位于名称后，仅在该账号确实有诊断问题时出现。暂未采集到额度不视为配置异常。
- **会话**显示本机在线会话，等待审批的置顶。会话列显示「Codex · 昵称」等短名，悬停可查看完整会话名。Antigravity CLI 和 App 在列表中分别显示为 `Agy` 和 `Agy App`。
  「工作目录」显示会话上报的当前目录名，过长时优先保留末尾完整词组，悬停可看全名。「执行动作」下方显示最近活动时间。
  在「操作」列点击「跳到终端」可回到对应会话，窄窗口显示终端图标。
- **桥接**：查看消息动态、配置 Slack 远程连接、调整会话行为、免审批和消息提醒。
- **用量**统计本机 Claude Code、Codex、Antigravity CLI 和 Antigravity App 最近 7、30、90 天的 Token 用量。「全部」包含所有来源，Antigravity CLI 和 App 各有独立筛选。顶部和概览同一套五格：总用量
  （输入 + 缓存写 + 输出 + 缓存输入 + 后台用量）、输入、输出、缓存输入（附命中率）、请求数。本机 Codex SQLite 日志补充的后台用量仅计入总量，不推算 Token 明细。每日柱状图按模型分色堆叠，
  颜色固定跟着模型走，可以在这五项之间切换；点图例或表格里的模型只看它，鼠标移到柱子上看当天各模型的数值。
  数据全部来自本机会话日志，不会发送到任何地方；按日归档让 Claude Code 清理旧转录之后，历史仍然留得住。
- **多账号**可添加 Claude、Codex 或 Antigravity CLI Home，查看目录与集成状态，并通过「管理」菜单修复、重命名、重新定位或移除自定义 Home 的集成。「悬停面板显示」可调整各账号的用量展示模式和额度卡片顺序。
- **宠物 / 提醒 / 设置**：桌宠设置按用途分组（宠物：选宠物、确认删除未选中的自定义宠物、大小、碎碎念、点击互动、导入 Codex 素材；提醒：系统通知、桌面状态卡；
  设置：语言、窗口外观、系统状态、显示位置、面板外观和素材目录），另有更细的项（比如连击阈值、可以连续调节的玻璃压暗，菜单里仍是四档）。
  右键菜单只留最常用的几项：管理桌宠、宠物大小、显示消息气泡、用量展示模式和面板主题，其余都到这里改。改动会立刻作用到桌面上的宠物，在菜单里改的也会同步显示在这里。
- **诊断**：和 `cc-pets doctor` 同一套检查，要处理的问题置顶，每条带所属模块、修复命令和「复制命令」；
  正常项折叠成一行。还有「重新检查」和「复制报告」（路径显示为 `~`，可以直接贴进 issue）。
  已登记账号的 Hooks 和 Claude status line 问题可点「自动修复」或「全部修复」，修复前备份配置及相关脚本，完成后自动重新检查。备份路径显示在页面上，其中 `manifest.json` 记录原文件路径、权限及备份文件；修复失败时显示原因，其他问题仍需复制命令执行。普通 `cc-pets doctor` 仍然只读。PATH 顺序那一项在这里只提示去终端运行 `cc-pets doctor`：
  桌宠进程自己的 PATH 不是你终端的 PATH。版本检查比较本地包、当前运行的原生程序与已安装 App；
  源码 checkout/worktree 显示「本地源码包」，npm 安装显示「本地 npm 包」，无法确认来源时显示「本地包」。
  这些标签不表示 npm 已发布该版本；线上版本由更新检查单独查询。

主菜单窗口在打开时才创建，关闭即释放，其页面关闭后不运行后台任务。Dock 图标和应用菜单只在窗口打开期间出现，
窗口最小化后点 Dock 图标可以恢复。可选的菜单栏状态图标由「设置 → 显示位置」独立控制，不受主菜单窗口开关影响。

### 菜单栏

在 **主菜单 → 设置 → 显示位置** 选择 CC Pets 出现在哪里：**仅桌宠**（默认）、**桌宠 + 菜单栏**
或 **仅菜单栏**。有菜单栏图标时：

- **左键**打开精简的玻璃面板，风格与悬停面板一致：宠物和它此刻在做什么；最多 5 个在线会话
  （等待审批的置顶，点一行跳到对应终端）；每个账号一行，显示 5 小时额度环、本周剩余和下次重置时间
  （API 账号显示本月 Token 和调用次数；订阅账号排在前面）；今日总用量；**显示桌宠**和**主菜单**。有新版本时这里也会
  出现「更新到 x.y.z…」。趋势、Token 明细和系统状态仍在悬停面板和主菜单里。点面板外或按 Esc 关闭。
- **有会话等待审批时**，左键改为直接跳到那个会话的终端（会话列表里排第一的那个，处理完再点就是下一个）。
  按住 ⌥ 点击仍然打开面板；取不到该会话的终端时也照常打开面板。
- **右键**（或按住 Control 点击）打开和右键桌宠相同的菜单，**主菜单**和**退出**都在里面。
- 图标是一个带 `>_` 提示符的描边终端窗口，颜色与状态卡同步：待机为菜单栏原色，Agent 工作中为蓝色，
  任务完成为绿色，失败为红色。等待审批是唯一需要你动手的状态，显示为橙色 `•••`。
  状态卡回落待机（约 1 分钟没有新事件）时恢复菜单栏原色，因此隐藏桌宠时也能看到 Hook 动态。
- 图标旁用红色数字显示等待审批的会话数。打开 **菜单栏显示额度** 后会附上订阅账号中最低的
  5 小时剩余额度，20% 及以下为橙色，10% 及以下为红色；关掉开关后不显示数字，额度低时也一样。

**仅菜单栏** 会隐藏桌宠、状态卡、说话气泡、更新气泡和悬停面板。碎碎念直接跳过、不占每小时预算，
因此低额度提醒只剩菜单栏数字变色。Agent 状态跟踪、额度采集和系统通知照常运行。
最后一个托管 CLI 退出且 Codex 桌面端未运行时，菜单栏图标随桌宠一起消失；独立启动时会保持运行，直到手动退出。

## 互动方式

### JetBrains IDE 终端跳转

基于 IntelliJ 平台的 JetBrains IDE（IDEA、PyCharm、WebStorm、GoLand、CLion、PhpStorm、RubyMine、Rider 等）
2026.2 / 2026.3 的本地 Reworked 终端可通过 **CC Pets Terminal** 插件精确跳转。
在桌宠「设置 → 通用 → 终端跳转」中，每个检测到的 IDE 一行，点「安装」确认后插件会写入该 IDE 的插件目录；
IDE 正在运行时重启即可加载，打开项目后自动连接，无需配置端口。随 CC Pets 带来新版插件时，该行会显示「更新」。
自定义了插件目录（`idea.plugins.path`）的 IDE 退回手动安装：Settings → Plugins → ⚙ → Install Plugin from Disk。
每个 IDE 以及稳定版与 EAP 的插件相互独立；Classic 和远程终端暂不支持。
详细安装、构建和本机通信说明见 [插件说明](plugins/jetbrains/README.md)。

### VS Code 终端跳转

VS Code 1.80+ 及其分支（Cursor、Windsurf、VSCodium、Insiders 等）可通过 **CC Pets Terminal** 扩展
精确跳到集成终端，面板、分屏和编辑器区里的终端都支持。在「设置 → 通用 → 终端跳转」中每个检测到的应用一行，
点「安装」确认后用该应用自带的命令行工具安装随包 VSIX；已打开的窗口通常自动连接，否则执行「Developer: Reload Window」。
没有命令行工具的应用退回手动安装：扩展视图 → ⋯ → 从 VSIX 安装…。未安装扩展时点击卡片只会激活应用；
远程窗口（SSH、WSL、容器）暂不支持。详见 [扩展说明](plugins/vscode/README.md)。

### Agent 工作状态

| Agent 事件 | 桌宠反馈 |
| --- | --- |
| CLI 新会话启动 | 挥手唤醒 |
| 提交用户提示、Agent 思考 | 思考动画 |
| 执行 Shell 命令 | 跑动动画 |
| 编辑或写入文件 | 工作动画 |
| 读取、搜索或调用 MCP | 观察动画 |
| 等待审批 | 提醒动画 |
| 启动子 Agent | 子 Agent 动画 |
| 工具执行成功 | 完成动画 |
| 工具执行失败 | 失败动画 |
| 当前回合或子 Agent 结束 | 告别后恢复待机 |
| 当前会话退出 | 切换到其他在线会话或恢复待机，不播放完成动画 |

Agent 动画分别由 Codex Hooks 和 Claude Code Hooks 驱动。首次安装或 Codex Hook 内容更新后，启动 Codex 并执行
`/hooks`，检查并信任 CC Pets Hook；未经信任的用户级 Hook 会被 Codex 安全机制跳过。
Claude Code Hook 会合并到 `~/.claude/settings.json`，现有的 `env`、`model`、`statusLine`
以及其他 Hooks 都会保留。额度采集块会注入现有 status line 脚本，但配置中的 `command`
仍保持原脚本路径，Claude Code 可以继续查找和修改该脚本；脚本输入会同时提供给原状态栏
和桌宠，原有输出不变。
通过 npm 安装或升级时会校验发布者预签名的应用和 CLI、安装或更新两套 Hooks，并配置 shell 集成；如果旧版桌宠正在运行，
安装器会自动重启桌宠，使新版本生效。`cc-pets install` 用于手动修复或重新初始化。

Antigravity CLI 通过 Gemini 全局 Hooks 接入状态卡、审批提醒、卡住提醒、主菜单与菜单栏展示和系统通知，和 Claude / Codex 一致。
Antigravity App 的对话共用同一份 Hooks，以「Antigravity App」显示，点状态卡回到 App。审批状态只对 CLI 可用。
运行 `agy` 保留原生终端界面，也可以显式运行 `agy-with-pet`。`cc-pets doctor` 检查启动入口、Hooks 和 Bridge MCP，
`cc-pets paths` 列出配置文件的位置。

通过 `codex-with-pet` / `claude-with-pet` 启动时，包装脚本会在 Agent 启动前记录终端身份，
这是最精确的来源。直接运行 `codex` / `claude`、或终端窗口早于 shim 安装就已打开的会话，
会回退到内核信息：从进程树解析控制终端和承载终端的应用，这些会话的状态卡同样可以点击回跳。
这类会话没有 pid 文件，只要 Hook 还在持续发事件就会留在最近会话列表里，闲置 60 秒后移出列表。

Codex 桌面端的持久化聊天也会出现在会话列表并计入在线数量，按当前应用实例判断存活；后台临时任务不计入。
重启桌宠可恢复近期桌面会话记录，不重播动画或通知，未完成的状态恢复为待机。收到会话结束事件后移除该聊天，
并切换到其他在线会话或恢复待机；未收到结束事件时，聊天可能保留到桌面应用退出。桌面会话启动不播放 CLI 的启动动画。

所有 Hook 状态卡都可以点击；右侧圆形状态图标会展开最近 8 个在线 Agent 终端会话。
macOS Terminal 和 iTerm2 会按 TTY 精确选中对应标签页或 Session，Ghostty 1.4+ 还支持精确选择分屏。
Rex 默认只能选中会话；在 Rex 设置 → General 中打开 Remote Control 后可选中标签页。通过 Rex 连接的远程主机不支持。
VS Code 和 JetBrains IDE 通过随包扩展精确选择终端；未安装扩展时，以及 Warp、WezTerm 和旧版 Ghostty，
仅前置对应应用。跳转 Terminal、iTerm2、Ghostty 或 Rex 时，macOS 可能要求 Automation 权限，
可在「设置 → 终端跳转」管理权限与扩展。

### 小信使

开启 CC Bridge 后，跨会话消息送达时会有一只迷你 ByteMochi 带着信跑过来，把信抛到状态卡右侧的圆形图标上，
未读数和跳转入口都在这个图标上。状态卡收起时，信交给桌宠。
未读角标等第一封信到达后才亮。抛信前送达的消息都由同一只带来，有几条抛几封，最多 20 封；抛信后又来的消息会另派一只。

默认开启，可在「桥接 → 桥接设置 → 桌宠提醒 → 信使动画」关闭。系统开启「减弱动态效果」时不出现。

### 鼠标互动

| 操作               | 桌宠反馈                                                 |
|--------------------|----------------------------------------------------------|
| 鼠标移动到头部     | 播放头部互动动画                                         |
| 鼠标移动到口袋     | 播放口袋互动动画，并从桌宠左侧展开 Codex/Claude 额度面板 |
| 鼠标移动到脚部     | 播放脚部互动动画                                         |
| 鼠标移动到身体右侧 | 播放右侧感应动画                                         |
| 鼠标移动到身体左侧 | 播放左侧感应动画                                         |
| 单击桌宠           | 播放一次俏皮反馈动画                                     |
| 按住并向右拖动     | 播放向右拖行动画，同时移动桌宠                           |
| 按住并向左拖动     | 播放向左拖行动画，同时移动桌宠                           |
| 鼠标移开或拖动结束 | 恢复默认待机动画                                         |
| 右键桌宠           | 切换桌宠、调大小、消息气泡、用量展示模式、面板主题、「帮助」、打开主菜单、退出 |

右键菜单「宠物大小」提供 50%～200% 的滑动条，拖动时实时缩放并显示百分比，
点击「恢复默认」回到 100%。大小会自动保存，切换桌宠或重启后保留；缩放时脚底位置固定。
Hook 状态卡和消息气泡在宠物小于 100% 时同比例缩小，文字、图标和点击区域一起缩放；
宠物放大到 100% 以上时，状态卡与气泡保持原尺寸。

右键菜单「面板主题」提供「经典」和「Liquid Glass」，默认使用经典样式。
选择后立即应用于额度面板、状态条和说话气泡，并在重启后保留。Liquid Glass 使用系统原生玻璃，
仅在 macOS 26 及以上可选；构建原生玻璃支持需要 macOS 26 或更新的 SDK。同一子菜单里的「玻璃压暗」
可在通透（0%）、轻度（25%）、标准（50%）、清晰（100%）之间切换，作用于额度面板、状态卡和
说话气泡：档位越低越通透，档位越高在浅色背景上越容易看清。

### 启动前检查 Shadowrocket

在 **主菜单 → 设置 → 启动保护** 打开「Shadowrocket」开关（默认关闭）。
启动保护按软件分别配置，当前提供 Shadowrocket，后续软件可在同一分组增加独立开关。
通过 CC Pets 包装器启动 `claude` / `codex` 并使用官方端点时，会先确认 Shadowrocket 的系统 VPN
状态为已连接，再向对应服务的 `/cdn-cgi/trace` 发起 HTTPS GET，检查出口 IP 和地区；失败会在终端提示原因并返回非零退出码，
不会启动 CLI，也不会登记会话或发送启动事件。关闭开关后不进行网络检查。
`agy` 只检查 Shadowrocket 是否已连接：Google 的服务域名没有 `/cdn-cgi/trace` 这类端点，无法核验出口地区。

仅识别 Shadowrocket 的 VPN 配置，不把「应用进程正在运行」当成代理已连接。
Claude 默认检查 `api.anthropic.com`；Codex 根据当前 Home 的 `auth.json` 选择：ChatGPT 登录检查
`chatgpt.com`，API Key 登录检查 `api.openai.com`。登录模式未知且两个候选端点均为官方端点时，两者都必须通过。
返回的 `ip`、`loc`、`h` 必须有效且匹配目标域名；`loc=CN` 或 `HK` 会阻止启动。
请求失败、非 HTTP 200、无效响应、未知地区、TLS 错误或超时也会阻止启动；成功时在终端显示域名、出口 IP 和地区。
每次尝试连接最多等待 8 秒，请求总计最多 15 秒，外层进程保护时限为 16 秒。
临时传输故障或 HTTP 502 / 503 / 504 会间隔 1 秒重试一次，重试前再次确认 VPN 连接状态。
两次请求均超时时，每个域名约等待 31 秒，另加 VPN 检查及进程开销。
被拦截地区、无效 trace 和证书错误不重试。失败提示区分连接、响应及进程超时，
显示尝试次数和 DNS / TCP / TLS / 响应的累计耗时。不再额外做系统 DNS 或首页 HEAD 探测。
请求不带账号凭据，正常校验证书，忽略 `~/.curlrc`，不跟随重定向。

Claude 支持当前 `CLAUDE_CONFIG_DIR` 下 `settings.json` 中的网络环境变量及终端代理变量，
优先使用其中的 `ANTHROPIC_BASE_URL`。Codex 支持 `CODEX_HOME/config.toml` 中常见的单行字符串
路由配置（`model_provider`、`profile`、`model_providers.<id>.base_url`、`chatgpt_base_url`）、
`--profile` / `-p`、`OPENAI_BASE_URL` 和终端代理变量。自定义端点、Codex 本地模型及 Claude 的
Bedrock、Vertex、Foundry 模式会跳过 VPN 和出口地区检查。无法从支持的设置确认实际端点时，默认提示后继续启动。
开启「严格保护」后，无法确认端点时将阻止启动。
企业托管网络配置不在支持范围内。此检查不验证账号、密钥或服务支持地区，也不能保证探测后出口不变。
直接启动原始 CLI 二进制或桌面客户端不会经过此保护。

### 界面语言

主菜单「设置」页的「语言」提供「跟随系统」和所有已打包的语言，目前是「English」「简体中文」。
跟随系统时，取 macOS 首选语言里第一个支持的语言，都不支持就用英文。菜单和面板立即切换；对话框里的系统按钮在下次启动后跟上。
选择会写入 `~/.cc-pets/language`，`cc-pets` 命令、hooks 和 CC Bridge 消息因此使用同一种语言；
单次命令可以用 `CC_PETS_LANGUAGE=en` 或 `zh-Hans` 覆盖。如果从没改过 `~/.cc-pets/speech.txt`，
它会换成新语言的默认台词；改过的台词保持不动。想贡献其他语言的翻译，
见 [新增一种语言](./CONTRIBUTING.zh-CN.md#新增一种语言)。

右键菜单中的「管理桌宠」只扫描 `~/.cc-pets/pets/`（见 [素材管理](#素材管理)）和包内素材，
**不会**去读 `~/.petdex/pets/` 和 `~/.codex/pets/`——那两个目录由 PetDex CLI 和 Codex 写入，
混在一起就找不到自己装的宠物了。要用 Codex 那边的素材，打开主菜单「宠物」页的“导入 Codex
素材”开关，它们会被复制进你自己的目录（见 [导入 Codex 素材](#导入-codex-素材)）。

外部桌宠使用目录名作为菜单名称，内置桌宠使用素材文件名（不显示扩展名）。选择后立即
切换并持久保存；下次启动会继续使用上次选择的桌宠。该菜单只负责切换已有素材，不提供
添加或删除功能。

素材列表在启动时加载一次，之后按 `~/.cc-pets/pets/` 的修改时间判断是否需要重扫：
`cc-pets pet add` / `remove` 会改动这个目录，因此增删素材后打开菜单就能看到，
不需要重启桌宠，也不需要重新编译；没有增删时打开菜单只做一次 `stat`，不会遍历目录。

外部素材遵循 Codex 桌面端的 `spriteVersionNumber` 协议：字段缺失或为 `1` 时按
`1536×1872`、`8×9` 网格解析；为 `2` 时按 `1536×2288`、`8×11` 网格解析。
v2 新增的最后两行用于十六向鼠标跟随；只在桌宠空闲时启用，拖动、悬停互动和
Agent 状态动画会优先播放。

### 桌宠工作室

打开「主菜单 → 宠物 → 桌宠工作室」，为需要的客户端点击「安装 Skill」，再到该客户端新开会话。
选择创建新宠物、升级已有宠物、补充动作或修复素材，复制提示词并粘贴到会话里。
可从同一页打开制作工作空间。制作新画面需要生图工具或自备图片。

CC Pets 随应用提供离线的 [cc-pets-studio](skills/cc-pets-studio/SKILL.md)，
默认不会安装到任何 AI 客户端。各客户端独立管理，更新应用也不会改动你安装的 Skill。
页面支持检查版本、手动更新和卸载。已修改的托管版本会先提示，确认后备份至
`~/.cc-pets/skill-backups/`。手动安装的同名目录不会被覆盖或删除。卸载 Skill 会保留宠物和工作空间。

| 客户端 | 安装目录 |
|---|---|
| [Codex CLI](https://developers.openai.com/codex/skills) | `~/.agents/skills/cc-pets-studio/` |
| [Claude Code](https://code.claude.com/docs/en/skills) | `~/.claude/skills/cc-pets-studio/` |
| [Antigravity CLI](https://antigravity.google/docs/cli/gcli-migration/) | `~/.gemini/antigravity-cli/skills/cc-pets-studio/` |

**制作宠物增强副本**。Studio 支持与 ByteMochi 相同的[分层待机](skills/cc-pets-studio/references/hd-clips.md#眼睛与偶发动作)，包括自然眨眼、眼神微动、部件偶发抖动和尾巴摆动。
这些效果需要对应图层。旧版整身眨眼动作仍按日常动作播放。
可以让 AI 按 Skill 指引制作，也可以直接使用原生 `cc-pets studio`，无需额外运行环境。
在「桌宠工作室」中更新已安装的旧版 Skill。以下示例使用随 App 安装的内置素材。

```sh
sheet="$HOME/Applications/CC Pets.app/Contents/Resources/BundledPets/ByteMochi"
work="$(cc-pets studio workspace ByteMochi)"
cc-pets studio inspect "$sheet" "$work/idle.png"
cc-pets studio plan "$sheet" "$work/plan" --kind creature
```

内置 ByteMochi 已包含高清精灵图、分层待机和独立动作。已有分层的宠物可用 `cc-pets studio inspect "$sheet" "$work/layers" --export-layers` 导出图层，编辑后用 `cc-pets studio repair "$sheet" "$work/package" --layers "$work/layers"` 保留其他动作与配置。

升级未分层的宠物时，将 `sheet` 换成对应的目录，
根据 `idle.png` 选帧。用 `cc-pets studio build "$sheet" "$work/package" --blink CLOSED OPEN`
打包时，先填闭眼编号，再填姿势最接近的睁眼编号。
插画可以使用 `--smooth` 改善缩放观感，它不会增加原画细节。查看 `preview.gif`（左原版、右增强）
和 `idle-review.json`，复核头部或脚底跳动明显的帧。工作文件留在
`~/.cc-pets/workspace/<原名>/<批次>/`。确认后选择一种安装方式。

- **仅新增**。运行 `cc-pets studio install "$work/package" --mode add`，安装名为原名加 `-HD`，重名时停止。
- **覆盖原宠物**。仅限已安装的外部宠物。运行 `cc-pets studio install "$work/package" --mode replace`，
  把完整旧目录移到本批次的 `backup-*/<原名>/` 后按原名安装。若安装失败，脚本会尝试恢复旧目录。

两种模式都只把运行文件装进 `~/.cc-pets/pets/`。扩展文件 `cc-pet.json` 与原图指纹绑定，
替换精灵图后需要重新制作。旧版本忽略此文件。

非生物桌宠可以用 `--kind machine`、`--kind object` 或 `--kind abstract`。这些预设会关闭
额外的呼吸、随机张望、鼠标跟随、连击表情和落地压扁，保留原图自带的动作。
例如纸箱可用 `--kind object --idle-frame 0` 固定待机，机器人可用 `--kind machine --track`
启用已有的 v2 方向图。没有休眠素材时不会自动进入休眠。

制作[全套精灵图、独立部件和扩展动作](skills/cc-pets-studio/references/hd-clips.md)时，
上方的 `plan` 命令会输出角色参考和逐行绘制清单，生成新画面需要另配生图工具或提供原画。
可选的 `--layers` 支持固定、旋转、摆动和亮暗变化。提供 `--rows` 后，工具会校验并拼装整套动作。

人形角色可用 `--kind humanoid --personality lazy --actions yawn stretch chin-rest`
规划[独立日常动作](skills/cc-pets-studio/references/gestures.md)。每个动作可以有独立权重和冷却时间。
`--actions` 会替换默认列表。完整制作时，Skill 会按角色结构评估动作、表情、部件、休眠和特色表现。
规划时可加 `--features blink gaze twitch twitch`，表示需要眨眼层、眼神微动和两个独立抖动层。
打包时将计划目录作为 `--plan DIR` 与素材一起传给 `build`。缺少已选动作或能力时，Studio 会列出缺项并停止打包。画面质量仍需查看预览。

用 `cc-pets studio budget "$work/package"` 查看成品的扩展素材用量，也可传入已安装的增强宠物目录。
动作条带和分层图合计上限为 2400 万像素，达到 90% 时预警。单条动作和整张分层图各限 1200 万像素。
基础精灵图另计。合计超过 1200 万像素时，旧客户端可能跳过部分动作。
新版客户端兼容旧包中 `scan`、`track`、`emotes` 和 `rigid` 的数字 0 和 1，新包使用 JSON 布尔值。

交互区域存在重叠时，按“口袋、头部、脚部、身体左右侧”的优先级识别。拖动超过
3 像素后才进入拖动状态，避免普通点击被误判为拖动。

素材行与行为的对应关系：

1. 默认待机（6 帧）
2. 向右拖动（8 帧）
3. 向左拖动（8 帧）
4. 身体右侧感应（4 帧）
5. 头部悬停（5 帧）
6. 口袋悬停与额度展示（8 帧）
7. 脚部悬停（6 帧）
8. 点击反馈（6 帧）
9. 身体左侧感应（6 帧）

右键菜单中的“记录本地额度历史”默认关闭。启用后只在本机
`~/Library/Application Support/CC Pets/quota-history.json` 保存最近 7 天的数据，
每 15 分钟最多记录一次。系统通知也默认关闭，可在主菜单「提醒」页分别启用任务完成、
任务失败、等待审批和响应超时通知。最后一项在 Agent 停在等待审批超过 2 分钟、
或停在思考态超过 5 分钟时提醒一次；该会话有新事件后重新武装，下次卡住会再提醒。

Agent 状态卡片会根据屏幕剩余空间自动显示在桌宠上方或下方。点击桌宠旁的圆形箭头可以
折叠卡片；折叠后圆钮会显示当前活跃的 Codex/Claude CLI 会话数，点击后重新展开。卡片只展示
会话标签、脱敏状态和通用说明，不提供消息输入，也不会显示提示词、命令正文或模型输出。
标题优先使用 CC Bridge 会话名：自动名称缩写为「目录名.动物」，自定义名称保持原样；
没有 Bridge 名称时使用工作目录名，再回退到智能体名称。长标签保留末尾动物后缀，悬停可查看完整会话名和工作目录。
连续 1 分钟没有收到新的 Agent 状态事件时，卡片和圆钮会一起自动隐藏；下一次收到事件时
会重新显示并重新计时。

API 用量模式下，月度 Token 趋势将今日用量和记录天数分行显示；悬停可查看当前所选账号的峰值。
Codex 耗尽标记从采样时起五分钟后失效，从缓存恢复也不会延长有效期。

## 碎碎念

低额度提醒按订阅账号分别跟踪剩余 20%、10%、5% 阈值，注明触发账号，冷却期间排队播报。
首次采样、过期额度和 API 用量账号不触发提醒；普通额度台词的槽位使用剩余额度最低的订阅账号。

桌宠会以自己的口吻讲话：Agent 干活时讲的话直接写在状态卡副行上，闲着的时候单独冒气泡。
主菜单「宠物」页的「碎碎念」里可以整体开关、调频率、选择台词来源、改台词。

「台词来源」里可单选 **专属台词** 或 **默认台词**：专属台词优先使用当前宠物的
词库，缺少的小节沿用通用词库；默认台词只使用 `~/.cc-pets/speech.txt` 中的通用台词，
包括你对这份词库的修改。初始选择为专属台词，保持原有行为；选择全局生效，切换宠物和
重启后仍保留，不会覆盖任何台词文件。

### 频率

四个档位，一个开关同时管住四道闸——它们互相牵制，单调其中任何一道都不会真的变频繁：

| 档位         | 每小时最多 | 两句最短间隔 | 静默多久才算闲 | 每次判定的出话概率 |
|--------------|------------|--------------|----------------|--------------------|
| 很少         | 2 句       | 480 秒       | 300 秒         | 15%                |
| 正常（默认） | 4 句       | 240 秒       | 180 秒         | 25%                |
| 较多         | 8 句       | 120 秒       | 90 秒          | 45%                |
| 话痨         | 20 句      | 45 秒        | 45 秒          | 70%                |

Agent **正在干活**时（思考、调用工具、等待审批、子 Agent 工作等）不会插嘴，状态卡上的
工作文案优先级最高。只有状态卡处于「待机中」或压根没显示时才会碎碎念——所以开着终端
也照样会说话，不需要退出 CLI。借走状态卡副行说完一句后，副行会自动还原成状态文案。

### 编辑台词

主菜单「宠物」页「碎碎念」里的「编辑台词…」打开内置编辑器。桌宠说的**所有**话都在
`~/.cc-pets/speech.txt` 里，代码里没有第二份词库——首次启动时从 app 内的默认词库
拷一份出来，之后就只认这个文件。

语义只有一条：**文件里有什么就说什么**。没有合并、没有 replace、没有兜底，
删掉一节就是那个情境不吭声。

```
# 井号开头是注释，行尾的 " #" 之后也是注释
[idle]                  # 闲着没事
又没人理我。
今天也是划水的一天。
```

- `[情境]` 起一节，下面一行一句，直接改字、加行、删行
- 含中日韩文字的句子 30 字以内，纯英文等拉丁文字 40 个字符以内，超了那一行会被丢掉
- 写错只丢那一行，不会让整个文件失效

可以插入这些实时数据（连花括号一起写）：`{quota5h}` `{resetTime}` `{toolName}`
`{sessionMin}` `{failCount}` `{hour}`。取不到值时，用到该槽位的那一句会被整条跳过，
不会显示占位符。

编辑器的三个按钮：

- **试说一句** —— 选一个情境，桌宠当场把那一节里的一句说出来。读的是编辑器里
  **还没保存**的文本，槽位用示例数据填，所以不用等到真的额度告急才能看到效果
- **恢复默认台词…** —— 把编辑器内容换成默认词库，按 ⌘Z 可撤销，不保存不写文件
- **保存**（⌘S）/ **保存并关闭**（⏎）—— 保存时校验，问题当场列出来。
  校验没过或被 mtime 冲突取消时不会关窗，改动不会跟着窗口一起消失

### 给单只宠物写专属台词

上面那份 `speech.txt` 是**所有**宠物的通用台词。想让某一只换个口吻，编辑器顶部有一个
「**通用** / **当前宠物 · ×××**」的切换——切到右边，写的就只属于当前这只宠物，
存在 `~/.cc-pets/speech/<宠物名>.txt`（内置素材是 `builtin-ByteMochi.txt`）。

这一页**初次打开是空白的，这是正常的**：空白 = 这只宠物全部沿用通用台词。
不知道能写什么就点右上角 **填入默认模板**，它会把整份默认台词以**注释状态**填进来
（每行都以 `#` 开头，一句都不生效，这只宠物说的还是通用台词）。想让哪一节归它自己管，
把那一节行首的 `#` 去掉再改字就行。

手写的话，**只写想改的小节**就行：

```
# ~/.cc-pets/speech/external-团子.txt
[idle]
想吃糯米团…
兜里好像有点东西。

[done]
诺，任意门给你。
```

这样它闲着和完工时说自己的话，其余情境照旧用通用的。三种写法对应三种结果：

| 专属文件里 | 结果 |
| --- | --- |
| 没写这一节 | 用通用的 |
| 写了，下面有台词 | **整节接管**，通用的那一节一句都不参与 |
| 写了标签，下面空着 | 这只宠物在这个情境不吭声 |

注意是**整节替换而不是混着说**：写了 `[idle]` 的三句，它闲着时就只在这三句里挑。

专属这一页的规则比通用那份松得多——缺小节本来就是常态，所以「标签不能删」和
「`[state_*]` 至少留一句」两条都不适用，只剩逐行的那些检查（超长、槽位拼错、小节名写错）。
「试说一句」在专属没写该小节时会照实说出通用的那一句，并注明「这一节来自通用台词」。
按钮此时也变成 **清空这一页…**：清空即全部回落到通用，专属词库没有「默认」这个概念。
「填入默认模板」填的是注释版而不是直接可用的整份台词，也是同一个道理——直接填进
22 节未注释的台词，这只宠物就每一节都自己管、再也不会回落了，那正好毁掉这一页的用法。

切换宠物后编辑器会自动跟到新那只身上；这一页有没保存的改动时会先问一句。
删掉某只宠物的素材不会删它的专属台词文件，重新装回同名素材时台词还在。

校验分两级：

标签行是配置项，22 个一个都不能删。删掉之后编辑器里就看不见它了，用户既不知道少的是
哪个也不知道该写成什么样，所以保存时会**自动把标签加回原位**——台词还在的话会连同台词
一起归位——并在提示里说明补了哪些。能不能留空才分两种：

| | 行为 |
| --- | --- |
| 任何一行 `[标签]` 被删掉 | **自动加回原位**并告知，⌘Z 可撤销 |
| `[state_*]` 标签还在但台词删光了 | **拦下不给保存**。状态卡副行的正文只有这一个来源 |
| 情绪句标签还在但台词删光了 | 提示。这是合法选择，就是那个情境不主动开口 |
| 小节名拼错、句子超长、散句不在任何情境下 | 提示，只影响那一行 |
| 槽位名拼错（如 `{quotaLeft}`） | 提示。这类最难自查——句子看着没问题，运行时被整条跳过 |

文件被外部编辑器同时改过时，保存前会问一次，可以选覆盖或重新载入。

情境标签是稳定契约，不随版本改名：

- 情绪句（受频率档位的预算限制）：`done` `fail` `quota_low` `late_night` `long_session` `wake` `idle`
- 状态卡副行（由 Agent 事件驱动，不受预算限制）：`state_starting` `state_idle` `state_thinking`
  `state_auto_review` `state_approval` `state_subagent` `state_tool` `state_tool_bash`
  `state_tool_edit` `state_tool_read` `state_tool_done` `state_tool_failed` `state_completed`
  `state_failed` `state_notification`

### 调试开关

以下键用于调试和微调，现读现生效，不用重启。**域名是 bundle identifier
`com.universewang.cc-pets`**，写成 `cc-pets` 会落到另一个 plist 里，桌宠永远读不到，
表现为「设了没反应」：

```sh
defaults write com.universewang.cc-pets CCPetsSpeechFrequency -string chatty
defaults write com.universewang.cc-pets CCPetsSpeechCooldown -float 0      # 覆盖档位里的间隔
defaults write com.universewang.cc-pets CCPetsSpeechHourlyBudget -int 100  # 覆盖档位里的预算
defaults write com.universewang.cc-pets CCPetsBoredomScale -float 0.1      # 压缩无聊曲线与静默门槛
defaults write com.universewang.cc-pets CCPetsSpeechDebugTag -string quota_low  # 立刻弹一次，弹完自动清
defaults delete com.universewang.cc-pets CCPetsSpeechCooldown             # 交回档位
```

## 系统要求

- macOS 13 或更高版本
- Node.js 18 或更高版本，仅供 npm 安装与升级使用；桌宠本身以及 `cc-pets` 命令、Hooks、
  CC Bridge 都是原生程序，运行时不依赖 Node
- 已配置 Codex、Claude Code 或 Antigravity CLI（`agy`）中的至少一种
- zsh
- 从源码构建时需要 Xcode Command Line Tools，可通过 `xcode-select --install` 安装

## CC Bridge

[CC Bridge](./CC_BRIDGE.zh-CN.md) 是默认关闭的可选功能，让本机 Claude Code、Codex 和 Antigravity CLI 会话互发消息并预留文件。
原生 `agy` 在下一次模型调用时读取等待消息。[Antigravity App](./CC_BRIDGE.zh-CN.md#antigravity-app) 跟随 CC Bridge 总开关，首次打开过 App 后，开启 Bridge 会自动配置 Sidecar。
身份识别优先验证会话 ID；按 PID 回退时只接受唯一在线会话，共享宿主下身份不明确会拒绝操作。
Codex 消息使用接收方的 Home 投递。可选的 [Slack 适配器](./CC_BRIDGE.zh-CN.md#slack) 支持普通机器人收发消息，也能通过共用频道自动发现其他 Mac 的在线会话，新增电脑只需在同一频道登记。用 `电脑名/会话名` 跨机发送消息和附件，回复会回到原线程。
多个 Codex 会话共用 app-server PID 时，Agent 在每次 MCP 调用中传入 Bridge hook 提供的当前 `session_id`。
更新后需重新连接 MCP，以加载新的工具定义。

中文显示会为自动生成的会话名附加动物别名，发送消息仍使用原始名称或 ref。
没有持久化转录的 Codex 临时任务不注册为收件人，但仍执行文件预留检查。

未确认的信箱消息可在异常退出后恢复。输出和确认之间崩溃时可能重复投递同一消息 ID；送达不代表已读或同意。
关闭自动唤醒后，已运行的 watcher 也会停止主动取信；关闭 Bridge 后 CLI 拒绝发送、改名和收件。
集成未能完整移除时会报错，可排除原因后重试。详细配置与投递边界见使用指南，修复列表见
[更新记录](./CHANGELOG.zh-CN.md)。

## 安装

### npm 安装

```bash
npm install -g cc-pets@latest --allow-scripts=cc-pets
# 首次安装后新开一个终端
codex
# 或
claude
# 或
agy
```

`--allow-scripts=cc-pets` 用于允许新版 npm 执行 CC Pets 的 `postinstall`，完成预签名程序的完整性校验、
Hooks、shell 集成和 `~/Applications/CC Pets.app` 的安装。缺少它时安装仍会成功退出，
但这些步骤一个都不会执行。

如果已经只执行了 `npm install -g cc-pets@latest`，并看到 npm 提示安装脚本尚未获准，
可以在包安装完成后手动初始化：

```bash
cc-pets install
```

#### 关于安装脚本白名单

npm 12 起默认启用安装脚本白名单：不在白名单里的包不会执行 `postinstall`，而安装过程仍以
成功退出。此时原生应用、Hooks 和 shell 集成都没有装上，表现为敲 `codex` / `claude` 时
桌宠不出现。不想每次都带 `--allow-scripts` 参数的话，可以配置一次持久白名单：

```bash
npm config set allow-scripts=cc-pets --location=user
```

白名单只对之后的安装生效，不会补跑已经被拦下的脚本，因此配置完需要重装一次。

### 本地源码安装

```bash
git clone https://github.com/Sunnyshinnny776/cc-pets.git
cd cc-pets
npm install -g . --ignore-scripts
cc-pets install
# 首次安装后新开一个终端
codex
# 或
claude
# 或
agy
```

npm 12 会把本地目录安装识别为项目范围安装，不接受命令行传入的 `--allow-scripts`。
因此本地源码安装显式跳过生命周期脚本，再通过 `cc-pets install` 执行可重复的初始化流程。

两种方式都会安装 `cc-pets`、`codex-with-pet`、`claude-with-pet` 和 `agy-with-pet`。
安装器会安装原生应用和已发现账号的 Agent Hooks，并在 `~/.cc-pets/shims` 下生成指向包装脚本的
`codex`、`claude` 与 `agy` 软链，再向 `~/.zshrc` 追加带标记的配置，把该目录前置到 `PATH`。
用 shim 而不是 alias，是因为 alias 名区分大小写而 macOS 文件系统默认不区分：`Claude`、`CODEX` 这类写法
匹配不到 alias，会直接命中真二进制，桌宠不会被拉起。shim 让任意大小写写法都落到同一个文件上。

### 多账号

CC Pets 会自动发现并集成已安装 CLI 的默认 Home，包括 `~/.claude`、`~/.codex` 和 `~/.gemini`。`~/.claude-x`、
`~/.codex-work` 等自定义 Home 不会被自动扫描，必须从「主菜单 → 多账号」（位于“宠物”下方）手动添加。
默认使用文件夹名作为账号名称并保持原样，也可以在该页的“管理”菜单中重命名。每个 Provider
拥有独立的循环额度卡片，用量页也可以按账号筛选本机会话 Token 历史。

添加账号时会配置 Pet Hooks 和用量采集。若 CC Bridge 已开启，会同时配置它的 Hooks、
权限与 MCP；若尚未开启，之后启用 CC Bridge 时会自动为所有已登记账号补齐。

Antigravity Home 选择包含 `antigravity-cli/` 子目录的 Gemini 根目录。在多账号页添加自定义根目录后，
启动 `agy` 时可以指定对应目录。

```bash
CC_PETS_ANTIGRAVITY_HOME=/absolute/path/to/gemini-root agy
```

首次安装需要新开终端让 `PATH` 生效；以后升级只需执行 npm 命令。
同时会将标准 macOS 应用安装到 `~/Applications/CC Pets.app`，可从 Finder 或 Launchpad 启动，
不需要管理员权限。npm 升级时会同步更新该应用。

桌宠启动后会自动检查新版本，发现后用气泡提醒；也可以右键桌宠并选择「帮助 → 检查更新…」；已发现新版本时，右键菜单顶层会直接出现「更新到 x.y.z…」。
应用会查询 npm Registry，发现新版本后请求确认，
随后在后台复用首次安装时记录的 Node.js/npm 完成升级；用户无需打开终端。升级会同步更新原生应用、
Codex/Claude Hooks 和 shell 集成，并自动重启正在运行的桌宠。自动更新不会请求管理员权限；如果原来的
全局 npm 目录不可写或 Node.js/npm 已被移动，应用会保留旧版本并显示更新日志和手动升级命令。
预发布版（如 `2.6.0-beta.3`）同样会收到同号或更高的正式版更新。

### 指定真实 CLI 路径

如果真实 Codex CLI 不在当前 `PATH`，可以显式指定：

```bash
export CODEX_REAL_BIN=/absolute/path/to/codex
```

包装器不会读取或执行 `.env`，只会把当前终端环境原样传给真实 Codex。Codex CLI 会按自身规则
读取 `${CODEX_HOME:-~/.codex}/.env`，因此代理和其他 Codex 配置不需要由桌宠重复加载。

如果真实 Claude Code CLI 不在当前 `PATH`，可以显式指定：

```bash
export CLAUDE_REAL_BIN=/absolute/path/to/claude
```

如果真实 Antigravity CLI 不在当前 `PATH`，设置 `AGY_REAL_BIN=/absolute/path/to/agy`。

## 命令说明

```bash
# 校验发布包内的签名程序；从源码安装时会重新构建
cc-pets build

# 独立启动桌宠；独立启动时不会随 CLI 自动退出
cc-pets

# 前台运行，便于调试
cc-pets --foreground

# 查看当前安装版本（也支持 cc-pets -v）
cc-pets --version

# 查看当前解析到的 Codex 额度
cc-pets --status

# 查看本机额度历史 JSON
cc-pets --history

# 清理可重建的临时状态、更新日志、素材清单缓存和构建缓存，保留历史、配置与偏好
cc-pets clean

# 检查安装、Hooks、status line、shim 与 CC Bridge 是否正常，并给出修复建议；输出已脱敏，可直接贴进 issue
cc-pets doctor

# 打开主菜单并定位到页面（overview / sessions / bridge / usage / pet / accounts / alerts / general / diagnostics，省略则打开上次看的页面）
cc-pets open [page]

# 列出偏好、桌宠素材、台词、缓存与运行时状态的存放位置和大小（--json 输出机器可读格式）
cc-pets paths

# 管理 ~/.cc-pets/pets 里的桌宠素材，详见「素材与版权」
cc-pets pet search otter
cc-pets pet add boba
cc-pets pet list

# 从标准输入发送第三方 Provider 状态事件
printf '%s' '{"schemaVersion":1,"provider":"MyAgent","state":"thinking"}' \
  | cc-pets provider-event

# 手动修复或重新初始化 Hooks、shell 集成，并让已运行桌宠加载当前版本
cc-pets install

# CC Bridge（实验性，默认关闭），详见 CC_BRIDGE.zh-CN.md
cc-pets bridge enable
cc-pets bridge status
cc-pets bridge disable

# 查看全部命令
cc-pets --help

# 安全移除 Hooks、恢复 Claude status line，并清理 shell 集成
cc-pets uninstall

# 完整移除集成、应用、应用数据和偏好；执行前会再次确认。~/.cc-pets 下的桌宠素材与台词会保留
cc-pets uninstall --purge

# 仅删除 ~/Applications 中的 macOS 应用（不会删除 npm 包或 Hooks）
cc-pets uninstall-app

# 启动桌宠后进入 Codex CLI
codex-with-pet

# 启动桌宠后进入 Claude Code CLI
claude-with-pet

# 启动桌宠后进入原生 Antigravity CLI
agy-with-pet
```

项目版本以 `package.json` 为唯一来源。发布新版本时执行 `npm version patch`、
`npm version minor` 或 `npm version major`；npm 会自动运行完整测试，构建过程会将新版本写入
生成的 App `Info.plist`，无需手动修改 `Resources/Info.plist`。每次发版同时更新双语 README、
双语 CHANGELOG、封面版本文字与[发布状态](./docs/release-status.md)。双语正文
`docs/release-notes-vX.Y.Z.md` 须先提交再打 tag，遵循
[Release Note 规则](./CONTRIBUTING.zh-CN.md#github-release-说明)。

## 用量数据

Codex 额度来自 Codex App Server 官方接口：桌宠用本机已安装的 Codex CLI 启动
`codex app-server --stdio`，通过 `account/rateLimits/read` 读取当前额度窗口，并订阅
`account/rateLimits/updated` 推送。服务端返回的额度会覆盖 `~/.codex/sessions` 本地
`token_count` 事件里记录的额度快照；只有本地快照比最近一次服务端数据更新时才使用本地值。
本地 Token 统计仍来自 `token_count` 事件：

- `window_minutes = 300` 对应 5 小时额度
- `window_minutes = 10080` 对应周额度
- 桌宠将 `used_percent` 换算为剩余百分比后显示
- Codex 本地 Token 按服务端 `resets_at - window_minutes` 到 `resets_at` 聚合，
  与官方 5 小时和 7 天额度周期保持一致
- Token 统计包含输入、缓存输入、缓存写入、输出、推理输出与总量；面板展示总量
- Codex 当前事件未提供某个额度窗口时显示 `--`，不会使用已过期的历史额度冒充当前值

Claude 用量来自官方 status line 输入中的 `rate_limits.five_hour` 与
`rate_limits.seven_day`。其中的 `used_percentage` 会换算为剩余百分比。该字段仅面向
Claude.ai Pro/Max 订阅账号，并在会话完成首次 API 响应后出现；字段尚不可用时显示 `--`。

Antigravity CLI 从 `~/.gemini/antigravity-cli/brain` 或已登记 CLI Home 的对应目录读取会话转录，
Antigravity App 从 `~/.gemini/antigravity/brain` 读取。两种来源的 Token 和请求数分别展示。
Antigravity 的展示模式位于「多账号 → 悬停面板显示」，与 Codex 和 Claude 使用同一组设置。
在「多账号 → 悬停面板显示 → 额度卡片顺序」中拖动即可调整各家额度卡片的顺序。
订阅额度由 `agy -p /usage --output-format json` 读取，每个已登录账号只显示一份可用的五小时与周额度。
API key 模式展示本地用量。

Claude Code 本地 Token 来自 `~/.claude/projects` 下的会话转录：

- 每条 `type = assistant` 的记录带 `message.usage`，是**单次请求的增量**，与 Codex 的
  会话累计值不同，因此按时间戳逐条落窗口累加
- 窗口同样对齐 `resets_at`；Claude 的 `rate_limits` 不含 `window_minutes`，窗长按官方
  订阅固定为 300 / 10080 分钟
- `--resume`、fork 和 compact 会把旧记录原样复制进新的转录文件，因此按
  `message.id + requestId` 全局去重（两者缺失时回退行级 `uuid`），否则用量会明显虚高
- 统计包含输入、缓存读取、缓存写入、输出与总量；Claude 的思考 token 已计入
  `output_tokens`，不单列推理项

Claude Code 支持用 `CLAUDE_CONFIG_DIR` 把配置目录指到别处，同一台机器因此可能存在多个
配置目录（不同账号、各自独立的额度周期）。桌宠**固定只统计 `~/.claude`**，不读
`CLAUDE_CONFIG_DIR`：桌宠是被某个客户端启动的常驻进程，会一直带着启动时的环境，用它选
目录等于永久绑定到"第一个拉起桌宠的账号"。确实把配置目录整体搬走的用户可以设
`CC_PETS_CLAUDE_CONFIG_DIR`（与 `CC_PETS_STATE_DIR` 等覆盖变量同一套约定），正常使用下
不需要设置。

额度文件按配置目录分开存放，因此多个配置目录的 status line 不会互相覆盖——否则面板会
把一个账号的剩余百分比配上另一个账号的用量。

Codex 侧同理：桌宠固定只统计 `~/.codex`，不读继承来的 `CODEX_HOME`，需要时用
`CC_PETS_CODEX_HOME` 覆盖。跑在 Codex 会话里的记录端（Agent Hooks、安装脚本）照常认
`CODEX_HOME`，那是会话级的、不存在被常驻进程带跑的问题。

本地 Token 是 CLI 会话事件的原始计数，不等同于订阅额度。官方额度可能受模型、缓存和
请求复杂度等因素影响，应始终以服务端返回的百分比为准。

额度详情面板用青色标识 Codex、紫色标识 Claude、蓝色标识 Antigravity。标题行显示在线 Agent 数，下方分别展示
Codex、Claude、Antigravity CLI 和 Antigravity App 的「今日」与「最近 7 天」Token，并显示最近刷新时间。统计用的是与订阅无关的
自然日窗口（今日 = 本机零点至今，最近 7 天 = 含今天在内的 7 个自然日），因为各家的
`resets_at` 并不一致，按各自订阅窗口算出的数不在同一区间上，相加没有意义。每个 Agent 卡片按 5 小时和 7 天两列
展示官方剩余百分比（主值）、本机 Token 用量和重置时间，右侧是近 7 天额度趋势。右键菜单的
“用量展示模式”保留原有切换控件，按已登记账号分别设置，旧的平台设置作为未单独设置账号的默认值。
明确识别为 API 认证时，固定显示 API 用量并禁用切换；订阅认证仍可在“订阅额度”和“API 用量”之间切换。
认证类型不明时保留手动切换；缺少额度数据不会被当作 API 认证的证据。认证类型在后台刷新，不记录密钥或 CLI 认证输出。
API 用量模式只替换对应
卡片内部，展示本月调用次数、本月输入/输出 Token、较上月同期变化和本月按日 Token 趋势。
“调用次数”来自本机会话记录：Claude 按请求标识去重，Codex 按去重后的累计 Token 快照计数。
某个窗口
当前没有额度数据时该列标注"当前无活跃窗口"。卡片上的在线徽章表示该 Provider 是否还有
运行中的客户端（包装脚本写出的 pid 文件、当前 Codex 桌面应用实例中的持久化聊天，或该 Provider 最近 60 秒内仍在发事件），与是否
已采集到额度数据无关；客户端退出后显示"离线"，从未采集到数据时显示"等待数据"。经
`codex-with-pet` / `claude-with-pet` 启动的会话退出后 3 秒内转为离线；直接运行 `codex` /
`claude` 时没有可靠的退出信号，最多需要 60 秒静默才会转为离线。服务端的 Unix 时间戳会使用 Mac 当前系统时区
格式化为 `M/d HH:mm`；因此它与 CLI 中标注其他时区的同一时刻可能日期和小时不同，但代表
同一个真实时间。
应用通过文件事件实时读取额度，并保留 120 秒容错刷新；右上角刷新按钮也可立即读取本地数据。Codex 数据随本地 session 更新，Claude 数据则要等 Claude Code
下一次把 `rate_limits` 传给 status line 后才会变化，按钮不会主动请求 Claude 服务端。
面板使用原生 AppKit 毛玻璃材质，以紧凑悬浮卡片形式显示在桌宠左上方，并优先使用本机官方 Codex、Claude 应用
图标。鼠标从口袋移动到面板后可继续停留查看，移出两者后面板会延迟收起；拖动桌宠时
面板会保持显示并实时跟随位置。

第三方 CLI Agent 可以使用统一 Provider 事件协议复用状态气泡、动画和通知能力，协议说明见
[PROVIDER_PROTOCOL.zh-CN.md](./PROVIDER_PROTOCOL.zh-CN.md)。协议不接收命令正文、提示词或模型输出。

可以独立验证解析结果：

```bash
./scripts/build.sh
./.build/release/cc-pets --status
```

## 素材与版权

**本项目不自建素材仓库。** 仓库和 npm 包里只内置原创角色 ByteMochi，随代码按 MIT License 分发。
其余桌宠素材一律**由用户自己从素材源按需下载**
到本机 `~/.cc-pets/pets/`，既不进仓库，也不进 npm 发布包。

`cc-pets pet` 兼容 [PetDex](https://petdex.dev) 的公开清单接口：清单读
`https://petdex.dev/api/manifest`，下载只接受清单中位于 `assets.petdex.dev` 的资源地址。
CC Pets 只负责把素材取回本机并渲染，不修改、不转存、不再分发；素材的著作权归各自作者
和平台所有，使用前请遵守 PetDex 与素材作者的许可和使用条款。桌宠不会直接读取 PetDex CLI
或 Codex 桌面端的素材目录；Codex 素材可通过应用内导入功能复制到 CC Pets 自有目录。

内置 ByteMochi 的精灵图为 `3072×3744`，按 `8×9` 网格解析，每格 `384×416`。外部标准 Codex/PetDex 素材支持
`spriteVersionNumber` v1（`1536×1872`、`8×9`）和
v2（`1536×2288`、`8×11`），单元格均为 `192×208`，前九行遵循相同的动作协议。
构建时会收集 `Sources/CCPets/Resources/` 下含 `pet.json` 的素材目录，也兼容顶层的单张精灵图。
向仓库提交新的内置素材时，必须是原创作品或带有允许再分发的明确许可证，
受版权保护的角色不要放进来。

### 素材管理

`cc-pets pet` 把素材下载到 cc-pets 自己的目录 `~/.cc-pets/pets/<名称>/`，不写
`~/.petdex/pets/` 和 `~/.codex/pets/`：

```bash
cc-pets pet search otter      # 搜索可用素材（不带关键词就列全部）
cc-pets pet add boba          # 下载到 ~/.cc-pets/pets/boba/
cc-pets pet add boba otterumells # 一次装多个
cc-pets pet list              # 列出已安装的素材，按来源分组
cc-pets pet remove boba       # 删除
cc-pets pet source            # 列出可用的素材源
cc-pets pet dir               # 打印素材目录路径
```

#### 素材源

素材来自「源」（source），当前内置 [PetDex](https://petdex.dev)（默认）。名称可以带源前缀，
不带就用默认源：

```bash
cc-pets pet add petdex:boba
cc-pets pet search petdex:otter
```

一个源的完整定义就是清单地址、资源 host 白名单和 Referer 三项，集中在
`Sources/CCPets/Pet/CCPetsPetStore.m` 的 `Sources()` 表里。以后接自建 registry 时在表里加一行即可，
命令、目录结构和桌宠端都不用改。默认源用 `CC_PETS_SOURCE` 切换。

来源记录在宠物目录内的 `.source.json`（`{ "source", "slug", "installedAt" }`），下载来的
`pet.json` 保持上游原样、不掺自己的字段。目录名就是素材本名，所以桌宠右键菜单里看到的
仍然是干净的 `boba` 而不是 `boba@petdex`。

不同源出现同名素材时，`add` 会拒绝覆盖并提示改名安装；手工放进去、没有来源记录的目录同样
受保护：

```bash
cc-pets pet add petdex:boba --as boba-petdex
cc-pets pet add boba --as 波霸
```

`--as` 的本地名支持中文；为避免路径穿越，不允许路径分隔符、空白或连续的 `..`。

同一个源重装同名素材则直接更新，不需要 `--as`。

#### 导入 Codex 素材

桌宠不读 `~/.codex/pets/`。如果你在 Codex 桌面端已经装了一批素材，打开主菜单「宠物」页的
**“导入 Codex 素材”** 开关，桌宠会把那里的素材**复制**进 `~/.cc-pets/pets/`：开关打开的
当下导入一次，之后每次启动再导入一次。

- 复制而不是关联：导入之后 Codex 那边再改再删都不影响桌宠，桌宠也仍然只需要扫一个目录。
- 只导入真正有精灵图的目录，没有 `spritesheet.webp` / `spritesheet.png` 的会跳过。
- **同名目录一律跳过、绝不覆盖**——你自己 `cc-pets pet add` 装的素材优先。
- 导入的素材会写上 `.source.json`（`source: "codex"`），`cc-pets pet list` 里单独分一组。

反复启动是幂等的：已经导入过的素材因为同名而跳过，不会重复复制。关掉开关不会删除已经
导入的素材，想删用 `cc-pets pet remove`。

#### 应用内发现宠物

主菜单「宠物」页有「发现宠物」标签，不用命令行也能浏览、安装社区宠物：每页 25 只，可翻页和
跳页，支持搜索、类型筛选（角色 / 生物 / 物件）和「隐藏已安装」。点卡片看动画预览；「使用」会把
宠物下载到 `~/.cc-pets/pets/` 并直接换上，「仅安装」只下载。

默认顺序与 PetDex 网站画廊一致，按安装量从高到低。除素材清单外，这个页面还会请求：

- `https://petdex.dev/api/pets/search?sort=installed`：安装量前 300 名（5 次请求，缓存 6 小时）。
  这是 PetDex 网站自用、未写进文档的接口；请求失败时按清单原顺序排列。
- `https://assets.petdex.dev/pets/<slug>/preview.webp`：卡片缩略图，每张几十 KB。只有打开详情
  预览或缩略图缺失时才下载整张精灵图。

两者都缓存在 `~/.cc-pets/cache/` 下：`popular-petdex.json`，以及 `petdex-previews/` 里最多
200 MB 的图片。`cc-pets clean` 会一并清除。

#### 其他

素材清单按源分别缓存 6 小时，加 `--refresh` 强制刷新。下载只接受源白名单内的 host（PetDex
是 `https://assets.petdex.dev`）。`CC_PETS_PETS_DIR` 可以换一个素材目录，CLI 和桌宠端读同一
个变量；注意桌宠是用 `open` 启动的，不继承 shell 环境，要让它也认这个变量需要
`cc-pets --foreground` 或 `launchctl setenv`——和 `CC_PETS_CLAUDE_CONFIG_DIR` 等其他覆盖变量
的限制一致。

安装完成后，打开桌宠右键菜单即可看到对应目录名。也可以自己把 `spritesheet.webp` /
`spritesheet.png` 和 `pet.json` 放进 `~/.cc-pets/pets/<名称>/`，效果相同，`list` 会把它们
归到「本地素材（无来源记录）」下。

PetDex 官方 CLI（`npx petdex install <slug>`）会把素材放在 `~/.petdex/pets/`；CC Pets 不读取
该目录。如需在 CC Pets 中使用素材，请通过 `cc-pets pet add` 安装到自有目录。

项目允许在没有内置素材时构建。若启动时内置目录和所有外部目录都没有可用素材，应用会显示
提示窗口，可打开 `~/.cc-pets/pets/`、安装素材后重新扫描，或安全退出。

## 隐私

- 可选 Shadowrocket 启动保护默认关闭；Claude 和 Codex 使用官方端点时，启动保护检查本机 VPN 状态，并向官方服务的 `/cdn-cgi/trace` 发起 HTTPS 请求。端点可见连接的出口 IP；请求不携带账号凭据、校验 TLS 且不跟随重定向。路由与支持限制见启动保护章节。
- Token 统计还会读取本机 Codex SQLite 日志和线程元数据，并在本机缓存派生用量与增量读取游标，不上传这些日志。
- 已安装的终端扩展仅监听 `127.0.0.1`，并验证本地请求身份；实例元数据与本地访问令牌保存在 `~/Library/Application Support/CC Pets/ide-instances/`，权限仅限本人。扩展安装经确认后写入所选 IDE 的插件或扩展目录；通过脚本跳转终端需要 macOS Automation 权限。
- Codex 额度通过本机 Codex CLI 启动的官方 App Server 读取，沿用 Codex CLI 自身的登录状态；Codex Token 从本机已登记 Home 的会话记录及 SQLite 数据读取（默认 Home 可用 `CC_PETS_CODEX_HOME` 覆盖）。
- Claude 额度只从 Claude Code 传给本机 status line 的 `rate_limits` 字段读取。
- Antigravity Token 从本机 CLI 和 App 的会话转录读取；订阅额度通过运行本机已安装的 `agy` 读取（`agy -p /usage --output-format json`），沿用其自身的登录状态。
- 为区分 API 账号和订阅账号，CC Pets 会读取各已登记 Home 中的认证配置（Claude 的 `settings.json`；Codex 的 `auth.json` 和 `config.toml`），并可能在本机运行该 Home 的 `claude auth status` / `codex login status`。只在内存中保留识别出的模式，不保存密钥、邮箱或命令输出。
- 诊断页修复前，会把受影响的配置文件和脚本备份到 `~/Library/Application Support/CC Pets/diagnostic-backups/`（仅本人可读），备份只保存在本机。
- Agent Hooks 向当前用户的临时目录写入脱敏状态事件和额度缓存；事件可包含工作目录、Home 和转录路径，用于会话标签与生命周期跟踪，不包含转录正文。
- 额度历史默认关闭；启用后只在本机保留最近 7 天的剩余比例快照。
- 状态卡显示会话标签、状态及脱敏工具类别，悬停提示可显示完整会话名和工作目录；Agent 通知显示 Provider 和脱敏状态，不显示会话正文。
- 项目不包含遥测服务，默认不上传会话内容、额度、凭据或使用统计。启用 Slack 适配器后，发给 Slack agent 的消息正文和发送方的 Bridge 名字、ref 会发布到配置的频道。跨机附件也会上传到该频道，频道成员可见。电脑对端还会在该频道交换在线会话名单（名称、路由标识、Agent 类型及忙闲状态）。
- 在「远程连接」保存的 Slack Token 存放在 macOS 钥匙串中，`~/.cc-pets/bridge-remote.json` 只保留对应引用以及频道和电脑配置。
- 打开「发现宠物」或使用 `cc-pets pet` 搜索、安装素材时，会向 `petdex.dev` 和 `assets.petdex.dev` 请求宠物清单、预览图和素材。请求会带上 CC Pets 版本号，不携带账号或使用数据。清单和预览图缓存在 `~/.cc-pets/cache/`。
- 桌宠启动时及 CLI 再次唤起桌宠时会向 npm Registry 查询最新版本号（同一次运行内最多每 10 分钟一次）；仅在有新版本时再读取该版本 tag 中已提交的 Release Note，依次尝试 raw.githubusercontent.com、jsDelivr，最后回退到 GitHub Release API。请求不携带任何账号或使用数据。
- 右键“退出桌宠”或执行 `cc-pets uninstall` 后，不会继续运行后台守护进程。
- [CC Bridge](./CC_BRIDGE.zh-CN.md) 默认关闭；开启后，会话之间的消息正文会保存在当前用户的临时目录
  （仅本人可读，24 小时过期），这是本项目唯一会保存正文的功能。

## 卸载

先在 npm 包仍然存在时移除集成：

```bash
cc-pets uninstall
cc-pets uninstall-app
source ~/.zshrc
npm uninstall -g cc-pets
```

卸载器只删除带 CC Pets 标记的 Codex/Claude Hooks、`~/.zshrc` 里的 shim 段和 `~/.cc-pets/shims` 下由
CC Pets 建立的软链，并恢复安装前的 Claude status line；其他用户配置和 Hooks 会保留。

## 项目声明

CC Pets 是社区开源项目，与 OpenAI、Anthropic、PetDex 及任何角色版权方不存在隶属、授权
或官方合作关系。Codex、ChatGPT、Claude 及相关图标和商标归各自权利人所有。
未能读取已安装应用的图标时，会使用随包提供、统一视觉尺寸的 Claude 和 Codex 备用图标。
来源及版权归属见[第三方声明](./THIRD_PARTY_NOTICES.zh-CN.md)，这些图标不适用本项目的 MIT License。

## License

项目代码和原创默认素材 ByteMochi 采用 [MIT License](./LICENSE)。外部素材不因本项目许可证而自动获得授权，
详见 [THIRD_PARTY_NOTICES.zh-CN.md](./THIRD_PARTY_NOTICES.zh-CN.md)。
